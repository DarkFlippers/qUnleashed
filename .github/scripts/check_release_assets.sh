#!/usr/bin/env bash
# Checks that a directory holds the files a release publishes, all but
# SHA256SUMS, and nothing else. Says which are missing and which do not belong,
# and fails on either.
#
#   check_release_assets.sh <asset version> [directory]   # default: dist
#
# The publish job runs it before it writes SHA256SUMS or touches a release.
# Nothing before it looks at the whole set: a build job uploads what its
# patterns match, and several patterns - or one that matches several files -
# are satisfied by a single file. #45
#
# The scripts in build/ name the downloads, and the publish job writes
# RELEASE_NOTES.md. This is the list to change when one is added, renamed or
# dropped: that job publishes whatever is in the directory once this has passed.
set -Eeuo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source-path=SCRIPTDIR
# shellcheck source=android_abis.sh
. "$HERE/android_abis.sh"

if (( $# < 1 || $# > 2 )); then
  echo "Usage: $0 <asset version> [directory]" >&2
  exit 2
fi
version="$1"
dir="${2:-dist}"

# An output that got lost between two jobs arrives as an empty string, and
# would read as every download missing.
if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-dev\.[0-9]+)?$ ]]; then
  echo "::error::'$version' is not the version of a release's files (want 0.19.0 or 0.19.0-dev.110330). In CI it is an output of the Android build job." >&2
  exit 2
fi
if [[ ! -d "$dir" ]]; then
  echo "::error::$dir is not a directory." >&2
  exit 1
fi

expected=(
  "RELEASE_NOTES.md"
  "qunleashed_${version}_ios_arm64.ipa"
  "qunleashed_${version}_macos_universal.dmg"
  "qunleashed_${version}_windows_x64.exe"
)
for abi in "${ANDROID_ABIS[@]}" universal; do
  expected+=("qunleashed_${version}_android_${abi}.apk")
done
for arch in x64 arm64; do
  for kind in deb rpm pkg.tar.zst AppImage; do
    expected+=("qunleashed_${version}_linux_${arch}.${kind}")
  done
done

wrong=0
for name in "${expected[@]}"; do
  if [[ ! -f "$dir/$name" ]]; then
    echo "::error::The release has no $name." >&2
    wrong=1
  fi
done

# One name per line, so that a whole line is a whole name.
listed=$'\n'"$(printf '%s\n' "${expected[@]}")"$'\n'
# Hidden files too: the publish step's `dist/*` takes them.
shopt -s nullglob dotglob
for entry in "$dir"/*; do
  name="${entry##*/}"
  if [[ "$listed" != *$'\n'"$name"$'\n'* ]]; then
    echo "::error::$name is not a file a release publishes." >&2
    wrong=1
  fi
done

if (( wrong )); then
  echo "The list is in check_release_assets.sh. The scripts in build/ name the downloads, and each build job uploads what its patterns match." >&2
  exit 1
fi
echo "All ${#expected[@]} files of $version are in $dir."
