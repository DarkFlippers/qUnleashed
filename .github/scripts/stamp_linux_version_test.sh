#!/usr/bin/env bash
# Covers stamp_linux_version.sh. It runs only inside the Linux build, which no
# pull request runs, so without this a regression would be found by main's next
# dev build: a failed Linux job, which holds back publishing for every
# platform, or a build that reports no version or no build number.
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

# Executed rather than handed to bash, the way linux.sh calls it, so a lost
# executable bit fails here and not in the release job.
run() { "$SCRIPT" "$@" 2>&1; }

# What Flutter 3.47.1 wrote into the 0.18.2 Linux asset, byte for byte.
FLUTTER_WROTE='{"app_name":"qunleashed","version":"0.18.2","package_name":"qunleashed"}'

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

# Refused with a message containing $3, and the file left as it was.
expect_refused() {
  local label="$1" dir="$2" says="$3" before out
  shift 3
  before="$(cat "$dir/data/flutter_assets/version.json" 2>/dev/null || true)"
  if out="$(run "$dir" "$@")"; then
    fail "$label: exited zero" "$out"
  elif [[ "$before" != "$(cat "$dir/data/flutter_assets/version.json" 2>/dev/null || true)" ]]; then
    fail "$label: changed the file on the way out"
  elif ! grep -qF -- "$says" <<<"$out"; then
    fail "$label: does not say \"$says\"" "$out"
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

# The whole file, so what ships is written down here: Flutter's own compact
# form, its keys in its order, the number added last.
want='{"app_name":"qunleashed","version":"0.18.2","package_name":"qunleashed","build_number":"109801"}'
got="$(cat "$d/data/flutter_assets/version.json")"
[[ "$got" == "$want" ]] && pass "writes the file Flutter would have" \
  || fail "the file differs from Flutter's form" "want: $want"$'\n'"got:  $got"

before="$(cat "$d/data/flutter_assets/version.json")"
out="$(run "$d" 0.18.2 109801)" || fail "a rerun exited non-zero" "$out"
[[ "$before" == "$(cat "$d/data/flutter_assets/version.json")" ]] \
  && pass "rerunning is byte-identical" || fail "output changed on rerun"

# The arguments win over whatever the file holds. The build number half can
# happen: a stale `+N` left in pubspec is ignored by derive_version.sh but
# written into version.json by Flutter.
d="$(bundle stale '{"app_name":"qunleashed","version":"0.18.1","build_number":"1","package_name":"qunleashed"}')"
out="$(run "$d" 0.18.2 109801)" || fail "a stale file exited non-zero" "$out"
expect_key "replaces a build number already there" "$d" build_number "str 109801"
expect_key "replaces a version already there" "$d" version "str 0.18.2"

name_error="is not MAJOR.MINOR.PATCH"
code_error="is not a positive integer"
expect_refused "refuses a dev version name" "$(bundle dev "$FLUTTER_WROTE")" "$name_error" 0.18.2-dev 109801
expect_refused "refuses an empty version name" "$(bundle noname "$FLUTTER_WROTE")" "$name_error" "" 109801
expect_refused "refuses an empty build number" "$(bundle nocode "$FLUTTER_WROTE")" "$code_error" 0.18.2 ""
expect_refused "refuses a non-numeric build number" "$(bundle alpha "$FLUTTER_WROTE")" "$code_error" 0.18.2 10980a
expect_refused "refuses a build number with a leading zero" "$(bundle zero "$FLUTTER_WROTE")" "$code_error" 0.18.2 0109801
expect_refused "refuses invalid JSON" "$(bundle broken '{"app_name":')" "is not valid JSON" 0.18.2 109801
expect_refused "refuses JSON that is not an object" "$(bundle array '["0.18.2"]')" "is not a JSON object" 0.18.2 109801

# Only where taking the permission away holds: root, and Windows, ignore it,
# and the file would simply be read or written. The release runner is neither.
d="$(bundle readonly "$FLUTTER_WROTE")"
chmod a-w "$d/data/flutter_assets/version.json"
if [[ -w "$d/data/flutter_assets/version.json" ]]; then
  printf '  skip  %s\n' "refuses a version.json it cannot write (permissions not enforced here)"
else
  expect_refused "refuses a version.json it cannot write, and says so" "$d" "cannot be written" 0.18.2 109801
fi
chmod u+w "$d/data/flutter_assets/version.json"

d="$(bundle unreadable "$FLUTTER_WROTE")"
chmod a-r "$d/data/flutter_assets/version.json"
if [[ -r "$d/data/flutter_assets/version.json" ]]; then
  printf '  skip  %s\n' "refuses a version.json it cannot read (permissions not enforced here)"
else
  expect_refused "refuses a version.json it cannot read, and says so" "$d" "cannot be read" 0.18.2 109801
fi
chmod u+r "$d/data/flutter_assets/version.json"

d="$TMP/missing"; mkdir -p "$d"
if out="$(run "$d" 0.18.2 109801)"; then
  fail "a bundle with no version.json exited zero" "$out"
elif grep -q "version.json does not exist" <<<"$out"; then
  pass "refuses a bundle with no version.json, and says which file"
else
  fail "the missing-file refusal does not name the file" "$out"
fi

# By its usage line, not by `set -u` tripping over `$3`, which also exits
# non-zero but names only `$3`, not which argument it was.
if out="$(run "$TMP/flutter" 0.18.2)"; then
  fail "two arguments exited zero" "$out"
elif grep -q "^Usage: " <<<"$out"; then
  pass "refuses a missing argument with its usage"
else
  fail "a missing argument is not answered with the usage" "$out"
fi

if (( failures )); then
  echo "$failures failure(s)"
  exit 1
fi
echo "all passed"
