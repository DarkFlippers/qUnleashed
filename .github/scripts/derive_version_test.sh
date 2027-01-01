#!/usr/bin/env bash
# Covers derive_version.sh, which now turns every trigger into a build
# identity: a push to `main` as well as a release tag.
#
# A regression surfaces on the next merge rather than at the next release, now
# that `main` builds - but a wrong *value* still ships silently, because every
# consumer reads these variables with a `${VAR:-}` default or
# String.fromEnvironment. Nothing fails; a build just goes out claiming to be
# something it is not. That is why both modes are exercised and why the
# env-mode assertions pin the whole argument string and the defines literally.
#
# Every invocation runs under `env -i` so the developer's own QU_* secrets and
# GITHUB_REF_NAME cannot change a result, and the assertions that read git use
# a fixture repository rather than this checkout - `ci.yml` clones shallow and
# with no tags, so borrowing the ambient history was red in CI and green
# locally.
set -Eeuo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DERIVE="$HERE/derive_version.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
failures=0

pass() { printf '  ok    %s\n' "$1"; }
fail() { printf '  FAIL  %s\n' "$1"; failures=$((failures + 1)); }

# Runs the script with a clean environment. Extra NAME=VALUE pairs go before the
# command; the tag, when given, goes after `--print`.
run() { env -i PATH="$PATH" "$@" 2>/dev/null; }

# Asserts that a command fails. Every negative case shares this shape.
refutes() {
  local label="$1"; shift
  if "$@" >/dev/null 2>&1; then fail "$label was accepted"; else pass "$label rejected"; fi
}

# Writes a pubspec holding $1 as its version and echoes the path.
#
# The version comes from pubspec now (ADR 0014 §2), so a test that used to pass
# a tag has to supply one of these.
#
# mktemp and not a counter. Every call site is inside `$(...)`, so a counter
# would be incremented in a subshell and lost - every call would hand back
# the same path and the last writer would win.
pubspec_with() {
  local file
  file="$(mktemp "$TMP/pubspec-XXXXXX")"
  printf 'name: qunleashed\nversion: %s\n' "$1" > "$file"
  printf '%s' "$file"
}

# The published-version guard reads `git tag`, and there is no way to switch it
# off - a skip-the-guard lever in shipped CI code was its own hazard. So every
# assertion runs the guard for real, against a repository with no tags, and
# passes it by construction. NOTAGS is that repository; the guard's own
# assertions use PUBLISHED_REPO, which has some.
#
# Defined after fixture_repo and before its first use.

# A repository with $1 commits and the tags named after it, echoing its path.
#
# Owned rather than borrowed. These used to read the qUnleashed checkout's own
# tags and commits, which failed two ways at once: `ci.yml` checks out shallow
# and with no tags, so the guard assertion was red in CI and the exemption
# beside it passed vacuously - with no tags the loop never runs, so deleting the
# "building the tag that published it is allowed" branch would not have been
# caught. That branch is what lets a failed release job be re-run.
fixture_repo() {
  local commits="$1"; shift
  local dir
  dir="$(mktemp -d "$TMP/repo-XXXXXX")"
  (
    cd "$dir"
    git init -q .
    git config user.email t@example.com
    git config user.name Test
    local i
    for (( i = 0; i < commits; i++ )); do
      git commit -q --allow-empty -m "commit $i"
    done
    local tag
    for tag in "$@"; do git tag "$tag"; done
  ) >/dev/null 2>&1
  printf '%s' "$dir"
}

# A repository that has published 0.14.1, 0.10.10 and 0.11.0, built once
# because several assertions share it. The prefixes are the ones this project
# has used, including a `dev-` one, so the boundary cases below are checked
# against tag text that really occurs.
PUBLISHED_REPO="$(fixture_repo 3 beta-0.14.1 beta-0.10.10 dev-0.11.0)"
NOTAGS=QU_REPO_ROOT="$(fixture_repo 1)"

# --- --print mode -----------------------------------------------------------

echo "derive_version.sh --print"

# A branch build: no tag, so nothing to check the version against, which is the
# shape a push to `main` has and the reason §2 exists at all. The commit count
# is pinned so the assertion is about the name; the number has its own section.
COUNT=QU_COMMIT_COUNT=808

ok() {
  local pv="$1" want="$2" got file
  file="$(pubspec_with "$pv")"
  if ! got="$(run "$NOTAGS" "$COUNT" QU_PUBSPEC="$file" GITHUB_REF_TYPE=branch \
      GITHUB_REF_NAME=main bash "$DERIVE" --print)"; then got="<rejected>"; fi
  [[ "$got" == "$want 118080" ]] && pass "pubspec $pv -> $got" \
    || fail "pubspec $pv -> $got (want '$want 118080')"
}

ok "0.0.1"         "0.0.1"

# What pubspec_version.sh makes of a pubspec is that script's own suite; these
# two say this one takes its answer. Zero padding, because the tag is compared
# against it and `0.08.09` must not read as a different version from `0.8.9`.
# And a build number, which §6 derives: a stale `+` in pubspec means nothing.
ok "01.08.09"      "1.8.9"
ok "0.11.2+99999"  "0.11.2"

