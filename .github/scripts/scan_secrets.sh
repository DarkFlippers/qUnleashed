#!/usr/bin/env bash
# Looks for keys, tokens and passwords in every commit of the checked-out branch.
#
#   scan_secrets.sh [repository]      # this one if none is given
#
# Needs gitleaks on PATH. CI installs the version ci.yml pins.
#
# Every commit and not only the files as they are now: what one commit adds and
# the next removes is still in a pushed branch for anyone to read. It takes
# about ten seconds, so there is no list of new commits to get wrong.
#
# What it cannot see:
#  * a file git holds as binary, which a keystore is, and a password that looks
#    like a word. test/local_config_test.dart refuses such files by name.
#  * a file gitleaks skips by its name: an image, a PDF, a package-lock.json.
#  * the submodules, which are repositories of their own.
set -Eeuo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONFIG="$HERE/../../.gitleaks.toml"
repository="${1:-$HERE/../..}"

die() {
  echo "::error::$1" >&2
  exit 1
}

command -v gitleaks >/dev/null ||
  die "gitleaks is not installed: https://github.com/gitleaks/gitleaks#installing"

# A shallow clone has the files and not the commits.
[[ "$(git -C "$repository" rev-parse --is-shallow-repository)" == false ]] ||
  die "This needs the whole history: check out with fetch-depth: 0."

# The log of a public repository is public, so the report has the place and not
# the text. gitleaks' own prints the lines around a secret, and its --redact
# hides that one secret and not another beside it.
template="$(mktemp)"
trap 'rm -f "$template"' EXIT
cat >"$template" <<'TEMPLATE'
{{range .}}::error file={{.File}},line={{.StartLine}}::This may be a secret ({{.RuleID}}), from commit {{.Commit}}.
{{end}}
TEMPLATE

# HEAD, because gitleaks otherwise reads every branch the clone has, and one
# branch's mistake would fail all the others. --diff-merges, because `git log`
# shows nothing for a merge, and resolving a conflict can add a line.
#
# --exit-code sets a finding apart from gitleaks' own failures, 1 or 126.
# --ignore-gitleaks-allow, so that a comment beside a secret does not excuse it:
# exceptions are in .gitleaks.toml., because gitleaks otherwise
# reads the remote's address for a link nobody prints, and reports an error if it
# cannot.
status=0
report="$(gitleaks git "$repository" --config "$CONFIG" \
  --report-format template --report-template "$template" --report-path - \
  --no-banner --no-color --exit-code 3 --ignore-gitleaks-allow --platform none \
  --log-opts="--diff-merges=first-parent HEAD" 2>&1)" || status=$?
printf '%s\n' "$report"

case "$status" in
  0) ;;
  3) die "A secret may be in the history. \"When the scan finds something\" in docs/local-config.md says what to do." ;;
  *) die "gitleaks failed with $status, so nothing was checked." ;;
esac

# When git fails, before the first commit or halfway, gitleaks says so, stops
# reading and passes.
[[ "$report" =~ [1-9][0-9]*\ commits\ scanned && "$report" != *" ERR "* ]] ||
  die "git did not give gitleaks every commit, so not all of it was checked."

echo "No secrets in the history."
