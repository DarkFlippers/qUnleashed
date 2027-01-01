#!/usr/bin/env bash
# Prints the version a pubspec holds: major.minor.patch, and nothing else.
#
#   pubspec_version.sh <pubspec>
#
# The one place that reads that line, for every script and workflow that needs
# it (#39). `build/windows.ps1` cannot run this and states the same rule in
# PowerShell. A mode of `derive_version.sh` would not do: that one counts
# commits and reads tags, so it refuses a shallow checkout, and a pubspec can
# be read in any.
#
# A version of any other shape is refused rather than passed on, so no caller
# builds, names or compares something the release would not be called.
set -Eeuo pipefail

if (( $# != 1 )); then
  echo "Usage: $0 <pubspec>" >&2
  exit 2
fi
pubspec="$1"

if [[ ! -f "$pubspec" ]]; then
  echo "::error::No pubspec.yaml at $pubspec." >&2
  exit 1
fi

# The first `version:` at the start of a line; a dependency's is indented. The
# name only: the build number is a counter (ADR 0014 §6) and does not live in
# pubspec, so a stale `+` left in the file is ignored.
#
# In bash and not with sed, whose GNU and BSD versions disagree on how to stop
# at the first match. That cost the macOS and iOS dev builds once.
version=""
while IFS= read -r line || [[ -n "$line" ]]; do
  if [[ "$line" =~ ^version:[[:space:]]*([^+[:space:]]*) ]]; then
    version="${BASH_REMATCH[1]}"
    break
  fi
done <"$pubspec"
if [[ ! "$version" =~ ^([0-9]+)\.([0-9]+)\.([0-9]+)$ ]]; then
  echo "::error::pubspec.yaml version must be major.minor.patch, not '$version'." >&2
  exit 1
fi

# Normalized through base 10, so a zero-padded component cannot be read as
# octal (`0.010.0` is 10, not 8) and every caller gets the one spelling.
printf '%d.%d.%d\n' \
  "$((10#${BASH_REMATCH[1]}))" \
  "$((10#${BASH_REMATCH[2]}))" \
  "$((10#${BASH_REMATCH[3]}))"
