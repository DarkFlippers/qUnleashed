#!/usr/bin/env bash
# Writes the build's version and build number into a Linux bundle's
# version.json, which is where the app reads both from on Linux.
#
#   stamp_linux_version.sh BUNDLE_DIR VERSION_NAME VERSION_CODE
#
# `flutter build linux` accepts --build-name and --build-number and drops them.
# The desktop build reaches `flutter assemble` through CMake and
# `tool_backend.dart`, which forwards neither, so version.json is written from
# pubspec.yaml alone - and ours carries no `+number`. package_info_plus then
# reads an empty build number, the app named its Sentry release
# `qunleashed@0.18.2` while the symbols went up under `qunleashed@0.18.2+109801`,
# and every Linux dev build of a cycle shared one release. #539
#
# The version is written too, although CI already refuses a pubspec that
# disagrees with the tag: Flutter writes both when it honours the flags, and
# this should leave the file it would have written.
set -Eeuo pipefail

if (( $# != 3 )); then
  echo "Usage: $0 BUNDLE_DIR VERSION_NAME VERSION_CODE" >&2
  exit 2
fi
bundle="$1"
name="$2"
code="$3"

# The shapes derive_version.sh produces. A dev name is refused rather than
# passed through: the app adds the channel suffix itself, so `0.18.2-dev` here
# would read as `0.18.2-dev-dev`.
if [[ ! "$name" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "::error::Version name '$name' is not MAJOR.MINOR.PATCH." >&2
  exit 1
fi
if [[ ! "$code" =~ ^[1-9][0-9]*$ ]]; then
  echo "::error::Build number '$code' is not a positive integer." >&2
  exit 1
fi

file="$bundle/data/flutter_assets/version.json"
if [[ ! -f "$file" ]]; then
  echo "::error::$file does not exist. Without it the app reports no version" >&2
  echo "::error::and no build number at all, so the bundle is refused." >&2
  exit 1
fi

# The build number is written as a JSON string. package_info_plus assigns the
# value to a String field, so a number fails its read, and the app then
# reports neither the version nor the build number.
python3 - "$file" "$name" "$code" <<'PY'
import json
import sys

path, name, code = sys.argv[1:]
try:
    with open(path, encoding='utf-8') as f:
        info = json.load(f)
except ValueError as e:
    sys.exit(f'::error::{path} is not valid JSON: {e}')
if not isinstance(info, dict):
    sys.exit(f'::error::{path} is not a JSON object.')
info['version'] = name
info['build_number'] = code
with open(path, 'w', encoding='utf-8') as f:
    json.dump(info, f, ensure_ascii=False, separators=(',', ':'))
PY

echo "Stamped $file: version $name, build number $code."