refute_pubspec() {
  local label="$1" pv="$2" file
  file="$(pubspec_with "$pv")"
  refutes "$label" run "$NOTAGS" "$COUNT" QU_PUBSPEC="$file" \
    GITHUB_REF_TYPE=branch GITHUB_REF_NAME=main bash "$DERIVE" --print
}
refute_pubspec "a pubspec with no version" "not-a-version"
refute_pubspec "a zero version"            "0.0.0"
refutes "an unknown flag"   run bash "$DERIVE" --bogus
refutes "a missing pubspec" run "$NOTAGS" "$COUNT" QU_PUBSPEC="$TMP/nope.yaml" \
  GITHUB_REF_TYPE=branch GITHUB_REF_NAME=main bash "$DERIVE" --print

# --- the build number -------------------------------------------------------
#
# §6: 110000 + commits × 10 + slot. Decoupled from the name, because §2 makes
# every dev build in a cycle share one name - so the name carries no ordering
# and the number has to carry all of it.

echo "derive_version.sh build number"

number() {
  local label="$1" want="$2" got
  shift 2
  if ! got="$(run "$NOTAGS" QU_PUBSPEC="$(pubspec_with 0.15.0)" "$@" \
      bash "$DERIVE" --print)"; then got="<rejected>"; fi
  [[ "$got" == "0.15.0 $want" ]] && pass "$label -> $got" \
    || fail "$label -> $got (want '0.15.0 $want')"
}

# A dev build takes slot 0; the tenth commit is ten higher than the first.
number "a dev build at 808 commits" 118080 \
  QU_COMMIT_COUNT=808 GITHUB_REF_TYPE=branch GITHUB_REF_NAME=main
number "one commit later"           118090 \
  QU_COMMIT_COUNT=809 GITHUB_REF_TYPE=branch GITHUB_REF_NAME=main

number "the first commit"           110010 \
  QU_COMMIT_COUNT=1 GITHUB_REF_TYPE=branch GITHUB_REF_NAME=main

# 0.20.0 was built from commit 1114, and its x86_64 APK carries 115141: up to
# then Flutter added up to 4000 to a per-ABI APK's number. A build from the
# next commit has to install over it. The old base gave 111150.
number "the commit after 0.20.0"    121150 \
  QU_COMMIT_COUNT=1115 GITHUB_REF_TYPE=branch GITHUB_REF_NAME=main

# A release takes the attempt, so re-running a failed release job produces a
# number the store has not already refused - and so a release tagged at a
# commit a dev build already came from differs from it.
number "a release, first attempt"   118081 \
  QU_COMMIT_COUNT=808 GITHUB_REF_TYPE=tag GITHUB_REF_NAME=0.15.0 GITHUB_RUN_ATTEMPT=1
number "a release, third attempt"   118083 \
  QU_COMMIT_COUNT=808 GITHUB_REF_TYPE=tag GITHUB_REF_NAME=0.15.0 GITHUB_RUN_ATTEMPT=3
number "a release with no attempt"  118081 \
  QU_COMMIT_COUNT=808 GITHUB_REF_TYPE=tag GITHUB_REF_NAME=0.15.0

# A dev re-run collides with itself, deliberately: the build is disposable, the
# rolling prerelease is overwritten anyway, and the fix is another commit.
number "a dev re-run collides"      118080 \
  QU_COMMIT_COUNT=808 GITHUB_REF_TYPE=branch GITHUB_REF_NAME=main GITHUB_RUN_ATTEMPT=4

refute_number() {
  local label="$1"; shift
  refutes "$label" run "$NOTAGS" QU_PUBSPEC="$(pubspec_with 0.15.0)" "$@" \
    GITHUB_REF_TYPE=branch GITHUB_REF_NAME=main bash "$DERIVE" --print
}
# Ten slots per commit and no more. A tenth attempt wants a new commit rather
# than a number that has run into the next one's.
refute_number "a tenth attempt" QU_COMMIT_COUNT=808 QU_CHANNEL=release GITHUB_RUN_ATTEMPT=10
refute_number "a count of zero" QU_COMMIT_COUNT=0
refute_number "a count that is not a number" QU_COMMIT_COUNT=lots

# --- the tag is checked against pubspec, not read for the version ------------

echo "derive_version.sh tag guard"

# Tag shapes the regex has to accept. This repository has tagged alpha- (22),
# beta- (22), dev- (7) and wip- (5); bare and v- are accepted too. Each agrees
# with the pubspec beside it, so each is a release that may be built - except
# dev-, which is refused outright now (see below).
agrees() {
  local tag="$1" pv="$2" got file
  file="$(pubspec_with "$pv")"
  if ! got="$(run "$NOTAGS" "$COUNT" QU_PUBSPEC="$file" bash "$DERIVE" --print -- "$tag")"
  then got="<rejected>"; fi
  [[ "$got" == "$pv "* ]] && pass "$tag agrees with $pv" \
    || fail "$tag against $pv -> $got"
}
agrees "alpha-0.8.4" "0.8.4"
agrees "beta-0.11.2" "0.11.2"
agrees "wip-0.3.6"   "0.3.6"
agrees "0.12.1"      "0.12.1"
agrees "v0.6.1"      "0.6.1"

