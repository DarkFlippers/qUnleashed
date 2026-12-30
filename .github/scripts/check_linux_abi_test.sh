#!/usr/bin/env bash
# Covers check_linux_abi.sh. All its modes but --check-runner and
# --print-floor run only in auto-release.yml's Linux job, which only ever
# builds on a push or a dispatch - so their logic would otherwise be first
# exercised on the run that matters.
#
# The failure worth pinning is the quiet one. #280 shipped because nothing was
# looking; a guard that looks and always says yes leaves the project exactly
# where it was while reading as covered. So the negative cases are the point,
# and each asserts the *message* as well as the exit code - four early cases did
# not, and each passed on a mechanism other than the one its name claimed.
#
# Four things this suite holds that reading the guard will not catch, each
# written after a mutation run found the suite green without it:
#
#  * every image is read, not just the first. The objdump stub answers per file,
#    and two cases put the offending symbol in one file only.
#  * the comparison is tight. Fixtures sit one notch above the floor -
#    GLIBC_2.36, GLIBCXX_3.4.30, CXXABI_1.3.14, GLib 2.74 - because a
#    comparison slack by two patch levels passed a suite whose only bad
#    versions were far above it.
#  * `--print-floor` agrees with what is enforced rather than merely being
#    well-shaped, and README.md's table agrees with both. The cases are derived
#    from the printed numbers, never restating them.
#  * the release path. auto-release.yml calls the guard with no bundle
#    argument, so the bundle is resolved from QU_REPO_ROOT; check_ffi_exports.sh
#    died on exactly that computation in its first release while every one of
#    its tests passed an explicit path.
#
# objdump and pkg-config are pointed at stubs through the guard's own OBJDUMP
# and PKG_CONFIG overrides rather than a PATH prefix, so the suite cannot
# accidentally exercise the real tools. The stubs emit the shape real
# `objdump -T` prints, tab included, and refuse arguments the guard should not
# pass. `env -i` for the reason derive_version_test.sh gives: the developer's
# own environment must not be able to change a result.
set -Eeuo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$HERE/check_linux_abi.sh"
REPO_ROOT="$(cd "$HERE/../.." && pwd)"
# Physical, because the guard resolves the bundle it is given and prints that
# path: under a TMPDIR reached through a link, needles built from this would
# not match.
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
TMP="$(cd -P -- "$TMP" && pwd -P)"
failures=0

pass() { printf '  ok    %s\n' "$1"; }
fail() {
  printf '  FAIL  %s\n' "$1"
  [[ -n "${2:-}" ]] && printf '%s\n' "$2" | sed 's/^/          /'
  failures=$((failures + 1))
}

echo "check_linux_abi.sh"

# --- fixtures ---------------------------------------------------------------

STUBS="$TMP/stubs"
mkdir -p "$STUBS"

# Answers --modversion glib-2.0 from STUB_GLIB. An empty value stands for a
# pkg-config that cannot find the module, a real failure mode on a runner
# missing libgtk-3-dev.
cat >"$STUBS/pkg-config" <<'EOF'
#!/usr/bin/env bash
if [[ -z "${STUB_GLIB:-}" ]]; then
  echo "Package glib-2.0 was not found" >&2
  exit 1
fi
printf '%s\n' "$STUB_GLIB"
EOF

