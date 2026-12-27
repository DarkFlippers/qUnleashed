# What the bash build scripts share.
#
# Sourced, not run, once the script has set ROOT_DIR. Each function prints its
# answer or says why there is none and fails, and `NAME="$(function)"` under
# `set -e` then stops the build.

# What the downloads are named after. The asset version carries the channel
# suffix and build number on a dev build, so its filenames differ from the
# release of the same cycle. `derive_version.sh` sets it for every CI build; a
# local one sets neither variable and takes pubspec's.
asset_version() {
  local version="${QUNLEASHED_ASSET_VERSION:-${QUNLEASHED_VERSION_NAME:-}}"
  if [[ -n "$version" ]]; then
    printf '%s\n' "$version"
  else
    "$ROOT_DIR/.github/scripts/pubspec_version.sh" "$ROOT_DIR/pubspec.yaml"
  fi
}

# FLUTTER_BIN when it is set, the `flutter` on PATH otherwise.
flutter_bin() {
  local bin="${FLUTTER_BIN:-}"
  if [[ -z "$bin" ]]; then
    bin="$(command -v flutter || true)"
  fi
  if [[ -z "$bin" || ! -x "$bin" ]]; then
    echo "Flutter executable not found. Set FLUTTER_BIN=/path/to/flutter." >&2
    return 1
  fi
  printf '%s\n' "$bin"
}
