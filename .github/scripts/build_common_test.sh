#!/usr/bin/env bash
# Covers build/common.sh, and that the bash build scripts get through it: the
# ones this machine can start, which on Linux and macOS together is all four.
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

# A stand-in for Flutter: it writes down what it was asked for, a `|` between
# the arguments, and fails with a status nothing else here uses, which the script
# that called it has to pass on. Only in the root, which Flutter would not find
# from the folder these are started in.
mkdir "$TMP/bin"
CALLS="$TMP/calls"
cat >"$TMP/bin/flutter" <<'EOF'
#!/usr/bin/env bash
[[ -f pubspec.yaml ]] || { echo "No pubspec.yaml in $PWD"; exit 74; }
IFS='|'
printf '%s\n' "$*" >>"$CALLS"
exit 73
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
answers "then pubspec, also when both are empty" 0.20.1 asset_version \
  QUNLEASHED_ASSET_VERSION= QUNLEASHED_VERSION_NAME=

echo
echo "flutter_bin"
answers "FLUTTER_BIN comes first" "$TMP/bin/flutter" flutter_bin \
  FLUTTER_BIN="$TMP/bin/flutter" PATH="$TMP/empty"
stops "no flutter anywhere" "Set FLUTTER_BIN=" flutter_bin PATH="$TMP/empty"
stops "a FLUTTER_BIN that is not there" "Set FLUTTER_BIN=" flutter_bin \
  FLUTTER_BIN="$TMP/nope" PATH="$TMP/bin"
stops "a FLUTTER_BIN that cannot be run" "Set FLUTTER_BIN=" flutter_bin \
  FLUTTER_BIN="$TMP/plain-file" PATH="$TMP/bin"

# Runs a build script up to its first call to Flutter, or to where it stops,
# with the given NAME=VALUE pairs, from a folder that is not the root. Flutter
# is on PATH, which is where CI has it: with FLUTTER_BIN set, a script that
# never looks one up would pass. Traced, to read what the script takes for its
# version.
build() {
  local script="$1"
  shift
  rm -f "$CALLS"
  status=0
  out="$(cd "$TMP/empty" && env -i PATH="$TMP/bin:$PATH" HOME="$TMP" CALLS="$CALLS" "$@" \
    bash -x "$ROOT/.github/scripts/build/$script" 2>&1)" || status=$?
  asked=""
  if [[ -f "$CALLS" ]]; then asked="$(cat "$CALLS")"; fi
}

# $1 calls Flutter for $3, takes $2 for its version and ends with Flutter's
# status: a script that went on would end with another.
reached() {
  if [[ "$status" == 73 && "$asked" == "$3" && "$out" == *"+ VERSION_NAME=$2"$'\n'* ]]; then
    pass "$1 builds $2 with: $3"
  else
    fail "$1 exited $status, asked for '$asked' (want $2 and '$3'): $out"
  fi
}

check_script() {
  local script="$1" want="${2// /|}"
  pubspec_says 0.20.1
  # As CI starts it, and as a person does.
  build "$script" QUNLEASHED_ASSET_VERSION=0.21.0-dev.110010 \
    QUNLEASHED_FLUTTER_BUILD_ARGS="--build-name=0.21.0 --dart-define=A=b"
  reached "$script" 0.21.0-dev.110010 "$want|--build-name=0.21.0|--dart-define=A=b"
  build "$script"
  reached "$script" 0.20.1 "$want"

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

pubspec_says 0.20.1
build android.sh QUNLEASHED_FLUTTER_BUILD_ARGS=$'--build-name=1.0.0\n--build-number=2'
if [[ "$status" != 0 && -z "$asked" && "$out" == *"has more than one line"* ]]; then
  pass "a second line of arguments stops the build, before Flutter"
else
  fail "a second line of arguments exited $status, asked for '$asked': $out"
fi

# The runs above end at the first call to Flutter, and android.sh has two. So no
# script may build around the function. The pattern has to find the function
# itself, so one that matches nothing is a failure too.
direct="$(cd "$HERE/build" && grep -lE '"\$FLUTTER_BIN" build|QUNLEASHED_FLUTTER_BUILD_ARGS' ./*.sh || true)"
[[ "$direct" == "./common.sh" ]] && pass "no build script builds around flutter_build" \
  || fail "these call flutter build themselves: ${direct//$'\n'/ }"

echo
if (( failures )); then
  echo "$failures failure(s)." >&2
  exit 1
fi
echo "All build/common.sh checks passed."