# Keyed on the image, so a guard that reads only one file is caught.
# STUB_SYMBOLS_<sanitised basename> wins over STUB_SYMBOLS_DEFAULT for -T, and
# STUB_SECTIONS_<sanitised basename> over STUB_SECTIONS_DEFAULT for -h - a
# list of section names. STUB_FAIL_<sanitised basename> makes objdump fail for
# that one file.
#
# The argument check holds the guard to `objdump -T <image>` and
# `objdump -h <image>`: without it nothing says which table the guard asks
# for, or that it passes a file at all. -h prints the file's path first, as
# the real one does, which is what a guard matching anywhere in the output
# would trip on.
cat >"$STUBS/objdump" <<'EOF'
#!/usr/bin/env bash
if [[ "$1" != -[Th] || $# -ne 2 ]]; then
  echo "objdump stub: expected -T or -h and an image, got: $*" >&2
  exit 2
fi
name="${2##*/}"
key="${name//[^A-Za-z0-9]/_}"
fail="STUB_FAIL_$key"
if [[ -n "${!fail-}" ]]; then
  echo "objdump: $2: file format not recognized" >&2
  exit 1
fi
if [[ "$1" == -h ]]; then
  sections="STUB_SECTIONS_$key"
  printf '\n%s:     file format elf64-x86-64\n\nSections:\n' "$2"
  echo 'Idx Name          Size      VMA               LMA               File off  Algn'
  i=0
  for section in ${!sections-${STUB_SECTIONS_DEFAULT-}}; do
    printf '%3d %-13s 00000010  0000000000001000  0000000000001000  00001000  2**4\n' "$i" "$section"
    echo '                  CONTENTS, ALLOC, LOAD, READONLY, CODE'
    i=$((i + 1))
  done
  exit 0
fi
symbols="STUB_SYMBOLS_$key"
if [[ -n "${!symbols-}" ]]; then
  printf '%s\n' "${!symbols}"
else
  printf '%s\n' "${STUB_SYMBOLS_DEFAULT-}"
fi
EOF
chmod +x "$STUBS/pkg-config" "$STUBS/objdump"

# elf <path> <mode> - a file the guard takes for an ELF image: it reads only
# the four magic bytes, and the objdump stub answers for the rest.
elf() {
  mkdir -p "$(dirname "$1")"
  printf '\177ELF' >"$1"
  chmod "$2" "$1"
}

# A bundle in the shape `flutter build linux` leaves behind: the binary at the
# root and libraries under lib/, sentry-native's among them. No program, as in
# the real one since sentry_flutter 10.
make_bundle() {
  elf "$1/qunleashed" 755
  elf "$1/lib/libflutter_linux_gtk.so" 644
  elf "$1/lib/libjni.so" 644
  elf "$1/lib/libsentry.so" 644
}

BUNDLE="$TMP/bundle"
make_bundle "$BUNDLE"

undef() { printf '0000000000000000      DF *UND*\t0000000000000000  %s %s\n' "$1" "${2:-a_symbol}"; }
defined() { printf '0000000000001139 g    DF .text\t000000000000001b  %s %s\n' "$1" "${2:-a_symbol}"; }

# What a bundle built on the floor image really carries: these are the five
# families the first Linux build on the pinned image reported, not a guess.
# GCC_3.0 is here on purpose: libgcc_s provides it, it is in UNRULED_FAMILIES,
# and it must not turn the run red. CURL_OPENSSL_4 arrives through
# sentry-native, which links libcurl as its Linux transport. The last line is a
# *defined* symbol, which must be ignored.
ON_FLOOR="$(
  undef GLIBC_2.35 memcpy
  undef GLIBC_2.2.5 printf
  undef GLIBCXX_3.4.29 _ZNSt8__detail
  undef CXXABI_1.3.13 __cxa_throw
  undef GCC_3.0 _Unwind_Resume
  undef CURL_OPENSSL_4 curl_easy_init
  defined Base qunleashed_main
)"

# What varies between invocations, as section-scoped defaults rather than four
# runner functions: the script to run, the mode ("" for none), the bundle
# argument ("" means pass none, which is the release path), and variables for
# every case of a section, which a case's own come after.
SUT="$SCRIPT"
SUT_MODE=""
SUT_BUNDLE="$BUNDLE"
SUT_ENV=()

# run <glib> <symbols> [VAR=VALUE ...] - trailing assignments reach the stub,
# and `env` applies them in order so one can override a default above.
run() {
  local glib="$1" symbols="$2"
  shift 2
  env -i PATH="$PATH" QU_REPO_ROOT="$REPO_ROOT" \
    OBJDUMP="$STUBS/objdump" PKG_CONFIG="$STUBS/pkg-config" \
    STUB_GLIB="$glib" STUB_SYMBOLS_DEFAULT="$symbols" \
    "${SUT_ENV[@]+"${SUT_ENV[@]}"}" "$@" \
    bash "$SUT" ${SUT_MODE:+"$SUT_MODE"} ${SUT_BUNDLE:+"$SUT_BUNDLE"} 2>&1
}

# says <out> <needle> - whether the output says it, or for a needle that
# starts with `!`, whether it does not.
says() {
  if [[ "$2" == '!'* ]]; then
    ! grep -qF -- "${2#!}" <<<"$1"
  else
    grep -qF -- "$2" <<<"$1"
  fi
}

# expect_green <name> [needle...] -- <glib> <symbols> [VAR=VALUE ...]
# A needle that starts with `!` must not be said, in this and in expect_red.
expect_green() {
  local name="$1" needles=()
  shift
  while [[ $# -gt 0 && "$1" != "--" ]]; do
    needles+=("$1")
    shift
  done
  shift
  local out needle
  if ! out="$(run "$@")"; then
    fail "$name" "$out"
    return
  fi
  for needle in "${needles[@]+"${needles[@]}"}"; do
    if ! says "$out" "$needle"; then
      fail "$name" "passed, but the output fails '$needle':"$'\n'"$out"
      return
    fi
  done
  pass "$name"
}

# expect_red <name> <needle...> -- <glib> <symbols> [VAR=VALUE ...]
expect_red() {
  local name="$1" needles=()
  shift
  while [[ $# -gt 0 && "$1" != "--" ]]; do
    needles+=("$1")
    shift
  done
  shift
  local out needle
  if out="$(run "$@")"; then
    fail "$name" "expected a refusal, got:"$'\n'"$out"
    return
  fi
  for needle in "${needles[@]+"${needles[@]}"}"; do
    if ! says "$out" "$needle"; then
      fail "$name" "refused, but the output fails '$needle':"$'\n'"$out"
      return
    fi
  done
  pass "$name"
}

# --- the happy path ---------------------------------------------------------

expect_green "a bundle built on the floor image is accepted" -- 2.72.4 "$ON_FLOOR"

# 2.9 is numerically below 2.72 and lexically above it. A string comparison
# gets this backwards, and the whole script is a version comparison.
expect_green "GLib 2.9 reads as older than 2.72, not newer" -- 2.9.0 "$ON_FLOOR"

# A leading zero is an invalid octal literal to bash arithmetic. Both cases are
# here because only the second can tell: an arithmetic error inside
# `((...)) && return` is swallowed by the `&&`, so the comparison falls through
# to "within" - right for 2.08 by accident, wrong for 2.080.
expect_green "a version component with a leading zero is read as decimal" \
  -- 2.08 "$ON_FLOOR"
expect_red "a leading zero above the floor is still above it" \
  "above the 2.72 floor" -- 2.080 "$ON_FLOOR"

# --- the build environment --------------------------------------------------

# The #280 case, and the only check that can see it: the symbol table says
# nothing about GLib, so the bundle here is the *same* bundle that passes above.
# Only the build machine differs.
expect_red "GLib 2.80 on the build machine is refused" \
  "above the 2.72 floor" -- 2.80.0 "$ON_FLOOR"

# One notch above, not four: Debian 12's GLib, which the guard's comment names
# as the next version up.
expect_red "GLib 2.74 is refused, not just 2.80" \
  "above the 2.72 floor" -- 2.74.0 "$ON_FLOOR"

expect_red "a GLib version that cannot be read is refused" \
  "Could not read the glib-2.0 version" -- "" "$ON_FLOOR"

expect_red "a GLib version that is not a version is refused" \
  "Unexpected glib-2.0 version string" -- "2.72-ubuntu3" "$ON_FLOOR"

# --- the finished artifact --------------------------------------------------

expect_red "a glibc symbol above the floor is refused" \
  "needs GLIBC_2.38" -- 2.72.4 "$ON_FLOOR$(undef GLIBC_2.38 strlcpy)"

# Ubuntu 22.10's glibc: the nearest miss, and the one a slack comparison lets
# through.
expect_red "a glibc symbol one version above the floor is refused" \
  "needs GLIBC_2.36" -- 2.72.4 "$ON_FLOOR$(undef GLIBC_2.36 arc4random)"

# GCC 12's libstdc++, i.e. Debian 12 and Ubuntu 22.10.
expect_red "a libstdc++ symbol one version above the floor is refused" \
  "needs GLIBCXX_3.4.30" -- 2.72.4 "$ON_FLOOR$(undef GLIBCXX_3.4.30 _ZNSt6chrono)"

# CXXABI had no reject-direction case at all, so its floor was only ever
# exercised by being satisfied.
expect_red "a C++ ABI symbol above the floor is refused" \
  "needs CXXABI_1.3.14" -- 2.72.4 "$ON_FLOOR$(undef CXXABI_1.3.14 __cxa_call_terminate)"

# 3.3 settles the comparison before 30 is reached, so this is *within* a 3.4.29
# floor. The only shape that tells "component by component" from "last
# component only", and GLIBCXX_3.3 is a real historical tag.
expect_green "a symbol below the floor in an earlier component is accepted" \
  -- 2.72.4 "$ON_FLOOR$(undef GLIBCXX_3.3.30 _ZNSt8ios_base)"

# --- every image is read ----------------------------------------------------

# A guard that reads only the binary, or only the libraries, passes everything
# above - the stub used to answer the same thing for every file, so nothing
# could tell.
# The needle is the image and not just the symbol, because naming the bundle
# is what the first real run did and it left the question open: a reference can
# come from something built in this job or from a prebuilt library carried in,
# and which one it is decides the answer. Relative to the bundle, so the
# fixture's absolute temp path cannot make this pass by accident.
expect_red "a too-new symbol in a library only is refused, and names it" \
  "lib/libjni.so needs GLIBC_2.38" -- 2.72.4 "$ON_FLOOR" \
  "STUB_SYMBOLS_libjni_so=$ON_FLOOR$(undef GLIBC_2.38 strlcpy)"

expect_red "a too-new symbol in the app binary only is refused, and names it" \
  "qunleashed needs GLIBC_2.38" -- 2.72.4 "$ON_FLOOR" \
  "STUB_SYMBOLS_qunleashed=$ON_FLOOR$(undef GLIBC_2.38 strlcpy)"

# And on a green run, where no fault names anything, the summary is the only
# thing that can say where a family came from. Each family a needle names lives
# in one image only, so the needles hold whatever order the guard reads the
# images in.
expect_green "the summary names an image for each family" \
  "CXXABI via qunleashed" "CURL_OPENSSL via lib/libflutter_linux_gtk.so" \
  -- 2.72.4 "$(undef GLIBC_2.2.5 printf)" \
  "STUB_SYMBOLS_libflutter_linux_gtk_so=$(
    undef GLIBC_2.2.5 printf
    undef CURL_OPENSSL_4 curl_easy_init
  )" "STUB_SYMBOLS_qunleashed=$(
    undef GLIBC_2.35 memcpy
    undef CXXABI_1.3.13 __cxa_throw
  )"

# objdump failing on one image is the same hole from the other side: the
# aggregate "found no references" check is satisfied by any one readable file.
expect_red "objdump failing on the app binary is refused" \
  "could not read" -- 2.72.4 "$ON_FLOOR" "STUB_FAIL_qunleashed=1"

expect_red "objdump failing on a library is refused" \
  "could not read" -- 2.72.4 "$ON_FLOOR" "STUB_FAIL_libflutter_linux_gtk_so=1"

# --- programs the app starts ------------------------------------------------

# A program in lib/, where sentry_flutter 9's crash handler shipped without its
# execute bit (#625). None ships now, so this one is made up. Each scenario
# gets a fresh bundle, so that what one leaves behind cannot be what makes the
# next pass; the cases inside one share it on purpose.
#
# The other half - that a library or the app binary is not taken for a program
# - is held by make_bundle: it writes both as ELF images, the app binary with
# its execute bit and the libraries without one - real plugin libraries ship
# 0755 since install(PROGRAMS), so this rests on the fixture's 0644. A guard
# that took a library for a program would refuse it in every green case above;
# one that took the app binary would name it in the summaries below.
programs_bundle() {
  PROGRAMS="$TMP/programs-$1"
  make_bundle "$PROGRAMS"
  elf "$PROGRAMS/lib/helper" 755
  SUT_BUNDLE="$PROGRAMS"
}

programs_bundle no-bit
chmod 644 "$PROGRAMS/lib/helper"
expect_red "a program without its execute bit is refused, and names it" \
  "lib/helper is a program without its execute bit" \
  -- 2.72.4 "$ON_FLOOR"
expect_red "a program without its bit does not hide a too-new symbol" \
  "lib/helper is a program without its execute bit" \
  "needs GLIBC_2.38" -- 2.72.4 "$ON_FLOOR$(undef GLIBC_2.38 strlcpy)"

# Not merely "not refused", which a guard that never saw the program would
# also manage: the summary can only name the helper if it was read.
programs_bundle read
expect_green "a program with its execute bit is accepted, and is read" \
  "Programs checked for their execute bit: lib/helper." \
  "CURL_OPENSSL via lib/helper" \
  -- 2.72.4 "$(undef GLIBC_2.35 memcpy)" \
  "STUB_SYMBOLS_helper=$(undef CURL_OPENSSL_4 curl_easy_init)"

# Read for the floor like a library, so it is named when it is the only image
# asking for too much.
expect_red "a too-new symbol in a program only is refused, and names it" \
  "lib/helper needs GLIBC_2.38" -- 2.72.4 "$ON_FLOOR" \
  "STUB_SYMBOLS_helper=$ON_FLOOR$(undef GLIBC_2.38 strlcpy)"

expect_red "objdump failing on a program is refused, and names it" \
  "could not read $PROGRAMS/lib/helper" -- 2.72.4 "$ON_FLOOR" \
  "STUB_FAIL_helper=1"

# The helper sorts first; the one without its bit comes after it.
programs_bundle every
elf "$PROGRAMS/lib/zz_helper" 644
expect_red "every program is checked for its bit, not only the first" \
  "lib/zz_helper is a program without its execute bit" -- 2.72.4 "$ON_FLOOR"
# And the summary names what was found, not what was expected.
chmod 755 "$PROGRAMS/lib/zz_helper"
expect_green "the summary names every program it checked" \
  "Programs checked for their execute bit: lib/helper lib/zz_helper." \
  -- 2.72.4 "$ON_FLOOR"

# The mode, not whether the user running the guard may execute it. 744 only
# its owner may run; each of the others is short of exactly one bit, which is
# what tells "all three" from any two - 750, a copy under umask 027, is the
# realistic one.
for mode in 744 655 745 750; do
  programs_bundle "mode-$mode"
  chmod "$mode" "$PROGRAMS/lib/helper"
  expect_red "a program with mode $mode is refused" \
    "lib/helper is a program without its execute bit for" \
    "everyone (mode $mode)" -- 2.72.4 "$ON_FLOOR"
done

# A link ships as a link, so every kind is refused, none first taken for
# something else, and none hiding another fault: one out of the bundle,
# however good its target is here; one inside it; the app binary, set aside
# from the programs; one named like a library, which would go to objdump; one
# to a directory, here its own, which a walk would stop on; and one to
# nothing, which would fail to open and stop the run. Each carries a symbol
# fault to show it hides none, so a link that fails the run on its own is the
# first case.
elf "$TMP/outside-elf" 755
programs_bundle link-alone
ln -s "$TMP/outside-elf" "$PROGRAMS/lib/extra-handler"
expect_red "a link alone fails the run" \
  "::error::lib/extra-handler is a link" -- 2.72.4 "$ON_FLOOR"
# link_case <scenario> <link, relative to the bundle> <target> <case name>
#           [VAR=VALUE for the guard...]
link_case() {
  programs_bundle "$1"
  mkdir -p "$(dirname "$PROGRAMS/$2")"
  rm -f "$PROGRAMS/$2"
  ln -s "$3" "$PROGRAMS/$2"
  expect_red "$4" "::error::$2 is a link" "needs GLIBC_2.38" \
    -- 2.72.4 "$ON_FLOOR$(undef GLIBC_2.38 strlcpy)" "${@:5}"
}
link_case link-out bin/helper "$TMP/outside-elf" \
  "a link out of the bundle is refused, however good its target"
link_case link-in bin/helper ../lib/helper \
  "a link inside the bundle is refused too"
link_case app-link qunleashed "$TMP/outside-elf" \
  "the app binary as a link is refused too"
# objdump reading it would fail here, and that would stop the run before the
# symbol fault is counted.
link_case lib-link lib/libplugin.so "$TMP/outside-elf" \
  "a link named like a library is refused, not read as one" \
  STUB_FAIL_libplugin_so=1
link_case dir-link lib/extra . \
  "a link to a directory is refused, not walked"
link_case link-dangling bin/helper "$TMP/nowhere" \
  "a dangling link is refused"

# --- the libraries the bundle has to carry, or must not -------------------

# Each with a symbol fault beside it, to show the one does not hide the other.
programs_bundle no-sentry
rm "$PROGRAMS/lib/libsentry.so"
expect_red "a bundle without libsentry.so is refused" \
  "lib/libsentry.so is missing from the bundle" "needs GLIBC_2.38" \
  -- 2.72.4 "$ON_FLOOR$(undef GLIBC_2.38 strlcpy)"
programs_bundle sentry-elsewhere
mkdir -p "$PROGRAMS/bin"
mv "$PROGRAMS/lib/libsentry.so" "$PROGRAMS/bin/"
expect_red "libsentry.so outside lib/ is refused as missing" \
  "lib/libsentry.so is missing from the bundle" "needs GLIBC_2.38" \
  -- 2.72.4 "$ON_FLOOR$(undef GLIBC_2.38 strlcpy)"
for place in lib/libdartjni.so bin/libdartjni.so; do
  programs_bundle "dartjni-${place%%/*}"
  elf "$PROGRAMS/$place" 644
  expect_red "a bundle with $place is refused" \
    "$place is in the bundle and must not be" "needs GLIBC_2.38" \
    -- 2.72.4 "$ON_FLOOR$(undef GLIBC_2.38 strlcpy)"
done

# sentry_flutter 9 looked for its handler beside the app and in bin/ as well
# as in lib/, so a program in either is the same program.
programs_bundle bin
elf "$PROGRAMS/bin/helper" 644
expect_red "a program in bin/ is checked too" \
  "bin/helper is a program without its execute bit" \
  -- 2.72.4 "$ON_FLOOR"

# The error prefix is what tells this one from lib/'s message.
programs_bundle beside
elf "$PROGRAMS/helper" 644
expect_red "a program beside the app is checked too" \
  "::error::helper is a program without its execute bit" \
  -- 2.72.4 "$ON_FLOOR"

# What else a bundle carries beside the programs: ICU data, assets, and the
# native_assets.json the install copies into lib/ after a local `flutter test`.
# None is ELF, so none is a program, and none has a bit.
programs_bundle data
mkdir -p "$PROGRAMS/data/flutter_assets"
printf 'icu' >"$PROGRAMS/data/icudtl.dat"
printf 'manifest' >"$PROGRAMS/data/flutter_assets/AssetManifest.bin"
printf '{}' >"$PROGRAMS/lib/native_assets.json"
expect_green "a data file is not taken for a program" \
  "Programs checked for their execute bit: lib/helper." \
  -- 2.72.4 "$ON_FLOOR"

# A versioned soname is still a library: matching `*.so` alone would take it
# for a program and refuse it for a bit it does not need. And it is still read
# for the floor - a listing that put it in neither list would miss it.
programs_bundle soname
elf "$PROGRAMS/lib/libcurl.so.4" 644
elf "$PROGRAMS/lib/libfoo.so.1.2.3" 644
expect_green "a versioned shared library is not taken for a program" \
  -- 2.72.4 "$ON_FLOOR"
expect_red "a versioned shared library is still read for the floor" \
  "lib/libcurl.so.4 needs GLIBC_2.38" -- 2.72.4 "$ON_FLOOR" \
  "STUB_SYMBOLS_libcurl_so_4=$ON_FLOOR$(undef GLIBC_2.38 strlcpy)"

# A library's name ends in `.so` or a version after it; `.so` elsewhere in a
# program's name does not make it one, nor excuse its bit.
programs_bundle so-names
elf "$PROGRAMS/lib/helper.sock-helper" 644
elf "$PROGRAMS/lib/helper_also" 644
expect_red "a program with .so inside its name, or ending in so, is a program" \
  "lib/helper.sock-helper is a program without its execute bit" \
  "lib/helper_also is a program without its execute bit" \
  -- 2.72.4 "$ON_FLOOR"

# No program at all is the real bundle's shape, and passes (the green case
# above) without claiming something was checked.
SUT_BUNDLE="$BUNDLE"
out="$(run 2.72.4 "$ON_FLOOR")" || true
if grep -qF "Programs checked" <<<"$out"; then
  fail "a bundle with no program names none" "$out"
else
  pass "a bundle with no program names none"
fi

# Tab completion adds a trailing slash, and a bundle can be reached through a
# link. Taken as given, a slash breaks the guard's comparison of what find
# prints with "$bundle/...", so the helper goes unmatched and the summary
# carries absolute paths; a link is listed as itself rather than walked,
# so the bundle is refused as a link with no libraries. Hence green runs, and
# the message from its first character.
programs_bundle slash
for given in "$PROGRAMS/" "$PROGRAMS//"; do
  SUT_BUNDLE="$given"
  expect_green "a good bundle given as ${given#"$TMP"/} is accepted" \
    "Programs checked for their execute bit: lib/helper." \
    -- 2.72.4 "$ON_FLOOR"
done
ln -s "$PROGRAMS" "$TMP/linked-bundle"
SUT_BUNDLE="$TMP/linked-bundle"
expect_green "a bundle given through a link is walked, not refused as a link" \
  "Programs checked for their execute bit: lib/helper." \
  -- 2.72.4 "$ON_FLOOR"
chmod 644 "$PROGRAMS/lib/helper"
SUT_BUNDLE="$PROGRAMS/"
expect_red "a trailing slash on a bad bundle names the program as usual" \
  "::error::lib/helper is a program without its execute bit" \
  -- 2.72.4 "$ON_FLOOR"

# Stripped of its slash, / is the empty argument, which means "find the bundle
# yourself" - and checks one that was not asked for.
SUT_BUNDLE="/"
expect_red "the root directory is taken as given, not as no argument" \
  "App binary not found: //qunleashed" -- 2.72.4 "$ON_FLOOR"

# A relative bundle is the one under the current directory, whatever CDPATH
# the caller has: through it, cd would go to the decoy and print its path,
# which the guard would then take for the bundle's.
programs_bundle cdpath
mkdir -p "$TMP/cdpath-decoy/programs-cdpath"
SUT_BUNDLE="programs-cdpath"
cd "$TMP"
expect_green "a relative bundle is not looked up through CDPATH" \
  "Programs checked for their execute bit: lib/helper." \
  -- 2.72.4 "$ON_FLOOR" "CDPATH=$TMP/cdpath-decoy"
cd "$OLDPWD"

# Root reads everything, so this case means nothing there.
if ((EUID != 0)); then
  programs_bundle unreadable
  printf 'secret' >"$PROGRAMS/lib/locked"
  chmod 000 "$PROGRAMS/lib/locked"
  expect_red "a file that cannot be read is refused, not skipped, with why" \
    "Cannot read $PROGRAMS/lib/locked" "Permission denied" \
    -- 2.72.4 "$ON_FLOOR"

  programs_bundle unlistable
  elf "$PROGRAMS/lib/private/helper" 644
  chmod 000 "$PROGRAMS/lib/private"
  expect_red "a directory that cannot be listed is refused, not skipped" \
    "Could not list the files under" -- 2.72.4 "$ON_FLOOR"
  chmod 755 "$PROGRAMS/lib/private"
else
  printf '  skip  %s\n' "unreadable files and directories are refused (running as root)"
fi

SUT_BUNDLE="$BUNDLE"

# --- what is and is not a requirement ---------------------------------------

# A *defined* versioned symbol is the bundle's own export, not something it
# needs from the host. The on-floor fixture's `Base` line cannot prove this is
# filtered, because `Base` carries no version to misread.
expect_green "a defined symbol above the floor is not a requirement" \
  -- 2.72.4 "$ON_FLOOR$(defined GLIBC_2.38 _ZN9qunleashed)"

# The symbol name is the last field, so a mangled name carrying an
# uppercase-and-digits run must not be read as a version requirement.
expect_green "a mangled symbol name is not read as a version" \
  -- 2.72.4 "$ON_FLOOR$(undef GLIBC_2.35 _ZN4Dart12NATIVE_2_38Ev)"

# --- unruled families -------------------------------------------------------

# The default for a family nobody recorded is an error, not a warning. This job
# installs libcurl4-openssl-dev and sentry-native links libcurl, so this is
# reachable rather than hypothetical: OpenSSL 3.2 wanted on a machine with
# 3.0.2 is #280 again.
expect_red "an unrecorded family is refused, not warned about" \
  "no floor is recorded for OPENSSL" -- 2.72.4 "$ON_FLOOR$(undef OPENSSL_3.2.0 SSL_new)"

# A family carrying an underscore of its own must survive whole. The floor it
# is now checked against is what makes this provable: read as `OPENSSL` at
# version 4, the lookup misses, and the message would be the unruled-family one
# above instead of this.
expect_red "a family name with an underscore is not truncated" \
  "above the CURL_OPENSSL" \
  -- 2.72.4 "$ON_FLOOR$(undef CURL_OPENSSL_5 curl_easy_init)"

# And the one exemption still passes, and still says so.
expect_green "a family named as unruled passes and is reported" \
  "Not ruled on, by name: GCC_12.0.0" \
  -- 2.72.4 "$(undef GLIBC_2.35 memcpy)$(undef GCC_12.0.0 _Unwind_Resume)"

# --- both halves in one run -------------------------------------------------

# The failure counter exists so a build learns about the image *and* the
# symbols at once rather than over two runs.
expect_red "one run reports both halves" \
  "above the 2.72 floor" "needs GLIBC_2.38" \
  -- 2.80.0 "$ON_FLOOR$(undef GLIBC_2.38 strlcpy)"

# --- the guard cannot pass vacuously ----------------------------------------

# objdump output this parser does not understand looks exactly like a clean
# bundle. The failure that would have left #280 shipping green.
expect_red "unparseable objdump output is refused" \
  "not being parsed" -- 2.72.4 "no versioned symbols here at all"

BARE="$TMP/bare"
mkdir -p "$BARE"
: >"$BARE/qunleashed"
SUT_BUNDLE="$BARE"
expect_red "a bundle with no shared libraries is refused" \
  "Found no shared libraries" -- 2.72.4 "$ON_FLOOR"

SUT_BUNDLE="$TMP/nope"
expect_red "a bundle directory that does not exist is refused" \
  "Bundle directory not found" -- 2.72.4 "$ON_FLOOR"

MISSING_BIN="$TMP/nobinary"
mkdir -p "$MISSING_BIN/lib"
: >"$MISSING_BIN/lib/libflutter_linux_gtk.so"
SUT_BUNDLE="$MISSING_BIN"
expect_red "a bundle with no app binary is refused" \
  "App binary not found" -- 2.72.4 "$ON_FLOOR"

SUT_BUNDLE="$BUNDLE"

# --- the tools it needs -----------------------------------------------------

for tool in OBJDUMP PKG_CONFIG; do
  expect_red "a missing $tool is refused" "is required" \
    -- 2.72.4 "$ON_FLOOR" "$tool=$TMP/not-a-tool"
done

# --- the release path, which passes no bundle -------------------------------

ROOT="$TMP/root"
mkdir -p "$ROOT"
SUT_BUNDLE=""

root_run() {
  env -i PATH="$PATH" QU_REPO_ROOT="$ROOT" \
    OBJDUMP="$STUBS/objdump" PKG_CONFIG="$STUBS/pkg-config" \
    STUB_GLIB=2.72.4 STUB_SYMBOLS_DEFAULT="$ON_FLOOR" \
    bash "$SCRIPT" 2>&1
}

if out="$(root_run)"; then
  fail "no bundle at all is refused" "expected a refusal, got:"$'\n'"$out"
elif grep -qF "found 0" <<<"$out"; then
  pass "no bundle at all is refused"
else
  fail "no bundle at all is refused" "$out"
fi

# The only path auto-release.yml takes, so the program check has to be seen
# running on it, not merely the run staying green.
make_bundle "$ROOT/build/linux/x64/release/bundle"
elf "$ROOT/build/linux/x64/release/bundle/lib/helper" 755
expect_green "the bundle is found from the repository root" \
  "Programs checked for their execute bit: lib/helper." \
  -- 2.72.4 "$ON_FLOOR" "QU_REPO_ROOT=$ROOT"

chmod 644 "$ROOT/build/linux/x64/release/bundle/lib/helper"
expect_red "the release path refuses a program without its bit" \
  "::error::lib/helper is a program without its execute bit" \
  -- 2.72.4 "$ON_FLOOR" "QU_REPO_ROOT=$ROOT"

make_bundle "$ROOT/build/linux/arm64/release/bundle"
if out="$(root_run)"; then
  fail "two bundles are refused rather than one picked" "expected a refusal, got:"$'\n'"$out"
elif grep -qF "found 2" <<<"$out"; then
  pass "two bundles are refused rather than one picked"
else
  fail "two bundles are refused rather than one picked" "$out"
fi

SUT_BUNDLE="$BUNDLE"

# --- --check-environment ----------------------------------------------------

# The mode that runs before the build. It must not need a bundle, which is the
# whole reason it exists, and it must still refuse a too-new image.
env_run() {
  env -i PATH="$PATH" QU_REPO_ROOT="$TMP/empty" \
    OBJDUMP="$STUBS/objdump" PKG_CONFIG="$STUBS/pkg-config" \
    STUB_GLIB="$1" \
    bash "$SCRIPT" --check-environment 2>&1
}

if out="$(env_run 2.72.4)"; then
  pass "--check-environment passes with no bundle on disk"
else
  fail "--check-environment passes with no bundle on disk" "$out"
fi

if out="$(env_run 2.80.0)"; then
  fail "--check-environment refuses a too-new image" "expected a refusal, got:"$'\n'"$out"
elif grep -qF "above the 2.72 floor" <<<"$out"; then
  pass "--check-environment refuses a too-new image"
else
  fail "--check-environment refuses a too-new image" "$out"
fi

# It must not read the bundle: the stub would fail on every image if it did.
if out="$(env -i PATH="$PATH" QU_REPO_ROOT="$TMP/empty" \
  OBJDUMP="$TMP/not-a-tool" PKG_CONFIG="$STUBS/pkg-config" STUB_GLIB=2.72.4 \
  bash "$SCRIPT" --check-environment 2>&1)"; then
  pass "--check-environment does not need objdump"
else
  fail "--check-environment does not need objdump" "$out"
fi

# --- --check-runner ---------------------------------------------------------

# The pin is the fix, and this is the only thing that sees it on a pull
# request. The fixtures are workflow fragments rather than the real file, so the
# cases say what shape is being judged.
runner_workflow() {
  local path="$TMP/wf-$2.yml"
  {
    echo "jobs:"
    echo "  build-android:"
    echo "    runs-on: ubuntu-latest"
    echo "  $1:"
    echo "    name: Build Linux release"
    echo "    runs-on: $3"
    echo "  build-windows:"
    echo "    runs-on: windows-latest"
  } >"$path"
  echo "$path"
}

runner_run() {
  env -i PATH="$PATH" bash "$SCRIPT" --check-runner "$1" 2>&1
}

if out="$(runner_run "$(runner_workflow build-linux pinned ubuntu-22.04)")"; then
  pass "a pinned Ubuntu image is accepted"
else
  fail "a pinned Ubuntu image is accepted" "$out"
fi

if out="$(runner_run "$(runner_workflow build-linux floating ubuntu-latest)")"; then
  fail "ubuntu-latest is refused" "expected a refusal, got:"$'\n'"$out"
elif grep -qF "not a numbered Ubuntu image" <<<"$out"; then
  pass "ubuntu-latest is refused"
else
  fail "ubuntu-latest is refused" "$out"
fi

# A job renamed out from under the guard must be an error, not a pass - a
# missing job otherwise reads as a satisfied one.
if out="$(runner_run "$(runner_workflow build-penguin renamed ubuntu-22.04)")"; then
  fail "the job going missing is refused" "expected a refusal, got:"$'\n'"$out"
elif grep -qF "No runs-on found" <<<"$out"; then
  pass "the job going missing is refused"
else
  fail "the job going missing is refused" "$out"
fi

# Writes stdin to a fixture workflow and prints its path.
fixture() {
  cat >"$TMP/wf-$1.yml"
  echo "$TMP/wf-$1.yml"
}

# Passes when the guard accepts the workflow at $2, saying $3 if one is given.
expect_accepted() {
  local out
  if out="$(runner_run "$2")" && grep -qF "${3:-}" <<<"$out"; then
    pass "$1"
  else
    fail "$1" "$out"
  fi
}

# Passes when the guard refuses the workflow at $2 with a message holding $3.
expect_refused() {
  local out
  if out="$(runner_run "$2")"; then
    fail "$1" "expected a refusal, got:"$'\n'"$out"
  elif grep -qF "$3" <<<"$out"; then
    pass "$1"
  else
    fail "$1" "$out"
  fi
}

expect_accepted "a pinned arm64 Ubuntu image is accepted" \
  "$(runner_workflow build-linux arm-pinned ubuntu-22.04-arm)"

# `-arm` is the only suffix. GitHub has no `-arm64` image, so a job asking for
# one waits for a runner that never comes. actionlint flags that label too; this
# pins that `--check-runner` is not the looser of the two.
expect_refused "a suffix other than -arm is refused" \
  "$(runner_workflow build-linux arm64-typo ubuntu-22.04-arm64)" \
  "not a numbered Ubuntu image"

# A matrix job: `runs-on` names a matrix key, and the images are that key's
# values, one per leg. The legs are written in both shapes the reader takes.
# Another job's `runner:` must not be read as one of this job's legs, and a
# comment is not part of the value.
matrix_workflow() {
  fixture "matrix-$1" <<YML
jobs:
  build-linux:
    strategy:
      matrix:
        include:
          - arch: x64
            runner: $2
          - runner: $3
            arch: arm64
    runs-on: \${{ matrix.runner }}  # one image per leg
    steps:
      - run: true
  build-windows:
    strategy:
      matrix:
        runner: [windows-latest]
    runs-on: \${{ matrix.runner }}
YML
}

expect_accepted "a matrix of pinned images is accepted, and both legs are read" \
  "$(matrix_workflow both ubuntu-22.04 ubuntu-22.04-arm)" \
  "pinned to ubuntu-22.04 ubuntu-22.04-arm."

# The second leg is the one written `- runner:`, so a reader that took only
# `runner:` lines would never see it and would pass.
expect_refused "a matrix leg on a floating label is refused" \
  "$(matrix_workflow floating-leg ubuntu-22.04 ubuntu-latest)" \
  "runs on 'ubuntu-latest', which is not a numbered Ubuntu image"

expect_refused "matrix legs on different releases are refused" \
  "$(matrix_workflow split-floor ubuntu-22.04 ubuntu-24.04-arm)" \
  "on both Ubuntu 22.04 and 24.04"

# None of the shapes below may read as pinned. Some are YAML this reader does
# not parse, and some put a decoy where a looser reader would look. A leg it
# skipped or misread would run on an image it never checked.

# A matrix built at run time. Two `runner:` lines are there to be misread: a
# step's input in this job, and the next job's matrix, under a key that a
# letters-only end-of-job rule would read as part of this one.
expect_refused "a matrix with no readable images is refused" "$(fixture unreadable <<'YML'
jobs:
  build-linux:
    strategy:
      matrix: ${{ fromJSON(needs.plan.outputs.legs) }}
    runs-on: ${{ matrix.runner }}
    steps:
      - uses: some/action@v1
        with:
          runner: ubuntu-22.04
  _lint:
    strategy:
      matrix:
        runner: ubuntu-22.04
    runs-on: ${{ matrix.runner }}
YML
)" "no 'runner:' value was found"

expect_refused "a matrix leg in flow style is refused" "$(fixture flow-leg <<'YML'
jobs:
  build-linux:
    strategy:
      matrix:
        include:
          - arch: x64
            runner: ubuntu-22.04
          - { arch: arm64, runner: ubuntu-latest }
    runs-on: ${{ matrix.runner }}
YML
)" "flow style"

expect_refused "a matrix leg with no image of its own is refused" "$(fixture no-image <<'YML'
jobs:
  build-linux:
    strategy:
      matrix:
        include:
          - arch: x64
            runner: ubuntu-22.04
          - arch: arm64
    runs-on: ${{ matrix.runner }}
YML
)" "has 2 legs and 1 'runner:' values"

# An empty value is no image either, and is counted as missing rather than
# reported as a floating label.
expect_refused "a matrix leg with an empty image is refused" "$(fixture empty-image <<'YML'
jobs:
  build-linux:
    strategy:
      matrix:
        include:
          - arch: x64
            runner: ubuntu-22.04
          - arch: arm64
            runner:
    runs-on: ${{ matrix.runner }}
YML
)" "has 2 legs and 1 'runner:' values"

