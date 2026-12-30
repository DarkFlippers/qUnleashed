#!/usr/bin/env bash
# Covers scan_secrets.sh and .gitleaks.toml. A scan that looks at nothing passes
# like one that found nothing, so most cases expect a refusal.
#
# The values are put together here. Written out, they would be findings in this
# repository's own history.
set -Eeuo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$HERE/scan_secrets.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
failures=0

pass() { printf '  ok    %s\n' "$1"; }
fail() {
  printf '  FAIL  %s\n' "$1"
  [[ -n "${2:-}" ]] && printf '%s\n' "$2" | sed 's/^/          /'
  failures=$((failures + 1))
}

echo "scan_secrets.sh"

# The developer's own git settings, a signing key for one, must not matter. Nor
# must GIT_DIR, which git sets for a hook: with it, the commits below would land
# in the real repository.
# shellcheck disable=SC2046
unset $(git rev-parse --local-env-vars)
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.invalid
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.invalid

# A repository of one harmless commit, to $repo.
new_repo() {
  repo="$TMP/$1"
  git init --quiet --initial-branch=main "$repo"
  put README.md "Nothing to see."
}

# Commits a file $1 that holds $2.
put() {
  mkdir -p "$(dirname "$repo/$1")"
  printf '%s\n' "$2" >"$repo/$1"
  git -C "$repo" add --force -- "$1"
  git -C "$repo" commit --quiet --message "$1"
}

# Runs the scan over $repo and expects exit code $2 and $3 in what it says.
scan() {
  local label="$1" want="$2" says="$3" got=0
  out="$(bash "$SCRIPT" "$repo" 2>&1)" || got=$?
  if [[ "$got" == "$want" && "$out" == *"$says"* ]]; then
    pass "$label"
  else
    fail "$label (exit $got, not $want with \"$says\")" "$out"
  fi
}

GOOGLE_KEY="AIza""SyD3kQ9vXw7LrT2mNb8HcJ5pZf1GsY4uEoA"
PASSWORD="dWKnHfDNxS""IvPZZ63fFKcZjR"
SENTRY_TOKEN="sntryu_""3f9a1c7be2d84056af19c3d7e5b2084f6a1d9c3e7b5f20486ad1e9c3b7f50284"

new_repo clean
# An address that gitleaks cannot parse is not a scan that failed.
git -C "$repo" remote add origin me@nas:git/x.git
scan "a clean history passes" 0 "No secrets in the history."

new_repo json
put android/app/google-services.json "{\"current_key\": \"$GOOGLE_KEY\"}"
scan "the key in google-services.json is found" 1 \
  "file=android/app/google-services.json,line=1::This may be a secret (gcp-api-key)"

new_repo plist
put ios/Runner/GoogleService-Info.plist "<key>API_KEY</key><string>$GOOGLE_KEY</string>"
scan "the key in GoogleService-Info.plist is found" 1 "gcp-api-key-in-xml"

new_repo own-key
put notes.md "flutter run --dart-define=QU_BUILD_SERVER_KEY=${SENTRY_TOKEN#*_}"
scan "a key of our own server is found" 1 "generic-api-key"

# gitleaks takes these two lines for one finding, and hides only the token.
new_repo beside
put upload.sh "curl -u \"deploy:$PASSWORD\" https://example.invalid/a
curl -H \"Authorization: Bearer $SENTRY_TOKEN\" https://example.invalid/b"
scan "secrets side by side are found" 1 "upload.sh"
[[ "$out" != *"$PASSWORD"* && "$out" != *"$SENTRY_TOKEN"* ]] &&
  pass "and the log repeats neither" ||
  fail "the log repeats a secret" "$out"

new_repo comment
put config.txt "key = '$GOOGLE_KEY' # gitleaks:allow"
scan "a comment does not excuse a secret" 1 "gcp-api-key"

new_repo removed
put .sentryclirc "token=$SENTRY_TOKEN"
git -C "$repo" rm --quiet .sentryclirc
git -C "$repo" commit --quiet --message "Remove it again"
scan "a secret that a later commit removed is found" 1 "A secret may be in the history."

new_repo merge
git -C "$repo" switch --quiet --create side
put side.txt "side"
git -C "$repo" switch --quiet main
git -C "$repo" merge --quiet --no-ff --no-edit side
printf 'token=%s\n' "$SENTRY_TOKEN" >"$repo/merged.txt"
git -C "$repo" add merged.txt
git -C "$repo" commit --quiet --amend --no-edit
scan "a secret that only a merge commit adds is found" 1 "sentry-user-token"

new_repo other-branch
git -C "$repo" switch --quiet --create side
put .sentryclirc "token=$SENTRY_TOKEN"
git -C "$repo" switch --quiet main
scan "another branch's secret does not fail this one" 0 "No secrets in the history."

new_repo deep
put second.txt "second"
git clone --quiet --depth 1 "file://$repo" "$TMP/shallow"
repo="$TMP/shallow"
scan "a shallow clone is refused" 1 "fetch-depth: 0"

# In colour, gitleaks takes no line of git's answer for a commit.
new_repo colour
put .sentryclirc "token=$SENTRY_TOKEN"
git -C "$repo" config color.ui always
scan "a scan that understood no commit is refused" 1 "not all of it was checked"

# Git answers these two with an error, and gitleaks with "no leaks found".
repo="$TMP/no-commits"
git init --quiet --initial-branch=main "$repo"
scan "a scan that read no commits is refused" 1 "not all of it was checked"

new_repo damaged
put .sentryclirc "token=$SENTRY_TOKEN"
put lost.txt "lost"
lost="$(git -C "$repo" rev-parse HEAD:lost.txt)"
# So many that gitleaks has read some by the time git gives up.
for n in {1..40}; do put "after$n.txt" "$n"; done
rm -f "$repo/.git/objects/${lost:0:2}/${lost:2}"
scan "a scan that git broke off is refused" 1 "not all of it was checked"

echo
if ((failures)); then
  echo "$failures case(s) failed."
  exit 1
fi
echo "All cases passed."
