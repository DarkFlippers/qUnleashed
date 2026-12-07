#!/usr/bin/env bash
# Covers check_changelog.sh.
#
# A format gate has two failure modes and the quiet one is worse: a gate that
# blocks everything gets noticed on the first push, while a gate that permits
# the drift it exists to catch looks green for weeks. Every case below names
# the mutation it would catch, because the guard's whole value is that it fails
# on the two things that actually shipped - a version line disagreeing with
# pubspec, and a bullet crediting nobody.
set -Eeuo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CHECK="$HERE/check_changelog.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
failures=0
NL=$'\n'

pass() { printf '  ok    %s\n' "$1"; }
fail() { printf '  FAIL  %s\n' "$1"; failures=$((failures + 1)); }

# No suffix after the X's: BSD mktemp follows mkstemp(3) and rejects one, and
# `scripts-bsd` in ci.yml runs this file on macOS.
pubspec_with() {
  local f
  f="$(mktemp "$TMP/pubspec-XXXXXX")"
  printf 'name: qunleashed\nversion: %s\n' "$1" >"$f"
  printf '%s' "$f"
}

changelog_with() {
  local f
  f="$(mktemp "$TMP/changelog-XXXXXX")"
  printf '%s\n' "$1" >"$f"
  printf '%s' "$f"
}

# The same, with every line ending CRLF. Written byte by byte rather than by
# substituting into a here-string, because the fault under test is the bytes.
changelog_crlf() {
  local f
  f="$(mktemp "$TMP/crlf-XXXXXX")"
  printf '%s\n' "$1" | sed 's/$/\r/' >"$f"
  printf '%s' "$f"
}

# Asserts the guard accepts. Output is shown on failure, since a gate that
# refuses a good file is the mode a developer meets first.
accepts() {
  local label="$1" changelog="$2" pubspec="$3" out
  if out="$(bash "$CHECK" "$changelog" "$pubspec" 2>&1)"; then
    pass "$label"
  else
    fail "$label was refused: $out"
  fi
}

# Asserts the guard refuses, AND that it refused for the stated reason rather
# than tripping over something else in the fixture - the "passed for the wrong
# mechanism" trap this repository has hit four times.
refuses() {
  local label="$1" changelog="$2" pubspec="$3" because="$4" out
  if out="$(bash "$CHECK" "$changelog" "$pubspec" 2>&1)"; then
    fail "$label was accepted"
  elif ! grep -qF "$because" <<<"$out"; then
    fail "$label refused for the wrong reason: $out"
  else
    pass "$label rejected"
  fi
}