# `${{ matrix.runner }}-arm64` asks for `ubuntu-22.04-arm64`, the label the
# typo case above refuses, so a reader that matched the expression's start and
# took the matrix's images would pass it.
expect_refused "text after the matrix expression is refused" "$(fixture trailing <<'YML'
jobs:
  build-linux:
    strategy:
      matrix:
        include:
          - runner: ubuntu-22.04
    runs-on: ${{ matrix.runner }}-arm64
YML
)" "runs on '\${{ matrix.runner }}-arm64', which this check cannot read"

# A step's script that prints a matrix, above the job's real one.
expect_refused "only the job's own matrix is read" "$(fixture script-matrix <<'YML'
jobs:
  build-linux:
    steps:
      - run: |
          cat <<EOF
          matrix:
            runner: ubuntu-22.04
          EOF
    strategy:
      matrix:
        include:
          - runner: ubuntu-latest
    runs-on: ${{ matrix.runner }}
YML
)" "runs on 'ubuntu-latest'"

# A step's input named `runs-on`, ahead of the job's own.
expect_refused "only the job's own runs-on is read" "$(fixture step-runs-on <<'YML'
jobs:
  build-linux:
    steps:
      - uses: some/action@v1
        with:
          runs-on: ubuntu-22.04
    runs-on: ubuntu-latest
