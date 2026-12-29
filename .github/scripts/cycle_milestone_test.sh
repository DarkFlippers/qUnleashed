#!/usr/bin/env bash
# Covers cycle_milestone.sh.
#
# Offline: `gh` is a stand-in that answers from variables and records what it
# was asked. The whole list of calls is compared, arguments included, because
# what matters most is what was NOT asked for - nothing may be closed or
# created after a lookup that failed. The stand-in cannot run a `--jq` filter,
# so a changed filter has to be tried against the real API by hand.
set -Eeuo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$HERE/cycle_milestone.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
failures=0

pass() { printf '  ok    %s\n' "$1"; }
fail() {
  printf '  FAIL  %s\n' "$1"
  [[ -n "${2:-}" ]] && printf '%s\n' "$2" | sed 's/^/          /'
  failures=$((failures + 1))
}

# FAILS names the one kind of call that GitHub refuses.
mkdir "$TMP/bin"
cat >"$TMP/bin/gh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$CALLS"
case "$*" in
  *' -X PATCH '*) call=close answer='' ;;
  *' -X POST '*) call=create answer=21 ;;
  *'/milestones?'*) call=list answer="$MILESTONES" ;;
  *'/issues?'*) call=items answer="$ITEMS" ;;
  *) call=unknown FAILS=unknown ;;
esac
if [[ "$call" == "$FAILS" ]]; then
  echo "gh: refused ($call)" >&2
  exit 1
fi
if [[ -n "$answer" ]]; then printf '%s\n' "$answer"; fi
STUB
chmod +x "$TMP/bin/gh"

LIST='api repos/o/r/milestones?state=all&per_page=100 --paginate --jq .[] | [.number, .state, .open_issues, .closed_issues, .title] | @tsv'
CLOSE='api -X PATCH repos/o/r/milestones/19 -f state=closed --silent'
CREATE='api -X POST repos/o/r/milestones -f title=0.20.1 --jq .number'
ITEMS_OF='api repos/o/r/issues?milestone=19&state=open&per_page=100 --paginate --jq .[] | "#\(.number) \(.title)"'

# One line of the lookup's answer: number state open closed title.
m() { printf '%s\t%s\t%s\t%s\t%s\n' "$@"; }
BACKLOG="$(m 7 open 27 22 Backlog)"
RELEASED="$(m 17 closed 0 151 0.19.0)"

# run <mode> <version> [NAME=VALUE...]
run() {
  local mode="$1" version="$2"
  shift 2
  : >"$TMP/calls"
  : >"$TMP/summary"
  status=0
  out="$(env -i PATH="$TMP/bin:$PATH" CALLS="$TMP/calls" GITHUB_REPOSITORY=o/r \
    GITHUB_STEP_SUMMARY="$TMP/summary" MILESTONES= ITEMS= FAILS= "$@" \
    bash "$SCRIPT" "$mode" "$version" 2>&1)" || status=$?
}

# expect <name> <status> <calls> <output>, both compared whole. Several calls
# are given one per line.
expect() {
  local name="$1" want_status="$2" want_calls="$3" want_out="$4" calls
  calls="$(cat "$TMP/calls")"
  if [[ "$status" == "$want_status" && "$calls" == "$want_calls" && "$out" == "$want_out" ]]; then
    pass "$name"
  else
    fail "$name" "exit $status, wanted $want_status
calls:  $calls
wanted: $want_calls
said:   $out
wanted: $want_out"
  fi
}

summary_says() {
  local got
  got="$(cat "$TMP/summary")"
  if [[ "$got" == "$2" ]]; then pass "$1"; else fail "$1" "summary: $got
wanted:  $2"; fi
}

UNREACHABLE='gh: refused (list)
::error::Could not list the milestones, so whether 0.20.1 has one is unknown.'
LEFT_BEHIND_ADVICE='Either the cycle changed its version and its work is filed there, or that version was released and its milestone never closed. docs/releasing.md, "Milestones", says what to do.'

echo "what it refuses"
for version in '' 0.20 v0.20.1 '0.20.1 '; do
  run close "$version"
  expect "the version '$version'" 1 '' \
    "::error::'$version' is not a major.minor.patch version; refusing to guess the milestone."