# A dev- tag is refused, and this is the assertion that matters most in the
# file. `dev` is the rolling prerelease now, so mapping the prefix to the dev
# channel would make a pushed dev-0.15.0 delete and recreate that prerelease,
# leave its own tag with no release and no assets, label the binaries a dev
# build and take slot 0 - colliding with the dev build already made from that
# commit. Every job would have succeeded. Seven of this repository's tags are
# dev-, so it is the shape habit reaches for.
file="$(pubspec_with 0.15.0)"
refutes "a dev- tag"   run "$NOTAGS" "$COUNT" QU_PUBSPEC="$file" bash "$DERIVE" --print -- dev-0.15.0

# Anchored, which 0014's Consequences asked for: unanchored, a release
# candidate matched the release's version and built claiming to be it.
refutes "a release candidate suffix"   run "$NOTAGS" "$COUNT" QU_PUBSPEC="$file" bash "$DERIVE" --print -- beta-0.15.0-rc1
refutes "a fourth component"   run "$NOTAGS" "$COUNT" QU_PUBSPEC="$file" bash "$DERIVE" --print -- 0.15.0.1
refutes "anything after the patch"   run "$NOTAGS" "$COUNT" QU_PUBSPEC="$file" bash "$DERIVE" --print -- 0.15.0-hotfix

# Guard one. It would have failed the release of 2026-10-01, where the tag said
# 0.13.0 and the commit's pubspec still said 0.12.1.
file="$(pubspec_with 0.12.1)"
refutes "a tag that disagrees with pubspec" \
  run "$NOTAGS" "$COUNT" QU_PUBSPEC="$file" bash "$DERIVE" --print -- beta-0.13.0
refutes "a tag with no version in it" \
  run "$NOTAGS" "$COUNT" QU_PUBSPEC="$file" bash "$DERIVE" --print -- no-version-here

# Guard two, and the reason the automatic bump could be dropped: a version that
# has gone out cannot be built again. Against the owned fixture, which has
# published 0.14.1, 0.10.10 and 0.11.0.
in_repo() { run "$COUNT" QU_REPO_ROOT="$PUBLISHED_REPO" "$@"; }

file="$(pubspec_with 0.14.1)"
refutes "a version already published" \
  in_repo QU_PUBSPEC="$file" GITHUB_REF_TYPE=branch GITHUB_REF_NAME=main \
  bash "$DERIVE" --print

# Building the tag that published it is the one case where the match is
# expected, so it is allowed - otherwise re-running a release job would fail.
# Against the repository's own tags this passed vacuously: with none fetched
# the loop never ran, so deleting this branch of the guard would not have been
# caught, and that branch is what lets a failed release be rebuilt.
got="$(in_repo QU_PUBSPEC="$file" QU_COMMIT=aaaaaaa1 bash "$DERIVE" --print -- beta-0.14.1 || true)"
[[ "$got" == "0.14.1 118081" ]] && pass "rebuilding the tag that published it" \
  || fail "rebuilding beta-0.14.1 -> '$got'"

# The exemption is exact tag equality, so a *differently* tagged build of a
# published version is refused. Deliberate, and pinned here because it was
# accidental before anyone said so: going forward a release tag is the version
# itself, so the tag being rebuilt and the tag that published it are the same
# string. What this costs is that the seven historical `dev-*` versions can
# never be rebuilt - which is moot, since a `dev-*` tag is refused outright.
refutes "the same version under a different tag" \
  in_repo QU_PUBSPEC="$file" QU_COMMIT=aaaaaaa1 bash "$DERIVE" --print -- 0.14.1

# The boundaries on the version match. A false positive here hard-blocks every
# build of a legitimate new version, with an error telling the operator to bump
# a pubspec they just bumped.
got="$(in_repo QU_PUBSPEC="$(pubspec_with 0.10.1)" GITHUB_REF_TYPE=branch \
  GITHUB_REF_NAME=main bash "$DERIVE" --print || true)"
[[ "$got" == "0.10.1 118080" ]] && pass "0.10.1 is not blocked by beta-0.10.10" \
  || fail "0.10.1 against beta-0.10.10 -> '$got'"

got="$(in_repo QU_PUBSPEC="$(pubspec_with 0.1.1)" GITHUB_REF_TYPE=branch \
  GITHUB_REF_NAME=main bash "$DERIVE" --print || true)"
[[ "$got" == "0.1.1 118080" ]] && pass "0.1.1 is not blocked by dev-0.11.0" \
  || fail "0.1.1 against dev-0.11.0 -> '$got'"

# The guard has to be able to fail. Swallowing the read would make "no tag
# names this version" and "I could not read the tags" the same answer, and the
# second is the hole it exists to close.
refutes "a repository whose tags cannot be read" \
  run "$COUNT" QU_REPO_ROOT="$TMP/not-a-repo" QU_PUBSPEC="$file" \
  GITHUB_REF_TYPE=branch GITHUB_REF_NAME=main bash "$DERIVE" --print

# --- the commit count, derived rather than pinned ----------------------------
#
# Every assertion above pins QU_COMMIT_COUNT, so without these the formula's
# input is never exercised: neither `git rev-list --count` nor the refusal that
# stops a shallow checkout producing a plausible wrong number.
THREE_REPO="$(fixture_repo 3)"
got="$(run QU_REPO_ROOT="$THREE_REPO" QU_PUBSPEC="$(pubspec_with 0.15.0)" \
  GITHUB_REF_TYPE=branch GITHUB_REF_NAME=main bash "$DERIVE" --print || true)"