YML
)" "runs on 'ubuntu-latest'"

if out="$(runner_run "$TMP/no-such-workflow.yml")"; then
  fail "a missing workflow file is refused" "expected a refusal, got:"$'\n'"$out"
elif grep -qF "Workflow not found" <<<"$out"; then
  pass "a missing workflow file is refused"
else
  fail "a missing workflow file is refused" "$out"
fi

# And the real file, so the repository's own pin is asserted here and not only
# in a fixture.
if out="$(env -i PATH="$PATH" QU_REPO_ROOT="$REPO_ROOT" \
  bash "$SCRIPT" --check-runner 2>&1)"; then
  pass "this repository's Linux job is pinned"
else
  fail "this repository's Linux job is pinned" "$out"
fi

# --- --check-debug-info: what Sentry gets ----------------------------------

# build/linux.sh's checks on the bundle the Sentry step reads, moved here so
# that something runs them before a release does (#340).
#
# A repository whose native.dart opens three libraries, so the names in each
# refusal are this suite's own rather than a copy of the real list.
FFI_ROOT="$TMP/ffi-root"
mkdir -p "$FFI_ROOT/lib/services"
cat >"$FFI_ROOT/lib/services/native.dart" <<'EOF'
DynamicLibrary openNativeLibrary(String base) => DynamicLibrary.open(base);

