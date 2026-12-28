#!/usr/bin/env bash
# Covers pubspec_version.sh.
#
# Every CI build reads its version with it, through `derive_version.sh`, on all
# three runner OSes - so `ci.yml` runs this on Linux and on macOS, whose bash
# may be 3.2. `windows_version_test.ps1` puts the same cases to windows.ps1: a
# new one goes into both.
set -Eeuo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
READ="$HERE/pubspec_version.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
failures=0
PUBSPEC="$TMP/pubspec.yaml"

pass() { printf '  ok    %s\n' "$1"; }
fail() { printf '  FAIL  %s\n' "$1"; failures=$((failures + 1)); }

# Asserts that a pubspec with $2 in it reads as $3 and nothing else.
reads() {
  local label="$1" got
  printf 'name: qunleashed\n%b\nenvironment:\n  sdk: ^3.13.0\n' "$2" >"$PUBSPEC"
  got="$(bash "$READ" "$PUBSPEC" 2>&1)" || got="<refused> $got"
  [[ "$got" == "$3" ]] && pass "$label" || fail "$label -> '$got' (want '$3')"
}

# Asserts that it is refused with $3 in the message, and that nothing reaches
# stdout: a caller takes that for the version.
refuses() {
  local label="$1" because="$3" out err
  printf 'name: qunleashed\n%b\n' "$2" >"$PUBSPEC"
  if out="$(bash "$READ" "$PUBSPEC" 2>"$TMP/err")"; then
    fail "$label was accepted as '$out'"
    return
  fi
  err="$(cat "$TMP/err")"
  if [[ -n "$out" ]]; then
    fail "$label was refused but printed '$out'"
  elif [[ "$err" != *"$because"* ]]; then
    fail "$label was refused for the wrong reason: $err"
  else
    pass "$label is refused"
  fi
}

echo "pubspec_version.sh reads"
reads "a plain version"                 'version: 0.20.1'             0.20.1
reads "a two-digit component"           'version: 0.10.11'            0.10.11
reads "a version without its build"     'version: 0.20.1+108370'      0.20.1
reads "a version before a comment"      'version: 0.20.1 # the next'  0.20.1
reads "a version with no space"         'version:0.20.1'              0.20.1
reads "a version on a CRLF line"        'version: 0.20.1\r'           0.20.1
reads "a zero-padded one, in base 10"   'version: 01.08.09'           1.8.9
reads "a zero-padded one, not as octal" 'version: 0.010.0'            0.10.0

# The first line and no other, and only at the start of a line - a dependency
# has a `version:` of its own.
reads "the first of two" 'version: 0.20.1\nversion: 9.9.9' 0.20.1
reads "past an indented one and a commented-out one" \
  'x:\n  version: 9.9.9\n# version: 8.8.8\nversion: 0.20.1' 0.20.1

printf 'version: 0.20.1' >"$PUBSPEC"
got="$(bash "$READ" "$PUBSPEC" 2>&1 || true)"
[[ "$got" == 0.20.1 ]] && pass "a last line with no newline" ||
  fail "a last line with no newline -> '$got' (want '0.20.1')"

echo
echo "pubspec_version.sh refuses"
SHAPE="must be major.minor.patch, not"
refuses "a pubspec with no version"  'x: y'                 "$SHAPE ''"
refuses "a capital V"                'Version: 0.20.1'      "$SHAPE ''"
refuses "an empty version"           'version:'             "$SHAPE ''"
refuses "a two-part version"         'version: 0.20'        "$SHAPE '0.20'"
refuses "a four-part version"        'version: 0.20.1.2'    "$SHAPE '0.20.1.2'"
refuses "a prerelease"               'version: 0.20.1-rc1'  "$SHAPE '0.20.1-rc1'"
refuses "a quoted version"           'version: "0.20.1"'    "$SHAPE '\"0.20.1\"'"
# What the build scripts took for 0.20.1 while derive_version.sh refused it.
refuses "a version with a stray end" 'version: 0.20.1~x'    "$SHAPE '0.20.1~x'"
# The first line decides, so a good one further down does not rescue it.
refuses "a bad line before a good one" \
  'version: 0.20\nversion: 0.20.1' "$SHAPE '0.20'"

rm -f "$PUBSPEC"
if out="$(bash "$READ" "$PUBSPEC" 2>&1)"; then
  fail "a missing pubspec was accepted as '$out'"
elif [[ "$out" != *"No pubspec.yaml at $PUBSPEC"* ]]; then
  fail "a missing pubspec was refused for the wrong reason: $out"
else
  pass "a missing pubspec is refused"
fi

status=0
bash "$READ" >/dev/null 2>&1 || status=$?
[[ "$status" == 2 ]] && pass "no argument is a usage error" ||
  fail "no argument exits $status, wanted 2"

echo
if (( failures )); then
  echo "$failures failure(s)." >&2
  exit 1
fi
echo "All pubspec_version.sh checks passed."
