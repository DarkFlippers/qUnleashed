# What the bash build scripts share.
#
# Sourced, not run, once the script has set ROOT_DIR. `asset_version` and
# `flutter_bin` print their answer, or say why there is none and fail, and
# `NAME="$(function)"` under `set -e` then stops the build.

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

# Runs `flutter build` with these arguments and the ones CI adds, once the
# script has set FLUTTER_BIN, and ends the script when it fails.
#
# Two things here are for the bash 3.2 macOS ships. There `set -e` does not act
# on a failed `( … )`: while ios.sh and macos.sh had this line of their own, a
# failed build went on to package the app an earlier one had left. It does act
# on a failed function, and `|| exit` does not leave it to that. And an empty
# array counts as unset there, which `set -u` refuses, so it is only expanded
# when it holds something.
flutter_build() {
  local from_ci=()
  read -r -a from_ci <<< "${QUNLEASHED_FLUTTER_BUILD_ARGS:-}"
  (cd "$ROOT_DIR" && "$FLUTTER_BIN" build "$@" ${from_ci[@]+"${from_ci[@]}"}) || exit
}