[[ "$got" == "0.15.0 110030" ]] && pass "the count comes from the repository" \
  || fail "a derived count -> '$got' (want '0.15.0 110030')"

SHALLOW_REPO="$TMP/shallow"
git clone -q --depth 1 "file://$THREE_REPO" "$SHALLOW_REPO" >/dev/null 2>&1
refutes "a shallow checkout" \
  run QU_REPO_ROOT="$SHALLOW_REPO" QU_PUBSPEC="$(pubspec_with 0.15.0)" \
  GITHUB_REF_TYPE=branch GITHUB_REF_NAME=main bash "$DERIVE" --print

# The default pubspec path, which every other assertion overrides - so a moved
# script or a wrong `../..` would fail all five build jobs with the suite green.
#
# The one case that cannot borrow a fixture repository, because QU_REPO_ROOT
# moves the default pubspec path with it, and that path is what is under test.
# So the guard runs against this repository and passes because the version it
# holds is unpublished - which the branch would already be failing CI over if
# it were not.
want="$("$HERE/pubspec_version.sh" "$HERE/../../pubspec.yaml")"
got="$(run "$COUNT" GITHUB_REF_TYPE=branch GITHUB_REF_NAME=main \
  bash "$DERIVE" --print || true)"
[[ "$got" == "$want 118080" ]] && pass "the default pubspec path resolves" \
  || fail "the default pubspec -> '$got' (want '$want 118080')"

# --- how the tag reaches the script -----------------------------------------

# The workflow passes the tag after `--` in all four call sites, so the arm that
# consumes it is load-bearing.
file="$(pubspec_with 0.11.2)"
refutes "a tag of --print is not read as a flag" \
  run "$NOTAGS" "$COUNT" QU_PUBSPEC="$file" bash "$DERIVE" --print -- --print

# `-- ""` is the tag-push shape: an empty argument after the separator. It has
# to fall back to the ref rather than be read as a tag.
got="$(run "$NOTAGS" "$COUNT" QU_PUBSPEC="$file" GITHUB_REF_TYPE=tag \
  GITHUB_REF_NAME=beta-0.11.2 bash "$DERIVE" --print -- "" || true)"
[[ "$got" == "0.11.2 118081" ]] && pass "-- with an empty tag falls back" \
  || fail "-- empty tag -> '$got'"

got="$(run "$NOTAGS" "$COUNT" QU_PUBSPEC="$file" GITHUB_REF_TYPE=tag \
  GITHUB_REF_NAME=beta-0.11.2 bash "$DERIVE" --print || true)"
[[ "$got" == "0.11.2 118081" ]] && pass "--print reads GITHUB_REF_NAME" \
  || fail "--print GITHUB_REF_NAME fallback -> '$got'"

# A branch ref is not a tag that failed to parse; it is the ordinary case.
got="$(run "$NOTAGS" "$COUNT" QU_PUBSPEC="$file" GITHUB_REF_TYPE=branch \
  GITHUB_REF_NAME=main bash "$DERIVE" --print || true)"
[[ "$got" == "0.11.2 118080" ]] && pass "a branch ref builds rather than failing" \
  || fail "a branch ref -> '$got'"

# And a ref the trigger did not call a tag must not be checked as one, however
# much it looks like one: GITHUB_REF_TYPE is what decides.
got="$(run "$NOTAGS" "$COUNT" QU_PUBSPEC="$file" GITHUB_REF_TYPE=branch \
  GITHUB_REF_NAME=release/0.99.0 bash "$DERIVE" --print || true)"
[[ "$got" == "0.11.2 118080" ]] && pass "a branch named like a tag is still a branch" \
  || fail "a tag-shaped branch -> '$got'"

# --- $GITHUB_ENV / $GITHUB_OUTPUT mode --------------------------------------

echo "derive_version.sh (workflow mode)"

# Starts the env file with a line in it, so truncation is visible, and echoes both
# files with the defines file, which is one line. That one is removed first, so a
# run that stops writing it cannot pass on the file of the run before. What the
# run says is kept for `said`.
DEFINES="$TMP/dart-defines.json"
SAID="$TMP/said"
run_env() {
  local out="$TMP/env" step="$TMP/out"
  echo "PRE_EXISTING=1" > "$out"; : > "$step"; rm -f "$DEFINES"
  env -i PATH="$PATH" GITHUB_ENV="$out" GITHUB_OUTPUT="$step" RUNNER_TEMP="$TMP" \
    "$@" bash "$DERIVE" >/dev/null 2>"$SAID" || return 1
  # Never a failure, or a script that stops early with exit code 0 would count
  # as one that refused.
  cat "$out" "$step" "$DEFINES" 2>/dev/null || true
}

# The commit defines are pinned wherever a test asserts the whole defines file,
# so these keep checking the shape they were written for rather than the SHA
# this checkout happens to sit on.
#
# The app's own commit is pinned to a value rather than to empty: a release
# build with no commit is fatal now - only the commit ties a store binary to a
# tree - so an empty one is no longer a usable fixture for an assertion about
# the file's shape. The submodule commits are pinned to empty, so their defines
# are absent rather than empty.
PINNED=(QU_COMMIT=aaaaaaa1 QU_COMMIT_FLIPPERLIB= QU_COMMIT_DARTUFBT=)