GOOD='## Main changes
- Version: 0.16.0
- Tools: **A headline** (by @mishamyte | PR #264 | Closes #142)
- Archive: **A smaller one** (by @apfxtech)
## Other changes
- Quality: **Several issues** (by @mishamyte | PR #260 | Closes #1, #2)
- Fixed: **An upstream port** (OFW PR 4462 | by @kormax)
- Docs: **A fix with no issue** (by @mishamyte | PR #247)'

PUBSPEC="$(pubspec_with 0.16.0)"

echo "the shape it is meant to accept"
accepts "a well-formed changelog" "$(changelog_with "$GOOD")" "$PUBSPEC"
accepts "a pubspec carrying a stale build number" \
  "$(changelog_with "$GOOD")" "$(pubspec_with '0.16.0+108370')"

echo
echo "the version line, which is what actually went wrong"
# Mutation it catches: dropping the pubspec comparison entirely. This is the
# defect that shipped - the file said 0.15.0 while 0.16.0-dev was published.
refuses "a version that disagrees with pubspec" \
  "$(changelog_with "$GOOD")" "$(pubspec_with 0.17.0)" \
  "CHANGELOG.md says 0.16.0 and pubspec.yaml says 0.17.0"
refuses "a version line with a 'changes since' clause" \
  "$(changelog_with "${GOOD/- Version: 0.16.0/- Version: 0.16.0 (build 108370), changes since 0.15.0}")" \
  "$PUBSPEC" "and nothing else"
refuses "no version line at all" \
  "$(changelog_with "${GOOD/- Version: 0.16.0$NL/}")" "$PUBSPEC" \
  "must carry a line"
# Mutation it catches: `grep -m1` without a count check. Two version lines is
# what a merge conflict resolution leaves behind, and version drift is the one
# thing this guard exists to catch.
refuses "two version lines" \
  "$(changelog_with '## Main changes
- Version: 0.16.0
- Tools: **A thing** (by @mishamyte)
- Version: 9.9.9
## Other changes
- Fixed: **OK** (by @apfxtech)')" "$PUBSPEC" "must carry exactly one"

# Mutation it catches: dropping the CR check. Every pattern below it is
# anchored, so a CRLF file fails on a runner with four errors that name
# headings, bullets and credits - and none of them says "line endings".
refuses "a CRLF changelog" \
  "$(changelog_crlf "$GOOD")" "$PUBSPEC" "CRLF line endings"

# Mutation it catches: dropping the `q` from the pubspec reader, which would
# make the LAST version line win. Survived the whole suite before this case.
refuses "a pubspec whose first version line is not its last" \
  "$(changelog_with "$GOOD")" "$(pubspec_with '9.9.9
version: 0.16.0')" "says 0.16.0 and pubspec.yaml says 9.9.9"

refuses "a two-part version" \
  "$(changelog_with "${GOOD/- Version: 0.16.0/- Version: 0.16}")" \
  "$(pubspec_with 0.16.0)" "and nothing else"

echo
# `Sub-GHz` is this project's own spelling and the class had no hyphen, so the
# first person to write it as an area got told the line must read what it
# already read. The credit-only bullet passed because `(` is not whitespace.
accepts "a hyphenated area" "$(changelog_with '## Main changes
- Version: 0.16.0
- Sub-GHz: **A hyphenated area** (by @mishamyte | PR #264)
## Other changes
- Pixel Draw: **A space in the area** (by @apfxtech)')" "$PUBSPEC"

echo
echo "the credit, which was the point of adopting this"
# Mutation it catches: making the attribution clause optional.
refuses "a bullet crediting nobody" \
  "$(changelog_with "${GOOD/ (by @apfxtech)/}")" "$PUBSPEC" \
  "no well-formed credit"
refuses "a credit missing the @" \
  "$(changelog_with "${GOOD/(by @apfxtech)/(by apfxtech)}")" "$PUBSPEC" \
  "no well-formed credit"
refuses "a PR number that is not a number" \
  "$(changelog_with "${GOOD/PR #247/PR #two-four-seven}")" "$PUBSPEC" \
  "no well-formed credit"
refuses "a Closes with no number" \
  "$(changelog_with "${GOOD/Closes #142/Closes}")" "$PUBSPEC" \
  "no well-formed credit"
# Every author of a pull request is named, comma-separated, and nothing else
# spells two. Mutations they catch: dropping the `(, @name)*` arm (the first),
# and putting a `| and @name` arm back or letting the second handle lose its
# `@` (the other two).
accepts "two authors in one credit"   "$(changelog_with "${GOOD/(by @apfxtech)/(by @apfxtech, @mishamyte)}")" "$PUBSPEC"
# Mutations it catches: the OFW arm keeping one handle, and `*` becoming `?`.
accepts "three authors of an upstream port"   "$(changelog_with "${GOOD/by @kormax/by @kormax, @apfxtech, @mishamyte}")" "$PUBSPEC"
# Mutation it catches: making the comma optional.
refuses "two authors with no comma"   "$(changelog_with "${GOOD/(by @apfxtech)/(by @apfxtech @mishamyte)}")" "$PUBSPEC"   "no well-formed credit"
# One pull request per bullet. Mutation it catches: the `(, #N)*` arm back on PR.
refuses "two pull requests in one credit"   "$(changelog_with "${GOOD/PR #260 |/PR #260, #261 |}")" "$PUBSPEC"   "no well-formed credit"
refuses "a second author missing its @"   "$(changelog_with "${GOOD/(by @apfxtech)/(by @apfxtech, mishamyte)}")" "$PUBSPEC"   "no well-formed credit"
refuses "a second author after a pipe"   "$(changelog_with "${GOOD/(by @apfxtech)/(by @apfxtech | and @mishamyte)}")" "$PUBSPEC"   "no well-formed credit"
refuses "a handle that is only punctuation"   "$(changelog_with "${GOOD/(by @apfxtech)/(by @-----)}")" "$PUBSPEC"   "no well-formed credit"
refuses "a bullet whose body is only its credit"   "$(changelog_with '## Main changes
- Version: 0.16.0
- Tools: (by @mishamyte)
## Other changes
- Fixed: **Fine** (by @apfxtech)')" "$PUBSPEC" "must open with an area and a colon"
refuses "a credit that is not last on the line" \
  "$(changelog_with "${GOOD/ (by @apfxtech)/ (by @apfxtech) and more text}")" \
  "$PUBSPEC" "no well-formed credit"

echo
echo "the title, one per pull request"
# Fixtures written out rather than substituted: the rule is about `**`, and a
# `*` in a ${var/pattern/} pattern is a glob. Each line is credited properly,
# so the only fault reported is the one the case names.
# Mutation it catches: dropping the title check.
refuses "a title that is not in bold" "$(changelog_with '## Main changes
- Version: 0.16.0
- Tools: A thing (by @mishamyte)
## Other changes
- Fixed: **OK** (by @apfxtech)')" "$PUBSPEC" "the pull request's title, in bold"
# Mutation it catches: widening `[[:upper:][:digit:]]` to any character.
refuses "a title that starts in lower case" "$(changelog_with '## Main changes
- Version: 0.16.0
- Tools: **a thing** (by @mishamyte)
## Other changes
- Fixed: **OK** (by @apfxtech)')" "$PUBSPEC" "from a capital letter"
# Mutation it catches: dropping the ` \(` that ties the title to the credit.
refuses "prose between the title and the credit" "$(changelog_with '## Main changes
- Version: 0.16.0
- Tools: **A thing** - and what it does (by @mishamyte)
## Other changes
- Fixed: **OK** (by @apfxtech)')" "$PUBSPEC" "nothing between it and the credit"
# Mutation it catches: the body back to `[^*]*`, which refuses a glob.
accepts "a title with a single asterisk" "$(changelog_with '## Main changes
- Version: 0.16.0
- Sub-GHz: **Open *.sub files from the archive** (by @mishamyte)
## Other changes
- Fixed: **OK** (by @apfxtech)')" "$PUBSPEC"
# Mutation it catches: the body widened to `.*`, which runs on past the bold.
refuses "a second bold span" "$(changelog_with '## Main changes
- Version: 0.16.0
- Tools: **A thing** and **Another** (by @mishamyte)
## Other changes
- Fixed: **OK** (by @apfxtech)')" "$PUBSPEC" "nothing between it and the credit"
# Mutation it catches: letting any bracket follow the title.
refuses "a note in brackets before the credit" "$(changelog_with '## Main changes
- Version: 0.16.0
- Tools: **A thing** (Windows only) (by @mishamyte)
## Other changes
- Fixed: **OK** (by @apfxtech)')" "$PUBSPEC" "nothing between it and the credit"
# Mutation it catches: crediting from the end of the line when the title held,
# which lets a first bracket carry a second pull request past the PR rule.
refuses "a second credit ahead of the real one" "$(changelog_with '## Main changes
- Version: 0.16.0
- Tools: **A thing** (by @mishamyte | PR #260, #261) (by @mishamyte | PR #1)
## Other changes
- Fixed: **OK** (by @apfxtech)')" "$PUBSPEC" "no well-formed credit"
# Mutation it catches: skipping the credit when the title failed, which would
# leave the second fault for the next push.
refuses "a bullet wrong in its title is still checked for its credit" "$(changelog_with '## Main changes
- Version: 0.16.0
- Tools: A thing (by mishamyte)
## Other changes
- Fixed: **OK** (by @apfxtech)')" "$PUBSPEC" "no well-formed credit"
# A credit gone wrong behind a sound title is one fault. Mutation it catches:
# dropping the branch that recognises it, which blames the title as well.
out="$(bash "$CHECK" "$(changelog_with '## Main changes
- Version: 0.16.0
- Tools: **A thing** (PR #1 | by @mishamyte)
## Other changes
- Fixed: **OK** (by @apfxtech)')" "$PUBSPEC" 2>&1 || true)"
if [[ "$(grep -c '^::error::Line' <<<"$out")" -eq 1 ]] && grep -qF "no well-formed credit" <<<"$out"; then
  pass "a misspelt credit after a sound title is told only about its credit"
else
  fail "a misspelt credit after a sound title was not told exactly its credit: $out"
fi
accepts "a title that starts with a digit" "$(changelog_with '## Main changes
- Version: 0.16.0
- Tools: **64-bit ARM builds** (by @mishamyte)
## Other changes
- Fixed: **OK** (by @apfxtech)')" "$PUBSPEC"

echo
echo "the sections"
refuses "no Main changes heading" \
  "$(changelog_with '- Version: 0.16.0
- Tools: **A thing** (by @mishamyte)
## Other changes
- Fixed: **Another** (by @apfxtech)')" "$PUBSPEC" "exactly one '## Main changes'"
refuses "no Other changes heading" \
  "$(changelog_with '## Main changes
- Version: 0.16.0
- Tools: **A thing** (by @mishamyte)')" "$PUBSPEC" "exactly one '## Other changes'"
refuses "the sections the wrong way round" \
  "$(changelog_with '## Other changes
- Version: 0.16.0
- Tools: **A thing** (by @mishamyte)
## Main changes
- Archive: **Another** (by @apfxtech)')" "$PUBSPEC" "must come before"
refuses "a duplicated heading" \
  "$(changelog_with "$GOOD
## Other changes
- Tools: **Again** (by @mishamyte)")" "$PUBSPEC" "exactly one '## Other changes'"

echo
echo "the bullet shape"
refuses "an asterisk bullet" \
  "$(changelog_with "${GOOD/- Archive: /* Archive: }")" \
  "$PUBSPEC" "not '* '"
# Mutation it catches: the colon made optional. The title check would refuse
# the line too, but naming a rule the line did not break.
refuses "an area with no colon" \
  "$(changelog_with "${GOOD/- Archive: /- Archive }")" \
  "$PUBSPEC" "must open with an area and a colon"
refuses "a bullet with no area" \
  "$(changelog_with "${GOOD/- Archive: /- }")" \
  "$PUBSPEC" "must open with an area and a colon"
refuses "an area with nothing after the colon" \
  "$(changelog_with '## Main changes
- Version: 0.16.0
- Archive:
## Other changes
- Tools: **A thing** (by @mishamyte)')" "$PUBSPEC" "must open with an area and a colon"
# A standalone fixture, not a substitution: `${GOOD/## Other changes/...}` is
# parsed as `${GOOD/#...}`, the anchor-at-start form, so it quietly substitutes
# nothing - the same trap two earlier fixtures in this file fell into. The space
# sits on a heading line, so the bullet loop never sees it and the only fault
# reported is the one this case names.
#
# Built by printf rather than written out, because a trailing space does not
# survive being saved - an editor strips it, and so did the tooling that wrote
# this file, which is how this case spent two revisions testing nothing. The
# space is a line of its own, which no other check looks at: not a heading, not
# a bullet, not the version line. Two earlier versions of this case did not
# isolate - a space after a credit breaks the `)$` anchor, and a space after a
# heading breaks the heading match - so each caught its mutation by collateral
# damage rather than by the rule it names. Verified by disabling only the
# whitespace complaint: this case is the one that fails, and it fails saying so.
changelog_trailing_space() {
  local f
  f="$(mktemp "$TMP/trail-XXXXXX")"
  printf '## Main changes\n- Version: 0.16.0\n- Tools: **A thing** (by @mishamyte)\n## Other changes\n- Fixed: **OK** (by @apfxtech)\n%s\n' \
    ' ' >"$f"
  printf '%s' "$f"
}
refuses "trailing whitespace" "$(changelog_trailing_space)" "$PUBSPEC" \
  "Trailing whitespace"

echo
echo "it names everything at once"
# One push should surface every problem, not the first one. Four faults here.
# The bullet with no area is reported once: the shape check ends that line, so
# dropping its `continue` reports it again for its title.
out="$(bash "$CHECK" \
  "$(changelog_with '## Main changes
- Version: 0.16.0
- Archive: **Credits nobody**
- **No area** (by @mishamyte)
## Other changes
* Fixed: **An asterisk bullet** (by @apfxtech)')" \
  "$(pubspec_with 0.17.0)" 2>&1 || true)"
reported="$(grep -c '^::error::' <<<"$out")"
# Version mismatch, the uncredited bullet, the one with no area, the
# asterisk, and the summary.
if [[ "$reported" -eq 5 ]]; then
  pass "four faults and a summary are all reported"
else
  fail "expected five ::error:: lines, got $reported: $out"
fi

echo
echo "the repository's own file"
accepts "the committed CHANGELOG.md" "$HERE/../../CHANGELOG.md" "$HERE/../../pubspec.yaml"

echo
if (( failures )); then
  echo "$failures failed"
  exit 1
fi
echo "all passed"
