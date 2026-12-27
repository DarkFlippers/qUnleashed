#!/usr/bin/env bash
# Covers play_whats_new.py.
#
# Its text goes to Google Play with the build and is first read there, and an
# upload cannot be rehearsed. So this is where a wrong one shows.
#
# Every page here is written by `release_body.sh`, not by hand: what matters is
# that the one can read what the other writes.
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

# What `release_body.sh` needs of a run. The attempt is the first one, as for
# almost every build, whatever the run this is in.
export GITHUB_SERVER_URL=https://github.com
export GITHUB_REPOSITORY=DarkFlippers/qUnleashed
export GITHUB_RUN_ATTEMPT=1

export QU_REPO_ROOT="$TMP/repo"
git init --quiet "$QU_REPO_ROOT"
git -C "$QU_REPO_ROOT" config user.email t@example.com
git -C "$QU_REPO_ROOT" config user.name Test
git -C "$QU_REPO_ROOT" config core.autocrlf false

# changelog <main entries> <other entries>: writes the file and commits it. An
# entry is "Area: Title"; the credit is added here.
changelog() {
  {
    printf '## Main changes\n- Version: 0.20.1\n'
    credited "$1"
    printf '## Other changes\n'
    credited "$2"
  } >"$QU_REPO_ROOT/CHANGELOG.md"
  commit 'Files: A commit subject (#12)'
}

credited() {
  [[ -z "$1" ]] || printf '%s\n' "$1" |
    sed -E 's/^([^:]+): (.*)$/- \1: **\2** (by @a, @b | PR #12 | Closes #3, #4)/'
}

commit() {
  git -C "$QU_REPO_ROOT" add CHANGELOG.md
  git -C "$QU_REPO_ROOT" commit --quiet --allow-empty -m "$1"
}

# A dev build of what is there now, for the next one to be compared with.
built() { git -C "$QU_REPO_ROOT" tag -f dev >/dev/null; }

# text <channel>: what Google Play shows for a build of what is there now. Its
# page is in $TMP/page. Without a page it fails: an empty one gives a text too.
text() {
  GITHUB_SHA="$(git -C "$QU_REPO_ROOT" rev-parse HEAD)" \
    bash "$HERE/release_body.sh" --channel "$1" --summary 'version: 1' \
    >"$TMP/page" 2>"$TMP/log" &&
    python3 "$SCRIPT" --channel "$1" "$TMP/page" 2>"$TMP/log"
}

# says <name> <channel> <expected text>
says() {
  local got
  if ! got="$(text "$2")"; then
    fail "$1" "$(cat "$TMP/log")"
  elif [[ "$got" == "$3" ]]; then
    pass "$1"
  else
    fail "$1" "got: $got"
  fi
}

# has <name> <page or log> <line>: about the last text.
has() {
  grep -qxF -- "$3" "$TMP/$2" && pass "$1" || fail "$1" "$(cat "$TMP/$2")"
}

NO_ENTRY='Small internal changes. Full list on GitHub'

# --- a dev build ------------------------------------------------------------

changelog 'Tools: Old main' 'Files: Old other'
says "the first dev build ever has everything" dev \
  $'• Tools: Old main\n• Files: Old other'

built
changelog $'Tools: New main\nTools: Old main' $'Files: Old other\nFiles: New other'
says "a dev build has what the one before it did not, without credits" dev \
  $'• Tools: New main\n• Files: New other'

built
commit 'Files: Another commit subject (#13)'
says "with nothing added it has a line for that, and names no commit" dev "$NO_ENTRY"
has "though its page lists them" page '- Files: Another commit subject (#13)'

built
GITHUB_RUN_ATTEMPT=2 says "a rebuild does not have it" dev 'Full list on GitHub'

# --- a release --------------------------------------------------------------

changelog $'Tools: Second\nTools: First' 'Files: Other'
says "a release has the main changes in the file's order, then the line" release \
  $'• Tools: Second\n• Tools: First\nFull list on GitHub'
changelog '' 'Files: Other'
says "with no main changes it has the line alone" release 'Full list on GitHub'
changelog '' ''
says "and with no entries at all" release 'Full list on GitHub'

# --- whose entry it is ------------------------------------------------------

# From here on every entry is new.
built

changelog '' "Windows: An installer
macOS: Long text
Linux: A package
iOS: A prompt
Desktop: A menu like the phone's
Firmware: No longer stops on Macs
Files: On an iPhone or iPad, a folder
Apps: Built on this computer
Fixed: A PC without the runtime"
says "entries only about another platform are left out" dev "$NO_ENTRY"
has "by the title too" log 'Not for Android: • Firmware: No longer stops on Macs'

changelog '' "Android: Works with a Flipper a computer uses
Android and iOS: A hex pad
Files: Works on Windows and Android
CLI: Copy on a phone and a desktop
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

changelog "$(long 500)" ''
says "a dev build uses all 500" dev "$(entry 500)"
says "a release keeps room for its line" release 'Full list on GitHub'
changelog "$(long 501)" ''
says "and no more than 500, which does not make the change small" dev \
  'Full list on GitHub'
changelog "$(long 480)" ''
says "a release uses all 500 too" release "$(entry 480)"$'\nFull list on GitHub'
changelog "$(long 481)" ''
says "and no more than 500 either" release 'Full list on GitHub'

changelog "$(long 300)"$'\nB: '"$(long 300)"$'\nTools: Short' ''
says "one that does not fit makes way for a shorter one" dev \
  "$(entry 300)"$'\n• Tools: Short'
has "and the log says so" log "Did not fit: • B: $(long 300)"

# --- what it is run on ------------------------------------------------------

python3 "$SCRIPT" --channel dev "$TMP/page" 2>"$TMP/log" >"$TMP/out" || true
[[ "$(tail -c 1 "$TMP/out")" == t ]] &&
  pass "no line break at the end" ||
  fail "no line break at the end" "$(cat "$TMP/log")"

# The step then fails, and the build goes up without a text.
if out="$(python3 "$SCRIPT" --channel dev "$TMP/no-page" 2>/dev/null)"; then
  fail "without a page there is no text" "$out"
else
  pass "without a page there is no text"
fi

# The real one. Each of its bullets is in the text or in the log, so a changelog
# in a new format fails here, and does not reach Google Play as a build with
# nothing to say.
#
# committed <channel> <how many of its sections the text is made from>
committed() {
  local name="the committed CHANGELOG.md, $1" bullets out told
  bullets="$(awk -v last="$2" \
    '/^## / { n++ } n <= last && /^- / && !/^- Version: /' \
    "$QU_REPO_ROOT/CHANGELOG.md" | wc -l)"
  if ! out="$(python3 "$SCRIPT" --channel "$1" "$TMP/page" 2>"$TMP/log")"; then
    fail "$name" "$(cat "$TMP/log")"
    return
  fi
  told="$(printf '%s\n' "$out" | cat - "$TMP/log" | grep -c '• ')" || true
  if ((told == bullets)) && [[ "$out" != *"**"* && "$out" != *"PR #"* ]]; then
    pass "$name"
  else
    fail "$name" "$told of $bullets entries: $out"
  fi
}

export QU_REPO_ROOT="$HERE/../.."
text release >/dev/null || fail "the committed CHANGELOG.md has a page" "$(cat "$TMP/log")"
committed release 1
committed dev 2

if ((failures)); then
  printf '%s case(s) failed.\n' "$failures"
  exit 1
fi
echo "play_whats_new.py: all cases passed."
