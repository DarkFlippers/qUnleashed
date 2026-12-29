#!/usr/bin/env bash
# Builds MIFARE nested key recovery and runs its known answers,
# lib/modules/cpp/mfkey32/test/nested_kat.c.
#
# The only thing that runs this code before a release: the Dart suite never
# links a native library. Nested recovery once answered with the first key that
# fitted two samples while the real one fitted them too, and from the app that
# looks like any other key that does not open the sector.
#
# -std=gnu11 and -O2, as check_ulcbrute_engine.sh says why. No -Werror: crapto1
# is a submodule and its warnings are not this repository's to fix.
set -Eeuo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
LIB_DIR="$ROOT_DIR/lib/modules/cpp/mfkey32"
CRAPTO1_DIR="$ROOT_DIR/lib/modules/cpp/nfc-tools/mfkey32v2/crapto1"
CC="${CC:-cc}"

if [[ ! -f "$CRAPTO1_DIR/crapto1.c" ]]; then
  echo "::error::$CRAPTO1_DIR is empty: the nfc-tools submodule is not checked out." >&2
  exit 1
fi

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT

echo "Building nested key recovery with $CC"
"$CC" -O2 -std=gnu11 -I"$CRAPTO1_DIR" \
  "$LIB_DIR/test/nested_kat.c" \
  "$LIB_DIR/nested_bridge.c" \
  "$CRAPTO1_DIR/crapto1.c" \
  "$CRAPTO1_DIR/crypto1.c" \
  "$CRAPTO1_DIR/bucketsort.c" \
  -o "$WORK_DIR/nested_kat"

"$WORK_DIR/nested_kat"
