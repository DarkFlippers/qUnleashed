#!/usr/bin/env bash
# Covers build/linux.sh past its Flutter call, where build_common_test.sh stops
# it. What comes after the build used to run first at a release (#340): the
# strip, and the calls that hand the bundle and the stripped copy to
# check_linux_abi.sh. That script's suite covers what each check decides. This
# one covers that linux.sh asks, stops when a check refuses, and packages the
# copy that was checked.
#
# In a copy of the tree, for the reason build_common_test.sh gives. Flutter,
# objdump and strip are stand-ins: the Flutter one writes a bundle whose images
# are the ELF magic and a line naming their sections, objdump -h reads that
# line, and strip --strip-debug takes .debug_info out of it. linux_package.sh
# is swapped for one that keeps what it was given. Linux only, like its
# subject, which needs bash 4.
set -Eeuo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
failures=0

pass() { printf '  ok    %s\n' "$1"; }
fail() {
  printf '  FAIL  %s\n' "$1"
  [[ -n "${2:-}" ]] && printf '%s\n' "$2" | sed 's/^/          /'
  failures=$((failures + 1))
}

echo "build/linux.sh"

ROOT="$TMP/root"
mkdir -p "$ROOT/.github" "$ROOT/lib/services" "$TMP/bin" "$TMP/empty"
cp -R "$HERE" "$ROOT/.github/scripts"
cat >"$ROOT/lib/services/native.dart" <<'EOF'
DynamicLibrary openNativeLibrary(String base) => DynamicLibrary.open(base);

final alpha = openNativeLibrary('alpha');
final beta = openNativeLibrary('beta');
EOF

case "$(uname -m)" in
  x86_64 | amd64) ARCH=x64 ;;
  aarch64 | arm64) ARCH=arm64 ;;
esac
BUILD_DIR="$ROOT/build/linux/$ARCH/release/bundle"

# The bundle `flutter build linux --release` leaves: the app and the two
# libraries native.dart opens, with DWARF unless NO_DWARF is set, beside two
# images that never have any and a data file that is not an image at all.
cat >"$TMP/bin/flutter" <<'EOF'
#!/usr/bin/env bash
[[ "$*" == "build linux --release" ]] || {
  echo "flutter stand-in: asked for $*" >&2
  exit 2
}
case "$(uname -m)" in
  x86_64 | amd64) arch=x64 ;;
  aarch64 | arm64) arch=arm64 ;;
esac
bundle="$PWD/build/linux/$arch/release/bundle"
rm -rf "$bundle"
mkdir -p "$bundle/lib" "$bundle/data"
image() { printf '\177ELF\n%s\n' "$2" >"$bundle/$1"; }
dwarf=".text .dynsym .debug_info"
[[ -z "${NO_DWARF:-}" ]] || dwarf=".text .dynsym"
image qunleashed "$dwarf"
chmod 755 "$bundle/qunleashed"
image lib/libalpha.so "$dwarf"
image lib/libbeta.so "$dwarf"
image lib/libapp.so ".text .dynsym"
image lib/libflutter_linux_gtk.so ".text .dynsym"
printf 'icu data\n' >"$bundle/data/icudtl.dat"
EOF

# `objdump -h`, in the shape the real one prints: the file's path first.
cat >"$TMP/bin/objdump" <<'EOF'
#!/usr/bin/env bash
[[ "$1" == -h && $# -eq 2 ]] || {
  echo "objdump stand-in: expected -h and an image, got: $*" >&2
  exit 2
}
printf '\n%s:     file format elf64-x86-64\n\nSections:\nIdx Name Size\n' "$2"
i=0
for section in $(sed -n 2p "$2"); do
  printf '%3d %s 00000010\n' "$i" "$section"
  i=$((i + 1))
done
EOF

# Writes down each file it is given. STRIP_DOES=nothing leaves the file as it
# was, and STRIP_DOES=fail fails.
cat >"$TMP/bin/strip" <<'EOF'
#!/usr/bin/env bash
[[ "$1" == --strip-debug && $# -eq 2 ]] || {
  echo "strip stand-in: expected --strip-debug and a file, got: $*" >&2
  exit 2
}
printf '%s\n' "$2" >>"$STRIPPED"
case "${STRIP_DOES:-}" in
  nothing) ;;
  fail)
    echo "strip: $2: cannot write" >&2
    exit 1
    ;;
  *) sed -i '2s/ \.debug_info//' "$2" ;;
esac
EOF
chmod +x "$TMP/bin/flutter" "$TMP/bin/objdump" "$TMP/bin/strip"

# Keeps a copy of the directory it is given, which linux.sh deletes on exit.
cat >"$ROOT/.github/scripts/build/linux_package.sh" <<'EOF'
#!/usr/bin/env bash
cp -a "$1" "$PACKAGED"
EOF

STRIPPED="$TMP/stripped"
PACKAGED="$TMP/packaged"

