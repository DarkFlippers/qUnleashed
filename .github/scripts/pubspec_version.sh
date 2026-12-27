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

# The name only. The build number is a counter now (ADR 0014 §6) and does not
# live in pubspec at all, so the `[^+]` is here to ignore a stale `+` left in
# the file rather than to skip a number worth reading.
# Quitting on the first match rather than `| head -n 1`: under `pipefail`, head
# closing the pipe early makes sed die of SIGPIPE and the whole script exit 141
# with nothing printed. Not reachable at pubspec's size, but it is a silent exit
# waiting for a longer file.
#
# Two things about the shape, and the second one cost a dev build. The quit
# has to hang off an address, because a block cannot attach to an `s`:
# `s/…/…/{p;q}` is not valid sed. And the closing `}` needs a newline before
# it, which POSIX states outright - "the <right-brace> shall be preceded by a
# <newline> or <semicolon>" - and which BSD sed, the sed on the macOS runners,
# enforces: `;q}` is `extra characters at the end of q command` there, because
# `q` ends at a `;` or a newline and `}` is neither. GNU sed accepts the bare
# `;q}`, so the non-conforming form passed every job that is not macOS.
version="$(
  sed -nE '/^version:/{
    s/^version:[[:space:]]*([^+[:space:]]+).*$/\1/p
    q
  }' "$pubspec"
)"
if [[ ! "$version" =~ ^([0-9]+)\.([0-9]+)\.([0-9]+)$ ]]; then
  echo "::error::pubspec.yaml version must be major.minor.patch, not '$version'." >&2
  exit 1
fi

# Normalized through base 10, so a zero-padded component cannot be read as
# octal (`0.010.0` is 10, not 8) and every caller gets the one spelling: the
# name used to drift from the code this way (`0.08.09` produced the name
# 0.08.09 against the code 8009).
printf '%d.%d.%d\n' \
  "$((10#${BASH_REMATCH[1]}))" \
  "$((10#${BASH_REMATCH[2]}))" \
  "$((10#${BASH_REMATCH[3]}))"
