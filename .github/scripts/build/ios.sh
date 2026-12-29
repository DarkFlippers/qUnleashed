#!/usr/bin/env bash
set -Eeuo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
# shellcheck source-path=SCRIPTDIR
# shellcheck source=common.sh
. "$ROOT_DIR/.github/scripts/build/common.sh"
APP_NAME="Runner"
FILE_NAME="qunleashed"
DIST_DIR="$ROOT_DIR/dist"
BUILD_APP="$ROOT_DIR/build/ios/iphoneos/$APP_NAME.app"

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "The iOS IPA can only be built on macOS." >&2
  exit 1
fi

VERSION_NAME="$(asset_version)"
FLUTTER_BIN="$(flutter_bin)"

if ! command -v zip >/dev/null 2>&1; then
  echo "zip is required." >&2
  exit 1
fi

mkdir -p "$DIST_DIR"

echo "Using Flutter: $FLUTTER_BIN"
echo "Building iOS release (no codesign)..."
flutter_build ios --release --no-codesign

if [[ ! -d "$BUILD_APP" ]]; then
  echo "Expected app bundle not found: $BUILD_APP" >&2
  exit 1
fi

"$ROOT_DIR/.github/scripts/check_ffi_exports.sh" "$BUILD_APP/$APP_NAME" "$BUILD_APP"

# permission_handler_apple builds through Swift Package Manager since #283, so
# the PERMISSION_* defines the Podfile used to add no longer reach it. Its
# Package.swift turns a permission on when it finds the matching key in
# ios/Runner/Info.plist - location from
# NSLocationAlwaysAndWhenInUseUsageDescription - and notifications by default.
# It finds that file by walking up from the working directory, which
# `flutter_build` sets to the repository root. When it finds nothing, every
# permission is compiled out, the build stays green, and
# `Permission.locationAlways.request()` asks for nothing. This string is in
# the compiled-in branch of its LocationPermissionStrategy.m, and in nothing
# else the app links. A build started from Xcode.app has no such directory;
# the top of that Package.swift names the PERMISSION_HANDLER_INFO_PLIST it
# then needs.
if ! LC_ALL=C grep -q -a MISSING_WHENINUSE_PERMISSION "$BUILD_APP/$APP_NAME"; then
  echo "::error::$BUILD_APP/$APP_NAME has no location permission code: permission_handler_apple did not find ios/Runner/Info.plist. The comment above this check in ios.sh says how it looks." >&2
  exit 1
fi

OUT_FILE="$DIST_DIR/${FILE_NAME}_${VERSION_NAME}_ios_arm64.ipa"
TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/${FILE_NAME}-ipa.XXXXXX")"
trap 'rm -rf "$TMP_DIR"' EXIT

mkdir -p "$TMP_DIR/Payload"
cp -R "$BUILD_APP" "$TMP_DIR/Payload/$APP_NAME.app"
xattr -cr "$TMP_DIR/Payload"

rm -f "$OUT_FILE"
# `|| exit` for the reason `flutter_build` has: a failed zip was reported as a
# built IPA.
(cd "$TMP_DIR" && zip -qry "$OUT_FILE" Payload) || exit

echo "Built iOS IPA:"
echo "$OUT_FILE"
