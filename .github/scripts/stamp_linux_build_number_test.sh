#!/usr/bin/env bash
# Covers stamp_linux_build_number.sh. It runs only inside the Linux build,
# which no pull request runs, so without this a regression would be found by
# main's next dev build: a failed Linux job, which holds back publishing for
# every platform, or a build that reports no version or no build number.
set -Eeuo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$HERE/stamp_linux_build_number.sh"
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

json_of() { cat "$1/data/flutter_assets/version.json" 2>/dev/null || true; }

# Stamped, leaving exactly $3 as the whole file.
expect_stamped() {
  local label="$1" dir="$2" want="$3" out
  shift 3
  if ! out="$(run "$dir" "$@")"; then
    fail "$label: exited non-zero" "$out"
  elif [[ "$(json_of "$dir")" != "$want" ]]; then
    fail "$label" "want: $want"$'\n'"got:  $(json_of "$dir")"
  else
    pass "$label"
  fi
}

# Refused with a message containing $3, and the file left as it was.
expect_refused() {
  local label="$1" dir="$2" says="$3" before out
  shift 3
  before="$(json_of "$dir")"
  if out="$(run "$dir" "$@")"; then
    fail "$label: exited zero" "$out"
  elif [[ "$before" != "$(json_of "$dir")" ]]; then
    fail "$label: changed the file on the way out"
  elif ! grep -qF -- "$says" <<<"$out"; then
    fail "$label: does not say \"$says\"" "$out"
  else
    pass "$label"
  fi
}

# Only where taking the permission away holds: root ignores both bits and
# Windows the read bit, so the file would simply be read or written there.
# CI's runner is neither.
expect_refused_without() {
  local bit="$1" says="$2" d
  d="$(bundle "no-$bit" "$FLUTTER_WROTE")"
  chmod "a-$bit" "$d/data/flutter_assets/version.json"
  if test "-$bit" "$d/data/flutter_assets/version.json"; then
    printf '  skip  %s\n' "refuses a version.json without $bit permission (not enforced here)"
  else
    expect_refused "refuses a version.json without $bit permission, and says so" \
      "$d" "$says" 109801
  fi
}

echo "stamp_linux_build_number.sh"

# Flutter's own compact form, its keys in its order, the number added last and
# quoted: a JSON number would fail package_info_plus's read.
d="$(bundle flutter "$FLUTTER_WROTE")"
stamped='{"app_name":"qunleashed","version":"0.18.2","package_name":"qunleashed","build_number":"109801"}'
expect_stamped "adds the number, as a string, to the file Flutter wrote" "$d" "$stamped" 109801
expect_stamped "rerunning leaves the same file" "$d" "$stamped" 109801

# The argument wins over a number already there. That can happen: a stale `+N`
# left in pubspec is ignored by derive_version.sh but written by Flutter.
expect_stamped "replaces a build number already there" \
  "$(bundle stale '{"app_name":"qunleashed","version":"0.18.2","build_number":"1","package_name":"qunleashed"}')" \
  '{"app_name":"qunleashed","version":"0.18.2","build_number":"109801","package_name":"qunleashed"}' \
  109801

code_error="is not a positive integer"
expect_refused "refuses an empty build number" "$(bundle empty "$FLUTTER_WROTE")" "$code_error" ""
expect_refused "refuses a non-numeric build number" "$(bundle alpha "$FLUTTER_WROTE")" "$code_error" 10980a
expect_refused "refuses a build number with a leading zero" "$(bundle zero "$FLUTTER_WROTE")" "$code_error" 0109801
expect_refused "refuses invalid JSON" "$(bundle broken '{"app_name":')" "is not valid JSON" 109801
expect_refused "refuses JSON that is not an object" "$(bundle array '["0.18.2"]')" "is not a JSON object" 109801
expect_refused "refuses a bundle with no version.json, and names the file" \
  "$TMP/missing" "version.json cannot be read" 109801
expect_refused_without w "cannot be written"
expect_refused_without r "cannot be read"

# By its usage line, not by `set -u` tripping over `$2`, which also exits
# non-zero but names only `$2`, not which argument it was.
expect_refused "refuses a missing argument with its usage" "$(bundle oneargs "$FLUTTER_WROTE")" "Usage: "

if (( failures )); then
  echo "$failures failure(s)"
  exit 1
fi
echo "all passed"
