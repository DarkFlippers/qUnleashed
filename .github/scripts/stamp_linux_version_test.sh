#!/usr/bin/env bash
# Covers stamp_linux_version.sh. It runs only inside the Linux release build,
# which no pull request runs, so without this a regression would surface as a
# release reporting no build number again.
set -Eeuo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$HERE/stamp_linux_version.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
failures=0

pass() { printf '  ok    %s\n' "$1"; }
fail() {
  printf '  FAIL  %s\n' "$1"
  [[ -n "${2:-}" ]] && printf '%s\n' "$2" | sed 's/^/          /'
  failures=$((failures + 1))
}

run() { bash "$SCRIPT" "$@" 2>&1; }

# What Flutter 3.47 writes for this app, byte for byte: the 0.18.2 Linux asset
# carried exactly this.
FLUTTER_WROTE='{"app_name":"qunleashed","version":"0.18.2","package_name":"qunleashed"}'

# A fresh bundle with the given version.json content.
bundle() {
  local dir="$TMP/$1"
  mkdir -p "$dir/data/flutter_assets"
  printf '%s' "$2" > "$dir/data/flutter_assets/version.json"
  printf '%s' "$dir"
}

# Reads a key the way package_info_plus does on Linux, and prints its JSON
# type beside the value, so a number cannot pass for a string.
read_key() {
  python3 - "$1/data/flutter_assets/version.json" "$2" <<'PY'
import json, sys
value = json.load(open(sys.argv[1], encoding='utf-8')).get(sys.argv[2])
print(type(value).__name__, value)
PY
}

expect_key() {
  local label="$1" dir="$2" key="$3" want="$4" got
  got="$(read_key "$dir" "$key")"
  [[ "$got" == "$want" ]] && pass "$label" || fail "$label" "want: $want"$'\n'"got:  $got"
}

# Refused, and the file left as it was.
expect_refused() {
  local label="$1" dir="$2" before out
  shift 2
  before="$(cat "$dir/data/flutter_assets/version.json" 2>/dev/null || true)"
  if out="$(run "$dir" "$@")"; then
    fail "$label: exited zero" "$out"
  elif [[ "$before" != "$(cat "$dir/data/flutter_assets/version.json" 2>/dev/null || true)" ]]; then
    fail "$label: changed the file on the way out"
  else
    pass "$label"
  fi
}

echo "stamp_linux_version.sh"

d="$(bundle flutter "$FLUTTER_WROTE")"
out="$(run "$d" 0.18.2 109801)" || fail "a normal run exited non-zero" "$out"
expect_key "writes the build number, as a string" "$d" build_number "str 109801"
expect_key "writes the version" "$d" version "str 0.18.2"
expect_key "keeps the app name" "$d" app_name "str qunleashed"
expect_key "keeps the package name" "$d" package_name "str qunleashed"

before="$(cat "$d/data/flutter_assets/version.json")"
out="$(run "$d" 0.18.2 109801)" || fail "a rerun exited non-zero" "$out"
[[ "$before" == "$(cat "$d/data/flutter_assets/version.json")" ]] \
  && pass "rerunning is byte-identical" || fail "output changed on rerun"

# Pubspec and tag agree in CI, so this only happens if that guard is gone - and
# then the build's own name is the one to report.
d="$(bundle stale '{"app_name":"qunleashed","version":"0.18.1","build_number":"1","package_name":"qunleashed"}')"
out="$(run "$d" 0.18.2 109801)" || fail "a stale file exited non-zero" "$out"
expect_key "replaces a build number already there" "$d" build_number "str 109801"
expect_key "replaces a version already there" "$d" version "str 0.18.2"

expect_refused "refuses a dev version name" "$(bundle dev "$FLUTTER_WROTE")" 0.18.2-dev 109801
expect_refused "refuses an empty version name" "$(bundle noname "$FLUTTER_WROTE")" "" 109801
expect_refused "refuses an empty build number" "$(bundle nocode "$FLUTTER_WROTE")" 0.18.2 ""
expect_refused "refuses a non-numeric build number" "$(bundle alpha "$FLUTTER_WROTE")" 0.18.2 10980a
expect_refused "refuses a build number with a leading zero" "$(bundle zero "$FLUTTER_WROTE")" 0.18.2 0109801
expect_refused "refuses invalid JSON" "$(bundle broken '{"app_name":')" 0.18.2 109801
expect_refused "refuses JSON that is not an object" "$(bundle array '["0.18.2"]')" 0.18.2 109801

d="$TMP/missing"; mkdir -p "$d"
if out="$(run "$d" 0.18.2 109801)"; then
  fail "a bundle with no version.json exited zero" "$out"
elif grep -q "version.json does not exist" <<<"$out"; then
  pass "refuses a bundle with no version.json, and says which file"
else
  fail "the missing-file refusal does not name the file" "$out"
fi

if out="$(run "$TMP/flutter" 0.18.2)"; then
  fail "two arguments exited zero" "$out"
else
  pass "refuses a missing argument"
fi

if (( failures )); then
  echo "$failures failure(s)"
  exit 1
fi
echo "all passed"
