#!/usr/bin/env bash
# Keeps the cycle's milestone: one open milestone per cycle, named after its
# version. docs/releasing.md#milestones is the convention and what each outcome
# asks of a person.
#
#   cycle_milestone.sh close <version>    a release was published
#   cycle_milestone.sh ensure <version>   a dev build was published
#
# Reads GITHUB_REPOSITORY, and `gh` reads GH_TOKEN, which needs `issues: write`.
#
# Called correctly, it fails only when GitHub refuses the lookup, the creation
# or the closing. Anything else is an annotation on a green run: the build is out
# by now, and this is bookkeeping.
set -Eeuo pipefail

mode="${1:-}"
version="${2:-}"

if [[ "$mode" != close && "$mode" != ensure ]]; then
  echo "::error::Usage: cycle_milestone.sh close|ensure <version>" >&2
  exit 2
fi
semver='^([0-9]+)\.([0-9]+)\.([0-9]+)$'
if [[ ! "$version" =~ $semver ]]; then
  echo "::error::'$version' is not a major.minor.patch version; refusing to guess the milestone." >&2
  exit 1
fi
# Base 10 explicitly, here and below: a zero-padded component is otherwise read
# as octal.
major="$((10#${BASH_REMATCH[1]}))"
minor="$((10#${BASH_REMATCH[2]}))"
patch="$((10#${BASH_REMATCH[3]}))"

older_than_ours() { # older_than_ours <title>
  [[ "$1" =~ $semver ]] || return 1
  local a="$((10#${BASH_REMATCH[1]}))"
  local b="$((10#${BASH_REMATCH[2]}))"
  local c="$((10#${BASH_REMATCH[3]}))"
  ((a < major || (a == major && (b < minor || (b == minor && c < patch)))))
}

milestones="repos/$GITHUB_REPOSITORY/milestones"

# All states, because a closed milestone of this version is an answer and not an
# absence. The title goes last: it is the only field that can hold a space.
if ! list="$(gh api "$milestones?state=all&per_page=100" --paginate \
  --jq '.[] | [.number, .state, .open_issues, .closed_issues, .title] | @tsv')"; then
  echo "::error::Could not list the milestones, so whether $version has one is unknown." >&2
  exit 1
fi

number="" state="" open="" closed="" others="" left_behind=""
while IFS=$'\t' read -r n s o c title; do
  if [[ "$title" == "$version" ]]; then
    number="$n" state="$s" open="$o" closed="$c"
  elif [[ "$s" == open ]]; then
    others+="${others:+, }$title (#$n)"
    if older_than_ours "$title"; then
      left_behind+="${left_behind:+, }$title (#$n, $o open and $c closed)"
    fi
  fi
done <<<"$list"

# A cycle that changed its version, 0.19.1 released as 0.20.0, leaves its work
# in the milestone of the old name. Not renamed here: the two causes look the
# same from here, and renaming a released version's would move shipped work.
if [[ -n "$left_behind" ]]; then
  echo "::warning::Still open, and older than $version: $left_behind. Either the cycle changed its version and its work is filed there, or that version was released and its milestone never closed. docs/releasing.md, \"Milestones\", says what to do."
fi

if [[ "$mode" == ensure ]]; then
  if [[ -z "$number" ]]; then
    if ! number="$(gh api -X POST "$milestones" -f title="$version" --jq .number)"; then
      echo "::error::Could not create milestone $version." >&2
      exit 1
    fi
    echo "::notice::Created milestone $version (#$number)."
  elif [[ "$state" == closed ]]; then
    # Not reopened: a dev build of a released version is refused before it gets
    # here, so somebody closed this one by hand, or the release was published
    # while this build ran.
    echo "::warning::Milestone $version (#$number) exists but is closed, with $closed item(s) in it, while this cycle builds toward $version - nothing can be filed in it. Reopen it, or move the cycle on."
  else
    echo "Milestone $version already exists (#$number), with $open open and $closed closed."
  fi
  exit 0
fi

if [[ -z "$number" ]]; then
  # A warning and not a notice: the first dev build of the cycle creates it, so
  # that never happened, or somebody renamed or deleted it.
  echo "::warning::No milestone named $version. The cycle had none, or it was renamed or deleted - $version is published either way, only the bookkeeping is missing."
  exit 0
fi

if [[ "$state" == closed ]]; then
  echo "::notice::Milestone $version (#$number) was already closed."
  exit 0
fi

if ! gh api -X PATCH "$milestones/$number" -f state=closed --silent; then
  echo "::error::Could not close milestone $version (#$number)." >&2
  exit 1
fi
echo "Closed milestone $version (#$number)."

if [[ "$open" != 0 ]]; then
  # Named, not counted: a closed milestone is in no list of open ones, so a
  # bare count asks for a move whose subjects have to be looked up first.
  items="$(gh api "repos/$GITHUB_REPOSITORY/issues?milestone=$number&state=open&per_page=100" \
    --paginate --jq '.[] | "#\(.number) \(.title)"')" ||
    items="https://github.com/$GITHUB_REPOSITORY/milestone/$number (their names could not be read)"
  left="Milestone $version was closed with $open open item(s) still in it - move them to Backlog: ${items//$'\n'/; }"
  echo "::warning::$left"
  # An annotation on a green run is out of sight once the next release exists;
  # the summary stays with this one.
  echo "$left" >>"${GITHUB_STEP_SUMMARY:-/dev/null}"
elif [[ "$closed" == 0 && -z "$left_behind" ]]; then
  # The same change of version, when the old name is not a lower one.
  echo "::warning::Milestone $version held nothing, so the work released as $version is filed somewhere else. Still open: ${others:-nothing}."
fi