final alpha = openNativeLibrary('alpha');
final beta = openNativeLibrary('beta');
final gamma = openNativeLibrary('gamma');
EOF

# The sections of an image built with -g, and of one built without.
DWARF=".text .dynsym .debug_info"
NO_DWARF=".text .dynsym"

# A bundle with the three libraries beside libapp.so, which carries no DWARF
# in a real one and is not asked to.
ffi_bundle() {
  make_bundle "$1"
  elf "$1/lib/libapp.so" 644
  local name
  for name in alpha beta gamma; do
    elf "$1/lib/lib$name.so" 644
  done
}

FFI_BUNDLE="$TMP/ffi-bundle"
ffi_bundle "$FFI_BUNDLE"
SUT_MODE=--check-debug-info
SUT_BUNDLE="$FFI_BUNDLE"
SUT_ENV=("QU_REPO_ROOT=$FFI_ROOT" "STUB_SECTIONS_DEFAULT=$DWARF")

# Four images, the app and the three libraries, and not the two that are not
# built here.
expect_green "the app and every library native.dart opens carry DWARF" \
  "4 image(s) carry DWARF" "lib/libgamma.so" "!libapp.so" \
  -- "" "" "STUB_SECTIONS_libapp_so=$NO_DWARF" \
  "STUB_SECTIONS_libflutter_linux_gtk_so=$NO_DWARF"

