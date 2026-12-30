#!/usr/bin/env bash
set -Eeuo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
# shellcheck source-path=SCRIPTDIR
# shellcheck source=common.sh
. "$ROOT_DIR/.github/scripts/build/common.sh"
APP_NAME="qunleashed"
VERSION_NAME="$(asset_version)"
DIST_DIR="$ROOT_DIR/dist"

case "$(uname -m)" in
  x86_64 | amd64) TARGET_ARCH="x64" ;;
  aarch64 | arm64) TARGET_ARCH="arm64" ;;
  # Refused before the build rather than by the packaging after it.
  *)
    echo "No Linux release for $(uname -m): it is built for x64 and arm64." >&2
    exit 1
    ;;
esac

BUILD_DIR="$ROOT_DIR/build/linux/$TARGET_ARCH/release/bundle"

FLUTTER_BIN="$(flutter_bin)"

# The checks on the ELF images are check_linux_abi.sh's, where its suite
# drives each one. This script gets past its Flutter build only at a release -
# build_common_test.sh starts it on every pull request and stops it there - so
# a guard written after the build would first run on the build that publishes
# (#340). That script needs objdump and this one strip, both checked before a
# half-hour build.
ABI_CHECK="$ROOT_DIR/.github/scripts/check_linux_abi.sh"
for tool in strip "${OBJDUMP:-objdump}"; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "$tool is required (binutils)." >&2
    exit 1
  fi
done

if ! command -v python3 >/dev/null 2>&1; then
  echo "python3 is required, to write the build number into version.json." >&2
  exit 1
fi

echo "Using Flutter: $FLUTTER_BIN"
echo "Building Linux release..."
flutter_build linux --release

if [[ ! -x "$BUILD_DIR/$APP_NAME" ]]; then
  echo "Expected app binary not found: $BUILD_DIR/$APP_NAME" >&2
  exit 1
fi

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

# === What ships, and what Sentry gets ===
#
# Release compiles with `-g` now (linux/CMakeLists.txt), so the bundle Flutter
# just wrote carries DWARF. The Sentry upload step needs that and reads
# `$BUILD_DIR` itself, after this script has finished - so the bundle is left
# exactly as the build left it, and the packages are built from a stripped copy.
#
# The positive check comes first and is the important one. #310 was not a
# bundle that shipped too much; it was a toolchain that produced nothing and a
# pipeline that reported success anyway. The strip below, and the leak check
# after it, are both no-ops in that state - `strip` removes nothing, the leak
# scan finds nothing, and a green build means only that nothing was there.
"$ABI_CHECK" --check-debug-info "$BUILD_DIR"

STAGE_DIR="$TMP_DIR/bundle"
cp -a "$BUILD_DIR" "$STAGE_DIR"

# `--strip-debug`, not the default `strip`: the symbol tables have to survive
# or nothing resolves at load. `libapp.so` is the Dart AOT snapshot, not built
# by this tree, so the strip is expected to be a no-op on it - but it is not
# skipped, and the check after the strip covers it like anything else.
listed="$("$ABI_CHECK" --list-elf "$STAGE_DIR")"
mapfile -t elf_images <<<"$listed"
for f in "${elf_images[@]}"; do
  strip --strip-debug "$f" \
    || { echo "::error::strip failed on $f; refusing to package it." >&2; exit 1; }
done
"$ABI_CHECK" --check-stripped "$STAGE_DIR"

# Again, because the strip above works on a copy, and a refactor that
# stripped in place would pass the check above while silently restoring #310.
"$ABI_CHECK" --check-debug-info "$BUILD_DIR"

# Flutter's Linux build leaves the build number out of version.json, which is
# where the app reads it from - the stamp script says why. Into the staged copy,
# right before it is packaged, so the bundle the Sentry step reads stays as the
# build left it. Always in CI, where a missing number is refused rather than
# shipped again (#539); a local build has none unless it was given one.
if [[ -n "${QUNLEASHED_VERSION_CODE:-}" || "${GITHUB_ACTIONS:-}" == true ]]; then
  "$ROOT_DIR/.github/scripts/stamp_linux_build_number.sh" \
    "$STAGE_DIR" "${QUNLEASHED_VERSION_CODE:-}"
else
  echo "No QUNLEASHED_VERSION_CODE: a local build, which reports no build number."
fi

# The .deb, the .rpm, the Arch package and the AppImage, from the stripped,
# stamped copy.
"$ROOT_DIR/.github/scripts/build/linux_package.sh" \
  "$STAGE_DIR" "$VERSION_NAME" "$TARGET_ARCH" "$DIST_DIR"