# Every run below asserts the shape of what reaches a build, not the guards, so
# each one is given a pubspec to read and a repository with no tags, where the
# published-version check passes.
# `GITHUB_REF_TYPE=tag` goes with each ref as well: without it a tag-shaped ref
# is a branch, which is the right default and the wrong fixture here.
BASE=("$NOTAGS" "$COUNT" QU_PUBSPEC="$(pubspec_with 0.11.2)")

# A release build, with everything it needs and nothing it does not. What a case
# passes comes last, so it wins.
RELEASE=("${BASE[@]}" "${PINNED[@]}" GITHUB_REF_TYPE=tag GITHUB_REF_NAME=beta-0.11.2)
release() { run_env "${RELEASE[@]}" "$@"; }

# Asserts the :: lines of the last run_env, notices too: $2, or none when empty.
said() {
  local got
  got="$(grep '^::' "$SAID" || true)"
  [[ "$got" == "$2" ]] && pass "$1" || fail "$1 -> '$got' (want '$2')"
}
# The same for a run of its own, which has to build.
warns() {
  local label="$1" want="$2"
  shift 2
  if [[ "$(run_env "$@")" == *QUNLEASHED_FLUTTER_BUILD_ARGS=* ]]; then said "$label" "$want"
  else fail "$label did not build: $(cat "$SAID")"; fi
}
SECRETS=(QU_BUILD_SERVER_URL=https://b QU_BUILD_SERVER_KEY=k QU_CARTO_KEY=c QU_SENTRY_DSN=d)

body=""
if ! body="$(release)"; then fail "a plain run exited non-zero"; fi

has() { grep -qxF -- "$2" <<<"$body" && pass "$1" || fail "$1 (missing: $2)"; }
has "appends, does not truncate"  "PRE_EXISTING=1"
has "writes the version name"     "QUNLEASHED_VERSION_NAME=0.11.2"
has "writes the version code"     "QUNLEASHED_VERSION_CODE=118081"
has "publishes the step outputs"  "version_name=0.11.2"
has "build args carry name+number and the file" \
  "QUNLEASHED_FLUTTER_BUILD_ARGS=--build-name=0.11.2 --build-number=118081 --dart-define-from-file=$DEFINES"
has "and the file carries the defines" \
  '{"QU_CHANNEL":"release","QU_COMMIT":"aaaaaaa1"}'

if ! body="$(release "${SECRETS[@]}" QU_SENTRY_DSN=https://k@o1.ingest.de.sentry.io/2)"; then
  fail "a run with every secret exited non-zero"
fi
has "folds in every secret" \
  '{"QU_CHANNEL":"release","QU_BUILD_SERVER_URL":"https://b","QU_BUILD_SERVER_KEY":"k","QU_CARTO_KEY":"c","QU_SENTRY_DSN":"https://k@o1.ingest.de.sentry.io/2","QU_COMMIT":"aaaaaaa1"}'
has "and keeps them out of the build args" \
  "QUNLEASHED_FLUTTER_BUILD_ARGS=--build-name=0.11.2 --build-number=118081 --dart-define-from-file=$DEFINES"

# ADR 0014 §5, and the string that has to match `BuildStamp.sentryRelease`
# exactly: the symbols are uploaded under this name and the events carry that
# one, so a disagreement puts the two in different releases and symbolication
# silently stops working.
#
# Asserted per channel rather than once, because the suffix is the part that
# differs and the release case is the one with no suffix at all.
# Named without the QUNLEASHED_ prefix every sibling carries, because that is
# the name `sentry_dart_plugin` reads from the environment - and in the plugin
# the environment outranks its own argument, so this line is the whole wiring.
has "names the Sentry release" \
  "SENTRY_RELEASE=qunleashed@0.11.2+118081"
has "and publishes it as an output" "sentry_release=qunleashed@0.11.2+118081"

if ! body="$(run_env "${BASE[@]}" "${PINNED[@]}" GITHUB_REF_TYPE=branch GITHUB_REF_NAME=main)"; then
  fail "a dev run exited non-zero"
fi
has "a dev build's release says dev" \
  "SENTRY_RELEASE=qunleashed@0.11.2-dev+118080"
# The asset name carries the same two facts and cannot carry a `+`, so the two
# spellings differ on purpose. Pinned together so nobody "fixes" one into the
# other.
has "and the asset name is the other spelling" \
  "QUNLEASHED_ASSET_VERSION=0.11.2-dev.118080"
has "and publishes it as an output" "asset_version=0.11.2-dev.118080"

# ADR 0014 §3: a build has to be able to name the commit it came from, and all
# three of them, because a fault can be in a submodule. Pinned rather than read
# from this checkout so the assertion does not move with HEAD.
if ! body="$(release QU_COMMIT_FLIPPERLIB=bbbbbbb2 QU_COMMIT_DARTUFBT=ccccccc3)"; then
  fail "a run with the three commits exited non-zero"
fi
has "carries all three commits" \
  '{"QU_CHANNEL":"release","QU_COMMIT":"aaaaaaa1","QU_COMMIT_FLIPPERLIB":"bbbbbbb2","QU_COMMIT_DARTUFBT":"ccccccc3"}'

# Only the commit ties a store build to a tree, so a release without one fails
# rather than warning. A dev build warns and goes on: it is disposable, and the
# channel and version still identify it well enough to throw away.
refutes "a release with no commit" release QU_COMMIT=
if ! body="$(run_env "${BASE[@]}" QU_COMMIT= GITHUB_REF_TYPE=branch GITHUB_REF_NAME=main)"; then
  fail "a dev build with no commit must still build"
else
  pass "a dev build with no commit still builds"
fi

# Unset means "work it out from the repository", which is the path every build
# job takes. It must produce a real SHA rather than nothing.
#
# Against the fixture, not this checkout: `ci.yml` clones shallow and with no
# tags, so an assertion that borrowed the ambient repository's history was red
# in CI and green locally - which is the worst way round.
if ! body="$(run_env "${BASE[@]}" QU_REPO_ROOT="$THREE_REPO" \
    GITHUB_REF_TYPE=tag GITHUB_REF_NAME=beta-0.11.2)"; then
  fail "a run resolving its own commit exited non-zero"
elif grep -qE '"QU_COMMIT":"[0-9a-f]{40}"' <<<"$body"; then
  pass "an unset commit is resolved from the repository"
else
  fail "an unset commit was not resolved from the repository"
fi

# The commits go through the same check as the secrets.
refutes "a commit with a newline" release QU_COMMIT=$'a\nb'

# The submodules' commits, in the shape a checkout has them: a repository whose
# .git is a file, and for one nobody asked for an empty folder. There git answers
# too, with the commit of the repository around it. #796.
MODULES_REPO="$(fixture_repo 1)"
MODULES_DIR="$MODULES_REPO/lib/modules"
MODULES=("${BASE[@]}" "${SECRETS[@]}" QU_REPO_ROOT="$MODULES_REPO"
  GITHUB_REF_TYPE=tag GITHUB_REF_NAME=beta-0.11.2)
check_out() {
  git init -q --separate-git-dir="$TMP/$1.git" "$MODULES_DIR/$1"
  git -C "$MODULES_DIR/$1" -c user.name=Test -c user.email=t@example.com \
    commit -q --allow-empty -m "in $1"
  [[ -f "$MODULES_DIR/$1/.git" ]] || fail "the fixture's .git of $1 is not a file"
}

# Asserts the commits a run compiles in.
commits_are() {
  local label="$1" want="$2" got
  got="$(run_env "${MODULES[@]}" | grep -o '"QU_COMMIT".*' || true)"
  [[ "$got" == "$want}" ]] && pass "$label" || fail "$label -> '$got' (want '$want}')"
}
unreadable() { echo "::warning::lib/modules/$1 is checked out but its commit could not be read."; }

mkdir -p "$MODULES_DIR/flipperlib" "$MODULES_DIR/dartufbt"
app="\"QU_COMMIT\":\"$(git -C "$MODULES_REPO" rev-parse HEAD)\""
commits_are "a submodule that is not checked out has no commit" "$app"
said "and that is not worth a warning" ""

check_out flipperlib
check_out dartufbt
flipperlib="\"QU_COMMIT_FLIPPERLIB\":\"$(git -C "$MODULES_DIR/flipperlib" rev-parse HEAD)\""
dartufbt="\"QU_COMMIT_DARTUFBT\":\"$(git -C "$MODULES_DIR/dartufbt" rev-parse HEAD)\""
commits_are "each submodule has its own commit" "$app,$flipperlib,$dartufbt"
said "and a build with those and every secret warns about nothing" ""

mv "$MODULES_DIR/dartufbt/.git" "$TMP/kept"
printf 'gitdir: %s\n' "$TMP/nowhere" > "$MODULES_DIR/dartufbt/.git"
commits_are "a submodule whose .git leads nowhere has no commit" "$app,$flipperlib"
said "and that is said" "$(unreadable dartufbt)"
mv "$TMP/kept" "$MODULES_DIR/dartufbt/.git"

# A folder that is no repository is one git walks past.
rm "$MODULES_DIR/flipperlib/.git"; mkdir "$MODULES_DIR/flipperlib/.git"
commits_are "one with a broken .git folder does not get the app's commit" "$app,$dartufbt"
said "and that is said" "$(unreadable flipperlib)"
# And in a repository with no commit it can answer with the word HEAD.
rm -r "$MODULES_DIR/flipperlib/.git"; git init -q "$MODULES_DIR/flipperlib"
commits_are "one with no commit does not get a made-up one" "$app,$dartufbt"
said "and that is said" "$(unreadable flipperlib)"

# --- the channel ------------------------------------------------------------
#
# ADR 0014 §1. This is the field three readers used to derive for themselves,
# and the one a push to `main` cannot derive at all, because there is no tag.

echo "derive_version.sh --print-channel"

# The channel depends on the trigger and on nothing else, so none of these need
# a pubspec, a guard waiver or a repository. That is the point: the publish job
# asks for exactly this much.
channel() {
  local label="$1" want="$2" got
  shift 2
  if ! got="$(run "$@" bash "$DERIVE" --print-channel)"; then got="<rejected>"; fi
  [[ "$got" == "$want" ]] && pass "$label -> $got" || fail "$label -> $got (want $want)"
}

channel "a bare tag"   release GITHUB_REF_TYPE=tag GITHUB_REF_NAME=0.15.0
# beta- and alpha- were cut by hand, so they are releases however they sorted
# on the releases page at the time.
channel "a beta tag"   release GITHUB_REF_TYPE=tag GITHUB_REF_NAME=beta-0.11.2
channel "an alpha tag" release GITHUB_REF_TYPE=tag GITHUB_REF_NAME=alpha-0.8.4

# A branch is a dev build with no tag at all, which is the case the prefix rule
# cannot reach and the reason the channel has to come from the trigger.
channel "a branch"     dev     GITHUB_REF_TYPE=branch GITHUB_REF_NAME=main

# And the variable wins over the prefix either way, which is what lets the
# workflow say what a build is rather than have it inferred.
channel "an explicit dev wins" dev \
  GITHUB_REF_TYPE=tag GITHUB_REF_NAME=0.15.0 QU_CHANNEL=dev
channel "an explicit release"  release \
  GITHUB_REF_TYPE=branch GITHUB_REF_NAME=main QU_CHANNEL=release

# And the override does not reopen the dev- hole: a tag whose prefix collides
# with the rolling prerelease's name is refused before the channel is read at
# all, because the publish job would still be handed that tag.
refutes "a dev- tag even with an override" \
  run GITHUB_REF_TYPE=tag GITHUB_REF_NAME=dev-0.15.0 QU_CHANNEL=release \
  bash "$DERIVE" --print-channel

# A typo must not ship a build labelled with it, and `local` is the app's own
# default for a build nothing told - never something CI produces.
refutes "an unknown channel" run GITHUB_REF_TYPE=branch GITHUB_REF_NAME=main QU_CHANNEL=nightly bash "$DERIVE" --print-channel
refutes "local from CI"      run GITHUB_REF_TYPE=branch GITHUB_REF_NAME=main QU_CHANNEL=local bash "$DERIVE" --print-channel

# The channel reaches the build the same way the version does, and the publish
# job reads it from the step output rather than testing the prefix again.
if ! body="$(run_env "$NOTAGS" "$COUNT" QU_PUBSPEC="$(pubspec_with 0.14.1)" \
    "${PINNED[@]}" GITHUB_REF_TYPE=branch GITHUB_REF_NAME=main)"; then
  fail "a dev run exited non-zero"
fi
has "writes the channel"          "QUNLEASHED_CHANNEL=dev"
has "publishes it as an output"   "channel=dev"
has "compiles it into the build" \
  '{"QU_CHANNEL":"dev","QU_COMMIT":"aaaaaaa1"}'
has "and builds under the numeric name" \
  "QUNLEASHED_FLUTTER_BUILD_ARGS=--build-name=0.14.1 --build-number=118080 --dart-define-from-file=$DEFINES"
# The asset name carries the suffix and the number, so a sideloaded dev APK is
# not byte-identical to the release of the same cycle - the one place §2's
# suffix was missing. Its own variable, so the numeric name every other
# consumer reads is unchanged and --build-name stays store-valid.
has "names the assets apart from a release" \
  "QUNLEASHED_ASSET_VERSION=0.14.1-dev.118080"
has "and leaves the numeric name numeric" "QUNLEASHED_VERSION_NAME=0.14.1"

# A URL without a key authenticates nothing, so it is not passed.
if ! body="$(release QU_BUILD_SERVER_URL=https://b)"; then
  fail "a URL without a key must still produce a build"
elif grep -q "QU_BUILD_SERVER_URL" <<<"$body"; then
  fail "a URL without a key must not be passed"
else
  pass "a URL without a key is dropped"
fi

# A key without a URL works, with the address the app has. #795.
if ! body="$(release "${SECRETS[@]}" QU_BUILD_SERVER_URL=)"; then
  fail "a key without a URL exited non-zero"
fi
has "a key without a URL is passed" \
  '{"QU_CHANNEL":"release","QU_BUILD_SERVER_KEY":"k","QU_CARTO_KEY":"c","QU_SENTRY_DSN":"d","QU_COMMIT":"aaaaaaa1"}'
said "and that is only noted" \
  "::notice::No build server address, so this release build uses the app's default one. If that is not meant, check the QU_BUILD_SERVER_URL secret."

# A secret that was renamed or deleted arrives as an empty string. One is missing
# at a time, so a warning that looks at the wrong secret is seen.
warns "no build server key is said" \
  "::warning::No build server key, so this release build cannot build apps on the server. Check the QU_BUILD_SERVER_KEY secret." \
  "${RELEASE[@]}" "${SECRETS[@]}" QU_BUILD_SERVER_KEY=
warns "no map key is said" \
  "::warning::No map key, so this release build asks for its CARTO tiles without one. Check the QU_CARTO_KEY secret." \
  "${RELEASE[@]}" "${SECRETS[@]}" QU_CARTO_KEY=
warns "no DSN is said" \
  "::warning::No DSN, so this release build will report nothing. Check the SENTRY_DSN secret." \
  "${RELEASE[@]}" "${SECRETS[@]}" QU_SENTRY_DSN=
# A dev build is the one that was green without its DSN. With none of the secrets,
# which is what a fork has.
warns "a dev build says all of them" \
  "::warning::No build server key, so this dev build cannot build apps on the server. Check the QU_BUILD_SERVER_KEY secret.
::warning::No map key, so this dev build asks for its CARTO tiles without one. Check the QU_CARTO_KEY secret.
::warning::No DSN, so this dev build will report nothing. Check the SENTRY_DSN secret." \
  "${BASE[@]}" "${PINNED[@]}" GITHUB_REF_TYPE=branch GITHUB_REF_NAME=main

# --- what a value may hold ---------------------------------------------------
#
# Everything a key can hold has to arrive as it is. The argument string could not
# carry a space on any platform, nor `^`, `&`, `"` or a `%NAME%` on Windows. #37.
#
# In a UTF-8 locale, which a runner has and `env -i` takes away: bash 3.2 can
# sort letters differently in one, and then refuse a plain key.
if ! body="$(release LC_ALL=en_US.UTF-8 QU_CARTO_KEY='a b%c%^&|<>$d"e\f')"; then
  fail "a secret with special characters exited non-zero"
fi
has "a secret arrives as it is, escaped for JSON" \
  '{"QU_CHANNEL":"release","QU_CARTO_KEY":"a b%c%^&|<>$d\"e\\f","QU_COMMIT":"aaaaaaa1"}'

# A fork has none of the secrets, and Actions passes those as empty and not as
# unset.
if ! body="$(release QU_BUILD_SERVER_URL= QU_BUILD_SERVER_KEY= QU_CARTO_KEY= QU_SENTRY_DSN=)"; then
  fail "a run with empty secrets exited non-zero"
fi
has "an empty secret is left out" '{"QU_CHANNEL":"release","QU_COMMIT":"aaaaaaa1"}'

# One of each that must stop the build, and each is the only thing wrong with
# its run: `release` without it passes just above.
refutes "a secret with a newline"         release QU_CARTO_KEY=$'a\nb'
refutes "a secret with a last newline"    release QU_CARTO_KEY=$'a\n'
refutes "a secret with a tab"             release QU_CARTO_KEY=$'a\tb'
refutes "a secret with a leading space"   release QU_CARTO_KEY=" a"
refutes "a secret with a trailing space"  release QU_CARTO_KEY="a "
refutes "a secret with a byte order mark" release QU_CARTO_KEY=$'\xef\xbb\xbfa'
refutes "a secret with a no-break space"  release QU_CARTO_KEY=$'a\xc2\xa0'
refutes "a DSN with a newline"            release QU_SENTRY_DSN=$'a\nb'
refutes "a build server key with a newline" \
  release QU_BUILD_SERVER_URL=https://b QU_BUILD_SERVER_KEY=$'a\nb'

# The two places it cannot do without. The message is asserted and not only the
# exit code: without its check, a missing variable still fails, on `set -u`.
refutes_saying() {
  local label="$1" want="$2" err
  shift 2
  if err="$(env -i PATH="$PATH" "${RELEASE[@]}" "$@" bash "$DERIVE" 2>&1 >/dev/null)"; then
    fail "$label was accepted"
  elif grep -qF -- "$want" <<<"$err"; then
    pass "$label rejected"
  else
    fail "$label failed for another reason: $err"
  fi
}
refutes_saying "a missing GITHUB_ENV" "GITHUB_ENV is unset" RUNNER_TEMP="$TMP"
refutes_saying "a missing RUNNER_TEMP" "RUNNER_TEMP is unset" GITHUB_ENV="$TMP/env"
refutes_saying "a RUNNER_TEMP with a space" "RUNNER_TEMP contains whitespace" \
  GITHUB_ENV="$TMP/env" RUNNER_TEMP="$TMP/with space"

# Without the first, a build would take its version from pubspec and drop every
# define; without the second, `publish` would get no version. bash 3.2 did go
# on, so the macOS run of this suite is the one that can see it.
for unwritable in GITHUB_ENV GITHUB_OUTPUT; do
  refutes "a $unwritable that cannot be written" release "$unwritable=$TMP/nowhere/file"
done
refutes "a defines file that cannot be written" release RUNNER_TEMP="$TMP/nowhere"

# A dispatch passes an explicit tag while GITHUB_REF_NAME is a branch that the
# version regex would reject. The argument has to win, and it has to reach
# $GITHUB_ENV - the push path only ever exercises the fallback.
out="$TMP/env"; step="$TMP/out"; : > "$out"; : > "$step"
if run "$NOTAGS" "$COUNT" QU_PUBSPEC="$(pubspec_with 0.13.0)" \
     GITHUB_ENV="$out" GITHUB_OUTPUT="$step" RUNNER_TEMP="$TMP" \
     GITHUB_REF_NAME=main bash "$DERIVE" -- beta-0.13.0 >/dev/null; then
  body="$(cat "$out" "$step")"
  has "an explicit tag beats the branch ref" "QUNLEASHED_VERSION_NAME=0.13.0"
  has "and reaches the step output"          "version_code=118081"
else
  fail "an explicit tag in workflow mode exited non-zero"
fi

# The tag is passed after `--` so operator text cannot land in the option slot.
refutes "a tag of --print is not read as a flag" \
        run "${BASE[@]}" GITHUB_ENV="$TMP/env2" RUNNER_TEMP="$TMP" GITHUB_REF_NAME=beta-0.13.0 \
        bash "$DERIVE" -- --print

if (( failures )); then
  echo "$failures failure(s)" >&2
  exit 1
fi
echo "all passed"