# run_linux [script] [NAME=VALUE ...] - linux.sh, or a variant of it, from a
# folder that is not the root, with a clean environment.
run_linux() {
  local script="$ROOT/.github/scripts/build/linux.sh"
  if [[ "${1:-}" == */* ]]; then
    script="$1"
    shift
  fi
  rm -rf "$STRIPPED" "$PACKAGED"
  status=0
  # TMPDIR, so that linux.sh's own temporary folder, where it stages the copy,
  # is one this suite can name.
  out="$(cd "$TMP/empty" && env -i PATH="$PATH" HOME="$TMP" TMPDIR="$TMP" \
    FLUTTER_BIN="$TMP/bin/flutter" OBJDUMP="$TMP/bin/objdump" \
    STRIP="$TMP/bin/strip" QUNLEASHED_ASSET_VERSION=0.21.0 \
    STRIPPED="$STRIPPED" PACKAGED="$PACKAGED" "$@" \
    bash "$script" 2>&1)" || status=$?
}

# The sections line of each ELF image under a directory, as `path: sections`.
sections_under() {
  local file
  while IFS= read -r file; do
    [[ "$(head -c 4 "$file")" == $'\177ELF' ]] || continue
    printf '%s: %s\n' "${file#"$1"/}" "$(sed -n 2p "$file")"
  done < <(find "$1" -type f | sort)
}

# refused <name> <needle> - the run stopped, said why, and packaged nothing.
refused() {
  if ((status == 0)); then
    fail "$1" "exited 0:"$'\n'"$out"
  elif [[ "$out" != *"$2"* ]]; then
    fail "$1" "stopped, but not for '$2':"$'\n'"$out"
  elif [[ -e "$PACKAGED" ]]; then
    fail "$1" "stopped for '$2', but after packaging"
  else
    pass "$1"
  fi
}

# --- a healthy build --------------------------------------------------------

run_linux
if ((status != 0)); then
  fail "a healthy build is packaged" "exited $status:"$'\n'"$out"
else
  pass "a healthy build is packaged"

  # The bundle is checked before the strip and again after it: the first is
  # what stops a build without DWARF early, the second what notices a strip
  # in place.
  checked="$(grep -c 'image(s) carry DWARF' <<<"$out" || true)"
  if [[ "$checked" == 2 ]]; then
    pass "the bundle is checked before the strip and after it"
  else
    fail "the bundle is checked before the strip and after it" \
      "said 'carry DWARF' $checked time(s):"$'\n'"$out"
  fi

  # Each ELF image of a copy, and nothing else: not the bundle the Sentry
  # step reads, and not the data file.
  want="$(cd "$BUILD_DIR" && find . -type f | sort | sed 's|^\./||' | grep -v '^data/')"
  got="$(sed "s|^$TMP/[^/]*/bundle/||" "$STRIPPED" | sort)"
  if [[ "$got" == "$want" ]] && ! grep -qF "$ROOT/" "$STRIPPED"; then
    pass "strip runs over each image of a copy"
  else
    fail "strip runs over each image of a copy" \
      "want:"$'\n'"$want"$'\n'"stripped:"$'\n'"$(cat "$STRIPPED")"
  fi

  packaged="$(sections_under "$PACKAGED")"
  if [[ "$packaged" != *.debug_info* && "$(grep -c '\.dynsym' <<<"$packaged")" == 5 &&
    -f "$PACKAGED/data/icudtl.dat" ]]; then
    pass "what is packaged is stripped, and whole"
  else
    fail "what is packaged is stripped, and whole" "$packaged"
  fi

  kept="$(sections_under "$BUILD_DIR" | grep -c '\.debug_info' || true)"
  if [[ "$kept" == 3 ]]; then
    pass "the bundle the Sentry step reads keeps its DWARF"
  else
    fail "the bundle the Sentry step reads keeps its DWARF" \
      "$(sections_under "$BUILD_DIR")"
  fi
fi

# --- each check stops the build ---------------------------------------------

# #310: nothing to strip, so the strip and the check after it would pass. The
# check before it is the one that has to stop the build, and it has to stop it
# before the strip.
run_linux NO_DWARF=1
refused "a build without DWARF stops before the strip" "No .debug_info"
if [[ -e "$STRIPPED" ]]; then
  fail "a build without DWARF is not stripped" "stripped:"$'\n'"$(cat "$STRIPPED")"
else
  pass "a build without DWARF is not stripped"
fi

run_linux STRIP_DOES=nothing
refused "a strip that leaves DWARF stops the build" "survived the strip"

run_linux STRIP_DOES=fail
refused "a strip that fails stops the build" "strip failed on"

# The check after the strip, which no correct build can make fire: it is there
# for a rewrite that strips the bundle itself. So the rewrite is made here, on
# a copy, and has to be refused.
# Beside linux.sh, so that it finds the root from its own path the same way.
IN_PLACE="$ROOT/.github/scripts/build/linux_in_place.sh"
sed -E '/--(list-elf|check-stripped) /s/"\$STAGE_DIR"/"$BUILD_DIR"/' \
  "$ROOT/.github/scripts/build/linux.sh" >"$IN_PLACE"
rewritten="$(diff "$ROOT/.github/scripts/build/linux.sh" "$IN_PLACE" | grep -c '^>' || true)"
if [[ "$rewritten" != 2 ]]; then
  fail "a strip in place stops the build" \
    "the rewrite changed $rewritten line(s), not 2: update it to match linux.sh"
else
  run_linux "$IN_PLACE"
  refused "a strip in place stops the build" "No .debug_info"
fi

echo
if ((failures > 0)); then
  echo "::error::build_linux_test.sh: $failures case(s) failed."
  exit 1
fi
echo "All checks passed."
