#!/usr/bin/env bash
# Covers build/common.sh, and that each bash build script gets through it.
#
# No pull request runs a build script, so a fault in the part they share would
# first show as a red dev build on `main` - on every platform but Windows.
#
# Everything happens in a copy of the tree, because a build script clears old
# outputs and writes into the root it finds from its own path.
set -Eeuo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
failures=0

pass() { printf '  ok    %s\n' "$1"; }
fail() { printf '  FAIL  %s\n' "$1"; failures=$((failures + 1)); }

ROOT="$TMP/root"
mkdir -p "$ROOT/.github" "$ROOT/lib/services" "$ROOT/assets/img" "$TMP/empty"
cp -R "$HERE" "$ROOT/.github/scripts"
# What linux.sh and macos.sh want to see before they build.
cp "$REPO/lib/services/native.dart" "$ROOT/lib/services/native.dart"
: >"$ROOT/assets/img/bg.jpg"

pubspec_says() { printf 'name: qunleashed\nversion: %s\n' "$1" >"$ROOT/pubspec.yaml"; }

# A stand-in for Flutter: it writes down what it was asked for and fails, which
# ends the script that called it.
mkdir "$TMP/bin"
CALLS="$TMP/calls"
cat >"$TMP/bin/flutter" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$CALLS"
exit 1
EOF
chmod +x "$TMP/bin/flutter"
printf 'not a program\n' >"$TMP/plain-file"

# Calls a function of common.sh the way a build script does, with a clean
# environment plus the given NAME=VALUE pairs. By bash's own path, because some
# cases leave nothing on PATH.
ask() {
  local function="$1"
  shift
  env -i PATH="$PATH" ROOT_DIR="$ROOT" "$@" "$BASH" -c '
    set -Eeuo pipefail
    . "$ROOT_DIR/.github/scripts/build/common.sh"
    ANSWER="$('"$function"')"
    printf "%s" "$ANSWER"' 2>&1
}

answers() {
  local label="$1" want="$2" got
  shift 2
  got="$(ask "$@")" || got="<failed> $got"
  [[ "$got" == "$want" ]] && pass "$label" || fail "$label -> '$got' (want '$want')"
}

stops() {
  local label="$1" because="$2" got
  shift 2
  if got="$(ask "$@")"; then
    fail "$label gave '$got'"
  elif [[ "$got" != *"$because"* ]]; then
    fail "$label stopped for the wrong reason: $got"
  else
    pass "$label stops the build"
  fi
}

echo "asset_version"
pubspec_says 0.20.1+5
answers "the asset version comes first" 0.21.0-dev.110010 asset_version \
  QUNLEASHED_ASSET_VERSION=0.21.0-dev.110010 QUNLEASHED_VERSION_NAME=0.21.0
answers "then the version name" 0.21.0 asset_version QUNLEASHED_VERSION_NAME=0.21.0
answers "then pubspec" 0.20.1 asset_version
answers "an empty variable is not a version" 0.20.1 asset_version \
  QUNLEASHED_ASSET_VERSION= QUNLEASHED_VERSION_NAME=
pubspec_says 0.20.1~x
stops "a pubspec that is not a version" "must be major.minor.patch, not '0.20.1~x'" asset_version

echo
echo "flutter_bin"
answers "FLUTTER_BIN comes first" "$TMP/bin/flutter" flutter_bin \
  FLUTTER_BIN="$TMP/bin/flutter" PATH="$TMP/empty"
answers "then the flutter on PATH" "$TMP/bin/flutter" flutter_bin PATH="$TMP/bin"
stops "no flutter anywhere" "Set FLUTTER_BIN=" flutter_bin PATH="$TMP/empty"
stops "a FLUTTER_BIN that is not there" "Set FLUTTER_BIN=" flutter_bin \
  FLUTTER_BIN="$TMP/nope" PATH="$TMP/bin"
stops "a FLUTTER_BIN that cannot be run" "Set FLUTTER_BIN=" flutter_bin \
  FLUTTER_BIN="$TMP/plain-file" PATH="$TMP/bin"

# Runs a build script up to its first call to Flutter, or to where it stops.
build() {
  rm -f "$CALLS"
  status=0
  out="$(env -i PATH="$PATH" HOME="$TMP" CALLS="$CALLS" \
    FLUTTER_BIN="$TMP/bin/flutter" QUNLEASHED_FLUTTER_BUILD_ARGS=--from-ci \
    bash "$ROOT/.github/scripts/build/$1" 2>&1)" || status=$?
  asked=""
  if [[ -f "$CALLS" ]]; then asked="$(cat "$CALLS")"; fi
}

check_script() {
  local script="$1" want="$2 --from-ci"
  pubspec_says 0.20.1
  build "$script"
  if [[ "$status" != 0 && "$asked" == "$want" ]]; then
    pass "$script asks Flutter for: $want"
  else
    fail "$script exited $status having asked for '$asked' (want '$want'): $out"
  fi

  pubspec_says 0.20
  build "$script"
  if [[ "$status" != 0 && -z "$asked" && "$out" == *"not '0.20'"* ]]; then
    pass "$script stops at a bad version, before Flutter"
  else
    fail "$script with a bad version exited $status, asked for '$asked': $out"
  fi
}

echo
echo "the build scripts"
check_script android.sh "build apk --release --split-per-abi"
case "$(uname -s)" in
  Linux) check_script linux.sh "build linux --release" ;;
  Darwin)
    check_script macos.sh "build macos --release"
    check_script ios.sh "build ios --release --no-codesign"
    ;;
esac

echo
if (( failures )); then
  echo "$failures failure(s)." >&2
  exit 1
fi
echo "All build/common.sh checks passed."