# objdump failing is not an answer. Read as "no section" it is a wrong
# message here, and in --check-stripped below a clean bill for a file nobody
# read.
expect_red "objdump failing is refused, not read as no DWARF" \
  "could not read $FFI_BUNDLE/lib/libbeta.so" "!No .debug_info" \
  -- "" "" "STUB_FAIL_libbeta_so=1"

# #310: a toolchain that wrote no DWARF, the app the only image to keep any.
# Each library is named, and the reader is sent to -g, not to the install.
expect_red "with DWARF in the app alone, each library is named, and -g" \
  "No .debug_info" "information block in linux/CMakeLists.txt. (#310)" \
  "  lib/libalpha.so" "  lib/libbeta.so" "  lib/libgamma.so" \
  "!  qunleashed" "!missing from" \
  -- "" "" "STUB_SECTIONS_DEFAULT=$NO_DWARF" "STUB_SECTIONS_qunleashed=$DWARF"

# The app is read like the libraries, not taken as given.
expect_red "the app without DWARF is named, not only the libraries" \
  "No .debug_info" "  qunleashed" "!  lib/libalpha.so" \
  -- "" "" "STUB_SECTIONS_qunleashed=$NO_DWARF"

# #338: the libraries never reached the bundle. Not "no .debug_info", which
# is what the first version of this guard said, sending its reader to look for
# a strip.
NO_FFI="$TMP/no-ffi-bundle"
make_bundle "$NO_FFI"
SUT_BUNDLE="$NO_FFI"
expect_red "libraries missing from the bundle are named, and the install loop" \
  "missing from $NO_FFI" \
  "loop over the" "lib/modules/cpp targets in linux/CMakeLists.txt" \
  "  lib/libalpha.so" "  lib/libbeta.so" "  lib/libgamma.so" "!No .debug_info" \
  -- "" ""

