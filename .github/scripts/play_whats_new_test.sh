#!/usr/bin/env bash
# Covers play_whats_new.py.
#
# Its text goes to Google Play with the build and is first read there, and an
# upload cannot be rehearsed. So this is where a wrong one shows.
set -Eeuo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$HERE/play_whats_new.py"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
failures=0

pass() { printf '  ok    %s\n' "$1"; }
fail() {
  printf '  FAIL  %s\n' "$1"
  printf '%s\n' "${2:-}" | sed 's/^/          /'
  failures=$((failures + 1))
}

export QU_REPO_ROOT="$TMP/repo"
git init --quiet "$QU_REPO_ROOT"
git -C "$QU_REPO_ROOT" config user.email t@example.com
git -C "$QU_REPO_ROOT" config user.name Test
git -C "$QU_REPO_ROOT" config core.autocrlf false

# changelog <hour> <main entries> <other entries>: writes the file and commits
# it at that hour. An entry is "Area: Title"; the credit is added here.
changelog() {
  {
    printf '## Main changes\n- Version: 0.20.1\n'
    credited "$2"
    printf '## Other changes\n'
    credited "$3"
  } >"$QU_REPO_ROOT/CHANGELOG.md"
  git -C "$QU_REPO_ROOT" add CHANGELOG.md
  GIT_COMMITTER_DATE="2026-01-01T$1:00:00Z" \
    git -C "$QU_REPO_ROOT" commit --quiet --allow-empty -m "at $1"
}

credited() {
  [[ -z "$1" ]] || printf '%s\n' "$1" |
    sed -E 's/^([^:]+): (.*)$/- \1: **\2** (by @a, @b | PR #12 | Closes #3, #4)/'
}

# says <name> <channel> <expected text>
says() {
  local got
  if ! got="$(python3 "$SCRIPT" --channel "$2" 2>"$TMP/log")"; then
    fail "$1" "$(cat "$TMP/log")"
  elif [[ "$got" == "$3" ]]; then
    pass "$1"
  else
    fail "$1" "got: $got"
  fi
}

# --- the two channels -------------------------------------------------------

changelog 01 'Tools: Old main' 'Files: Old other'
# Above the older ones in its section, and still newer than all of them.
changelog 02 $'Tools: New main\nTools: Old main' 'Files: Old other'
changelog 03 $'Tools: New main\nTools: Old main' $'Files: Old other\nFiles: Newest'

says "a dev build has everything, newest first, without credits" dev \
  $'• Files: Newest\n• Tools: New main\n• Tools: Old main\n• Files: Old other'
says "a release has the main changes in the file's order, then the line" release \
  $'• Tools: New main\n• Tools: Old main\nFull list on GitHub'

changelog 04 '' ''
says "a dev build with no entries has no text" dev ''
says "a release with no main changes has the line alone" release \
  'Full list on GitHub'

# --- whose entry it is ------------------------------------------------------

changelog 05 '' "Windows: An installer
macOS: Long text
Linux: A package
iOS: A prompt
Desktop: A side bar
Firmware: No longer stops on Macs
Files: On an iPhone or iPad, a folder
Apps: Built on this computer
Fixed: A PC without the runtime"
says "entries only about another platform are left out" dev ''
grep -q '^Not for Android: • Firmware: No longer stops on Macs$' "$TMP/log" &&
  pass "and the log says which" || fail "and the log says which" "$(cat "$TMP/log")"

changelog 06 '' "Android: Works with a Flipper a computer uses
Android and iOS: A hex pad
Files: Works on Windows and Android
CLI: Copy on a phone and a desktop
Desktop: A menu like the phone's
Interface: Two windows
Tools: A MAC address"
says "entries about Android too, or about no platform, are kept" dev \
  "• Android: Works with a Flipper a computer uses
• Android and iOS: A hex pad
• Files: Works on Windows and Android
• CLI: Copy on a phone and a desktop
• Interface: Two windows
• Tools: A MAC address"

# --- 500 characters ---------------------------------------------------------

# A title that makes the entry "• A: <title>" exactly $1 characters long.
long() { printf 'A: %s' "$(printf 'x%.0s' $(seq 1 $(($1 - 5))))"; }
entry() { printf '• %s' "$(long "$1")"; }

changelog 07 "$(long 500)" ''
says "a dev build uses all 500" dev "$(entry 500)"
says "a release keeps room for its line" release 'Full list on GitHub'
changelog 08 "$(long 501)" ''
says "and no more than 500" dev ''
changelog 09 "$(long 480)" ''
says "a release uses all 500 too" release "$(entry 480)"$'\nFull list on GitHub'
changelog 10 "$(long 481)" ''
says "and no more than 500 either" release 'Full list on GitHub'

changelog 11 "$(long 300)"$'\nB: '"$(long 300)"$'\nTools: Short' ''
says "one that does not fit makes way for a shorter one" dev \
  "$(entry 300)"$'\n• Tools: Short'
grep -q '^Did not fit: • B: ' "$TMP/log" &&
  pass "and the log says so" || fail "and the log says so" "$(cat "$TMP/log")"

# --- what it is run on ------------------------------------------------------

python3 "$SCRIPT" --channel dev 2>/dev/null >"$TMP/out"
[[ "$(tail -c 1 "$TMP/out")" == t ]] &&
  pass "no line break at the end" || fail "no line break at the end"

git clone --quiet --depth 1 "file://$QU_REPO_ROOT" "$TMP/shallow"
if out="$(QU_REPO_ROOT="$TMP/shallow" python3 "$SCRIPT" --channel dev 2>&1)"; then
  fail "a shallow checkout is refused" "$out"
elif [[ "$out" == *"The checkout is shallow"* ]]; then
  pass "a shallow checkout is refused"
else
  fail "a shallow checkout is refused" "$out"
fi

# The real one, which is what the next build sends. Not as a dev build: this
# may be a shallow checkout.
unset QU_REPO_ROOT
out="$(python3 "$SCRIPT" --channel release 2>/dev/null)"
[[ "$out" == *"Full list on GitHub" && "$out" != *"**"* && "$out" != *"PR #"* ]] &&
  pass "the committed CHANGELOG.md" || fail "the committed CHANGELOG.md" "$out"

if ((failures)); then
  printf '%s case(s) failed.\n' "$failures"
  exit 1
fi
echo "play_whats_new.py: all cases passed."