done
for mode in close ensure; do
  run "$mode" 0.20.1 FAILS=list
  expect "$mode does nothing when the milestones cannot be listed" 1 "$LIST" "$UNREACHABLE"
done
run open 0.20.1
expect "an unknown mode" 2 '' '::error::Usage: cycle_milestone.sh close|ensure <version>'

echo "a dev build"
run ensure 0.20.1
expect "creates the milestone" 0 "$LIST
$CREATE" '::notice::Created milestone 0.20.1 (#21).'

run ensure 0.20.1 MILESTONES="$RELEASED" FAILS=create
expect "is red when it cannot be created" 1 "$LIST
$CREATE" 'gh: refused (create)
::error::Could not create milestone 0.20.1.'

run ensure 0.20.1 MILESTONES="$BACKLOG
$(m 19 open 5 103 0.20.1)"
expect "leaves an open one alone" 0 "$LIST" \
  'Milestone 0.20.1 already exists (#19), with 5 open and 103 closed.'

run ensure 0.20.1 MILESTONES="$(m 19 closed 0 103 0.20.1)"
expect "does not reopen a closed one" 0 "$LIST" \
  '::warning::Milestone 0.20.1 (#19) exists but is closed, with 103 item(s) in it, while this cycle builds toward 0.20.1 - nothing can be filed in it. Reopen it, or move the cycle on.'

# A title that only contains the version is another milestone.
run ensure 0.20.1 MILESTONES="$(m 30 open 1 1 '0.20.1 final')
$(m 31 open 1 1 10.20.1)
$(m 32 open 1 1 0.20.10)"
expect "takes the title whole" 0 "$LIST
$CREATE" '::notice::Created milestone 0.20.1 (#21).'

echo "a release"
run close 0.20.1 MILESTONES="$BACKLOG
$(m 19 open 0 108 0.20.1)
$(m 20 open 6 1 0.21.0)"
expect "closes the milestone" 0 "$LIST
$CLOSE" 'Closed milestone 0.20.1 (#19).'
summary_says "and puts nothing in the summary" ''