# The real native.dart, so that a call there this guard cannot read fails on
# its pull request: refused for the libraries this bundle lacks, not for that.
expect_red "the real native.dart is read" \
  "missing from" "!Does openNativeLibrary still read" \
  -- "" "" "QU_REPO_ROOT=$REPO_ROOT"

MIXED="$TMP/mixed-bundle"
ffi_bundle "$MIXED"
printf 'not a library' >"$MIXED/lib/libbeta.so"
SUT_BUNDLE="$MIXED"
expect_red "a library that is not an ELF image is told apart" \
  "not ELF images" "  lib/libbeta.so" "!missing from" "!No .debug_info" \
  -- "" ""
rm "$MIXED/lib/libalpha.so"
# All three in one run, since each sends its reader somewhere else.
expect_red "each kind of fault is reported in one run" \
  "missing from" "not ELF images" "No .debug_info" "  lib/libgamma.so" \
  -- "" "" "STUB_SECTIONS_libgamma_so=$NO_DWARF"

SUT_BUNDLE="$FFI_BUNDLE"
ODD_ROOT="$TMP/odd-root"
mkdir -p "$ODD_ROOT/lib/services"
cat >"$ODD_ROOT/lib/services/native.dart" <<'EOF'
DynamicLibrary openNativeLibrary(String base) => DynamicLibrary.open(base);

final alpha = openNativeLibrary('alpha');
final beta = openNativeLibrary(betaName);
EOF
expect_red "a call the pattern cannot read is refused, not skipped" \
  "Found 1 native libraries" "and 2 calls" -- "" "" "QU_REPO_ROOT=$ODD_ROOT"
expect_red "a repository with no native.dart is refused" \
  "native.dart not found" -- "" "" "QU_REPO_ROOT=$TMP/empty"

ffi_bundle "$FFI_ROOT/build/linux/x64/release/bundle"
SUT_BUNDLE=""
expect_green "--check-debug-info finds the bundle from the repository root" \
  "4 image(s) carry DWARF" -- "" ""

# --- --list-elf and --check-stripped: the strip -----------------------------

# What build/linux.sh strips is what --list-elf prints, so it has to print
# every ELF image and nothing else. A data file does not start with the magic.
STAGED="$TMP/staged"
make_bundle "$STAGED"
mkdir -p "$STAGED/data"
printf 'icu data' >"$STAGED/data/icudtl.dat"
# Stdout alone, and its status: build/linux.sh strips what it reads from there,
# under `set -e`.
expected="$(printf '%s\n' "$STAGED/lib/libflutter_linux_gtk.so" \
  "$STAGED/lib/libjni.so" "$STAGED/lib/libsentry.so" "$STAGED/qunleashed")"
if ! listed="$(env -i PATH="$PATH" bash "$SCRIPT" --list-elf "$STAGED" 2>"$TMP/list-elf.err")"; then
  fail "--list-elf prints every ELF image and nothing else" \
    "exited non-zero:"$'\n'"$(cat "$TMP/list-elf.err")"
elif [[ "$listed" == "$expected" ]]; then
  pass "--list-elf prints every ELF image and nothing else"
else
  fail "--list-elf prints every ELF image and nothing else" \
    "expected:"$'\n'"$expected"$'\n'"got:"$'\n'"$listed"
fi
if out="$(env -i PATH="$PATH" bash "$SCRIPT" --list-elf "$STAGED/data" 2>&1)"; then
  fail "--list-elf refuses a directory with no ELF image" "$out"
elif says "$out" "Found no ELF images"; then
  pass "--list-elf refuses a directory with no ELF image"
else
  fail "--list-elf refuses a directory with no ELF image" "$out"
fi

SUT_MODE=--check-stripped
SUT_BUNDLE="$STAGED"
SUT_ENV=("STUB_SECTIONS_DEFAULT=$NO_DWARF")
expect_green "a stripped copy is accepted" "4 ELF image(s) stripped" -- "" ""

expect_red "debug information left by the strip is refused, and named" \
  "survived the strip" "  lib/libjni.so" "!  lib/libsentry.so" \
  -- "" "" "STUB_SECTIONS_libjni_so=$DWARF"

expect_red "debug information left in the app is refused, and named" \
  "survived the strip" "  qunleashed" "!  lib/libjni.so" \
  -- "" "" "STUB_SECTIONS_qunleashed=$DWARF"

expect_red "an image the strip took .dynsym from is refused" \
  "dynamic symbol table" "  lib/libsentry.so" "!  lib/libjni.so" \
  -- "" "" "STUB_SECTIONS_libsentry_so=.text"

