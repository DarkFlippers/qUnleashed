#!/usr/bin/env bash
# Writes the build number into a Linux bundle's version.json, which is where
# the app reads it from on Linux.
#
#   stamp_linux_build_number.sh BUNDLE_DIR BUILD_NUMBER
#
# `flutter build linux` accepts --build-number, but the number never reaches
# version.json: the desktop build gets to `flutter assemble` through CMake and
# `tool_backend.dart`, which does not pass it on, so the file is written from
# pubspec.yaml alone - and ours carries no `+number`. package_info_plus then
# reads an empty build number, the app named its Sentry release
# `qunleashed@0.18.2` while the symbols went up under `qunleashed@0.18.2+109801`,
# and every Linux dev build of a cycle shared one release. #539
#
# Only the number. The version Flutter writes comes from pubspec, which is
# where derive_version.sh reads it too. Once Flutter's desktop build passes the
# number to `flutter assemble`, Flutter writes it itself and this can go.
set -Eeuo pipefail

if (( $# != 2 )); then
  echo "Usage: $0 BUNDLE_DIR BUILD_NUMBER" >&2
  exit 2
fi
file="$1/data/flutter_assets/version.json"
code="$2"

# The shape derive_version.sh produces.
if [[ ! "$code" =~ ^[1-9][0-9]*$ ]]; then
  echo "::error::Build number '$code' is not a positive integer. In CI it is" >&2
  echo "::error::QUNLEASHED_VERSION_CODE, which derive_version.sh writes." >&2
  exit 1
fi

# Written as a JSON string. package_info_plus 10.2.2 passes
# `versionJson['build_number'] ?? ''` to a String parameter, outside its own
# try, so a number throws out of its read and the app then reports neither the
# version nor the build number.
python3 - "$file" "$code" <<'PY'
import json
import sys

path, code = sys.argv[1:]
try:
    with open(path, encoding='utf-8') as f:
        info = json.load(f)
except OSError as e:
    sys.exit(f'::error::{path} cannot be read: {e}')
except ValueError as e:
    sys.exit(f'::error::{path} is not valid JSON: {e}')
if not isinstance(info, dict):
    sys.exit(f'::error::{path} is not a JSON object.')
info['build_number'] = code
try:
    with open(path, 'w', encoding='utf-8') as f:
        json.dump(info, f, separators=(',', ':'))
except OSError as e:
    sys.exit(f'::error::{path} cannot be written: {e}')
PY

echo "Stamped $file: build number $code."