run close 0.20.1 MILESTONES="$(m 19 open 0 108 0.20.1)" FAILS=close
expect "is red when it cannot be closed" 1 "$LIST
$CLOSE" 'gh: refused (close)
::error::Could not close milestone 0.20.1 (#19).'

run close 0.20.1 MILESTONES="$BACKLOG"
expect "says when there is none" 0 "$LIST" \
  '::warning::No milestone named 0.20.1. The cycle had none, or it was renamed or deleted - 0.20.1 is published either way, only the bookkeeping is missing.'

run close 0.20.1 MILESTONES="$(m 19 closed 0 108 0.20.1)"
expect "says when it was closed already" 0 "$LIST" \
  '::notice::Milestone 0.20.1 (#19) was already closed.'

run close 0.20.1 MILESTONES="$(m 19 open 2 108 0.20.1)" ITEMS='#762 macOS: one; two
#759 iOS: 100% done'
NAMED='Milestone 0.20.1 was closed with 2 open item(s) still in it - move them to Backlog: #762 macOS: one; two; #759 iOS: 100% done'
expect "names what is still open" 0 "$LIST
$CLOSE
$ITEMS_OF" "Closed milestone 0.20.1 (#19).
::warning::$NAMED"
summary_says "in the summary too" "$NAMED"

run close 0.20.1 MILESTONES="$(m 19 open 2 108 0.20.1)" FAILS=items
UNNAMED='Milestone 0.20.1 was closed with 2 open item(s) still in it - move them to Backlog: https://github.com/o/r/milestone/19 (their names could not be read)'
expect "closes it even when the names cannot be read" 0 "$LIST
$CLOSE
$ITEMS_OF" "Closed milestone 0.20.1 (#19).
gh: refused (items)
::warning::$UNNAMED"
summary_says "and links to them" "$UNNAMED"

run close 0.20.1 MILESTONES="$BACKLOG
$(m 19 open 0 0 0.20.1)
$(m 20 open 40 60 0.21.0)
$RELEASED"
expect "says when the milestone held nothing" 0 "$LIST
$CLOSE" 'Closed milestone 0.20.1 (#19).
::warning::Milestone 0.20.1 held nothing, so the work released as 0.20.1 is filed somewhere else. Still open: Backlog (#7), 0.21.0 (#20).'

run close 0.20.1 MILESTONES="$(m 19 open 0 0 0.20.1)"
expect "and when nothing else is open" 0 "$LIST
$CLOSE" 'Closed milestone 0.20.1 (#19).
::warning::Milestone 0.20.1 held nothing, so the work released as 0.20.1 is filed somewhere else. Still open: nothing.'

# Not empty either: nothing in it was finished.
run close 0.20.1 MILESTONES="$(m 19 open 1 0 0.20.1)" ITEMS='#762 macOS: one'
expect "does not call a milestone with open items empty" 0 "$LIST
$CLOSE
$ITEMS_OF" 'Closed milestone 0.20.1 (#19).
::warning::Milestone 0.20.1 was closed with 1 open item(s) still in it - move them to Backlog: #762 macOS: one'

echo "a cycle that changed its version"
# The build that makes the second milestone is the first that can say so.
run ensure 0.20.0 MILESTONES="$(m 18 open 2 49 0.19.1)"
expect "the first dev build names the old milestone" 0 "$LIST
${CREATE/0.20.1/0.20.0}" \
  "::warning::Still open, and older than 0.20.0: 0.19.1 (#18, 2 open and 49 closed). $LEFT_BEHIND_ADVICE
::notice::Created milestone 0.20.0 (#21)."

run ensure 0.20.0 MILESTONES="$BACKLOG
$(m 18 open 2 49 0.19.1)
$(m 19 open 0 0 0.20.0)"
expect "so does every later one" 0 "$LIST" \
  "::warning::Still open, and older than 0.20.0: 0.19.1 (#18, 2 open and 49 closed). $LEFT_BEHIND_ADVICE
Milestone 0.20.0 already exists (#19), with 0 open and 0 closed."

# Once, not beside "held nothing", which would be the same news again.
run close 0.20.0 MILESTONES="$(m 18 open 2 49 0.19.1)
$(m 19 open 0 0 0.20.0)"
expect "so does the release" 0 "$LIST
$CLOSE" "::warning::Still open, and older than 0.20.0: 0.19.1 (#18, 2 open and 49 closed). $LEFT_BEHIND_ADVICE
Closed milestone 0.20.0 (#19)."

run close 0.20.0 MILESTONES="$(m 18 open 2 49 0.19.1)"
expect "and a release that has no milestone" 0 "$LIST" \
  "::warning::Still open, and older than 0.20.0: 0.19.1 (#18, 2 open and 49 closed). $LEFT_BEHIND_ADVICE
::warning::No milestone named 0.20.0. The cycle had none, or it was renamed or deleted - 0.20.0 is published either way, only the bookkeeping is missing."

# older <title> <version>: whether a dev build of <version> warns about it.
older() {
  run ensure "$2" MILESTONES="$(m 18 open 0 0 "$1")
$(m 19 open 0 0 "$2")"
  if [[ "$out" == *"older than $2: $1 (#18"* ]]; then answer=yes; else answer=no; fi
}
while read -r title version want; do
  older "$title" "$version"
  if [[ "$answer" == "$want" && "$status" == 0 ]]; then
    pass "$title open while $version is built: $want"
  else
    fail "$title open while $version is built: $answer, wanted $want" "$out"
  fi
done <<'CASES'
0.9.0 0.10.0 yes
0.9.9 1.0.0 yes
0.20.0 0.20.1 yes
0.20.08 0.20.9 yes
0.20.7 0.20.08 yes
0.20.01 0.20.1 no
0.20.10 0.20.9 no
1.0.0 0.99.99 no
0.19 0.20.1 no
v0.19.0 0.20.1 no
CASES

echo
if ((failures)); then
  echo "$failures failed"
  exit 1
fi
echo "all passed"