# The direction that ships: objdump failing read as "no .debug_info" is a
# clean bill for a file nobody read.
expect_red "objdump failing on the stripped copy is refused, not read as clean" \
  "could not read $STAGED/lib/libjni.so" -- "" "" "STUB_FAIL_libjni_so=1"

# The first line of `objdump -h` is the file's path. Matched anywhere in the
# output, a directory named like a section would read as a leak, or stand in
# for the section itself.
NAMED="$TMP/stage.debug_info.dynsym"
make_bundle "$NAMED"
SUT_BUNDLE="$NAMED"
expect_green "a path holding .debug_info is not a leak" \
  "4 ELF image(s) stripped" -- "" ""
expect_red "a path holding .dynsym does not stand in for the section" \
  "dynamic symbol table" -- "" "" "STUB_SECTIONS_DEFAULT=.text"

# Against a rewrite of the staging: a directory of the wrong shape would be
# swept, found clean, and reported green.
RESHAPED="$TMP/reshaped"
make_bundle "$RESHAPED/bundle"
SUT_BUNDLE="$RESHAPED"
expect_red "a staged copy with no app at its root is refused" \
  "has no qunleashed at its root" -- "" ""
APP_ONLY="$TMP/app-only"
elf "$APP_ONLY/qunleashed" 755
SUT_BUNDLE="$APP_ONLY"
expect_red "a staged copy with the app alone is refused" \
  "has 1 ELF image(s)" -- "" ""

SUT_MODE=""
SUT_BUNDLE="$BUNDLE"
SUT_ENV=()

# --- build/linux.sh hands its checks here -----------------------------------

# The cases in the two sections above are worth nothing once build/linux.sh
# stops calling these modes, or stops stopping when one refuses, and that
# script gets past its build only at a release. Its code, not its comments,
# with continued lines joined.
linux_sh="$(grep -v '^[[:space:]]*#' "$REPO_ROOT/.github/scripts/build/linux.sh" |
  awk 'sub(/\\$/, "") { line = line $0; next } { print line $0; line = "" }')"

# Whole lines, so that `|| true` after one cannot pass, and in order: the
# bundle before the strip, which is the check that fails first, and again
# after it, which is the one a strip in place would fail.
calls="$(grep -F '"$ABI_CHECK" --' <<<"$linux_sh" | sed 's/^[[:space:]]*//' || true)"
# shellcheck disable=SC2016 # the script's own text, not this one's variables
expected='"$ABI_CHECK" --check-debug-info "$BUILD_DIR"
listed="$("$ABI_CHECK" --list-elf "$STAGE_DIR")"
"$ABI_CHECK" --check-stripped "$STAGE_DIR"
"$ABI_CHECK" --check-debug-info "$BUILD_DIR"'
if [[ "$calls" == "$expected" ]]; then
  pass "build/linux.sh checks the bundle, strips a copy, checks both"
else
  fail "build/linux.sh checks the bundle, strips a copy, checks both" \
    "expected:"$'\n'"$expected"$'\n'"got:"$'\n'"$calls"
fi

# Each call above stops the build only under `set -e`.
if grep -qE '^set -[A-Za-z]*e' <<<"$linux_sh"; then
  pass "build/linux.sh stops when a check refuses"
else
  fail "build/linux.sh stops when a check refuses" "no 'set -e' in it"
fi

# --check-stripped vouches for the copy, so the copy is what gets packaged.
# shellcheck disable=SC2016 # the script's own text, not this one's variables
if grep -F 'build/linux_package.sh"' <<<"$linux_sh" | grep -qF '"$STAGE_DIR" "$VERSION_NAME"'; then
  pass "build/linux.sh packages the copy it checked"
else
  fail "build/linux.sh packages the copy it checked" \
    "$(grep -F 'build/linux_package.sh"' <<<"$linux_sh" || echo "no call to linux_package.sh")"
fi

# --- --print-floor, and the README that quotes it ---------------------------

if ! FLOOR_OUT="$(bash "$SCRIPT" --print-floor 2>&1)"; then
  fail "--print-floor exits zero" "$FLOOR_OUT"
  FLOOR_OUT=""
fi

floor_of() { awk -v f="$1" '$1 == f { print $2 }' <<<"$FLOOR_OUT"; }

# One on the last component: the smallest step above a floor.
bump() {
  local head="${1%.*}" last="${1##*.}"
  if [[ "$head" == "$1" ]]; then
    echo $((last + 1))
  else
    echo "$head.$((last + 1))"
  fi
}

missing=()
for expected in glib-2.0 GLIBC GLIBCXX CXXABI CURL_OPENSSL; do
  [[ -n "$(floor_of "$expected")" ]] || missing+=("$expected")
done
if ((${#missing[@]} == 0)); then
  pass "--print-floor states every floor enforced"
else
  fail "--print-floor states every floor enforced" "missing: ${missing[*]}"
fi

printed_glib="$(floor_of glib-2.0)"
if [[ -n "$printed_glib" ]]; then
  expect_green "the printed GLib floor is itself accepted" -- "$printed_glib" "$ON_FLOOR"
  expect_red "one above the printed GLib floor is refused" \
    "above the $printed_glib floor" -- "$(bump "$printed_glib")" "$ON_FLOOR"
fi

for family in GLIBC GLIBCXX CXXABI CURL_OPENSSL; do
  printed="$(floor_of "$family")"
  [[ -n "$printed" ]] || continue
  expect_green "the printed $family floor is itself accepted" \
    -- 2.72.4 "$(undef "${family}_${printed}")$(undef GLIBC_2.2.5 printf)"
  over="${family}_$(bump "$printed")"
  expect_red "one above the printed $family floor is refused" \
    "needs $over" -- 2.72.4 "$ON_FLOOR$(undef "$over")"
done

# README.md promises these numbers to users, and docs/releasing.md used to say
# in prose that nothing checked the promise against the guard. This is that
# check: the floor may be raised, but not without moving the table.
README="$REPO_ROOT/README.md"
if [[ -z "$FLOOR_OUT" ]]; then
  : # already reported above
elif [[ ! -f "$README" ]]; then
  fail "README.md quotes the enforced floor" "not found: $README"
else
  linux_row="$(grep -F '| Linux |' "$README" || true)"
  if [[ -z "$linux_row" ]]; then
    fail "README.md quotes the enforced floor" \
      "no '| Linux |' row in the supported-systems table"
  else
    unquoted=()
    for pair in "glib-2.0:GLib" "GLIBC:glibc"; do
      number="$(floor_of "${pair%%:*}")"
      grep -qF "${pair##*:} $number" <<<"$linux_row" || unquoted+=("${pair##*:} $number")
    done
    if ((${#unquoted[@]} == 0)); then
      pass "README.md quotes the enforced floor"
    else
      fail "README.md quotes the enforced floor" \
        "the Linux row does not say: ${unquoted[*]}"$'\n'"row: $linux_row"
    fi
  fi
fi

if out="$(bash "$SCRIPT" --nonsense 2>&1)"; then
  fail "an unknown option is refused" "expected a refusal, got:"$'\n'"$out"
elif grep -qF "Usage:" <<<"$out"; then
  pass "an unknown option is refused"
else
  fail "an unknown option is refused" "$out"
fi

echo
if ((failures > 0)); then
  echo "::error::check_linux_abi.sh: $failures case(s) failed."
  exit 1
fi
echo "All checks passed."
