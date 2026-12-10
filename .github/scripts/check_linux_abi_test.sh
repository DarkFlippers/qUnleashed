#!/usr/bin/env bash
# Covers check_linux_abi.sh. Two of its three modes run only in
# auto-release.yml's Linux job, which only ever builds on a push or a dispatch -
# so their logic would otherwise be first exercised on the run that matters.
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
# STUB_SYMBOLS_<sanitised basename> wins over STUB_SYMBOLS_DEFAULT, and
# STUB_FAIL_<sanitised basename> makes objdump fail for that one file.
#
# The argument check holds the guard to `objdump -T <image>`: without it
# nothing says the guard passes -T, or passes a file at all.
cat >"$STUBS/objdump" <<'EOF'
#!/usr/bin/env bash
if [[ "$1" != "-T" || $# -ne 2 ]]; then
  echo "objdump stub: expected -T <image>, got: $*" >&2
  exit 2
fi
name="${2##*/}"
key="${name//[^A-Za-z0-9]/_}"
fail="STUB_FAIL_$key"
if [[ -n "${!fail-}" ]]; then
  echo "objdump: $2: file format not recognized" >&2
  exit 1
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
# root, libraries under lib/, and sentry's crash handler beside them - which
# the guard requires by name, so every bundle here carries a working one.
make_bundle() {
  elf "$1/qunleashed" 755
  elf "$1/lib/libflutter_linux_gtk.so" 644
  elf "$1/lib/libjni.so" 644
  elf "$1/lib/crashpad_handler" 755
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
# runner functions: the script to run, and the bundle argument ("" means pass
# none, which is the release path).
SUT="$SCRIPT"
SUT_BUNDLE="$BUNDLE"

# run <glib> <symbols> [VAR=VALUE ...] - trailing assignments reach the stub,
# and `env` applies them in order so one can override a default above.
run() {
  local glib="$1" symbols="$2"
  shift 2
  env -i PATH="$PATH" QU_REPO_ROOT="$REPO_ROOT" \
    OBJDUMP="$STUBS/objdump" PKG_CONFIG="$STUBS/pkg-config" \
    STUB_GLIB="$glib" STUB_SYMBOLS_DEFAULT="$symbols" "$@" \
    bash "$SUT" ${SUT_BUNDLE:+"$SUT_BUNDLE"} 2>&1
}

# expect_green <name> [needle...] -- <glib> <symbols> [VAR=VALUE ...]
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
    if ! grep -qF "$needle" <<<"$out"; then
      fail "$name" "passed, but did not say '$needle':"$'\n'"$out"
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
    if ! grep -qF "$needle" <<<"$out"; then
      fail "$name" "refused, but not for '$needle':"$'\n'"$out"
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

# sentry_flutter's crashpad_handler, in the place the real bundle has it, which
# shipped without its execute bit (#625). Each scenario gets a fresh bundle, so
# that what one leaves behind cannot be what makes the next pass; the cases
# inside one share it on purpose.
#
# The other half - that a library or the app binary is not taken for a program
# - is held by make_bundle: it writes both as ELF images, the app binary with
# its execute bit and the libraries without one. (A plugin's library ships
# 0755 since install(PROGRAMS); only the fixture's mode makes this tell.) A
# guard that took a library for a program would refuse it in
# every green case above; one that took the app binary would name it in the
# summaries below.
programs_bundle() {
  PROGRAMS="$TMP/programs-$1"
  make_bundle "$PROGRAMS"
  SUT_BUNDLE="$PROGRAMS"
}

programs_bundle no-bit
chmod 644 "$PROGRAMS/lib/crashpad_handler"
expect_red "a program without its execute bit is refused, and names it" \
  "lib/crashpad_handler is a program without its execute bit" \
  -- 2.72.4 "$ON_FLOOR"
expect_red "a program without its bit does not hide a too-new symbol" \
  "lib/crashpad_handler is a program without its execute bit" \
  "needs GLIBC_2.38" -- 2.72.4 "$ON_FLOOR$(undef GLIBC_2.38 strlcpy)"

# Not merely "not refused", which a guard that never saw the program would
# also manage: the summary can only name the handler if it was read.
programs_bundle read
expect_green "a program with its execute bit is accepted, and is read" \
  "Programs checked for their execute bit: lib/crashpad_handler." \
  "CURL_OPENSSL via lib/crashpad_handler" \
  -- 2.72.4 "$(undef GLIBC_2.35 memcpy)" \
  "STUB_SYMBOLS_crashpad_handler=$(undef CURL_OPENSSL_4 curl_easy_init)"

# Read for the floor like a library, so it is named when it is the only image
# asking for too much.
expect_red "a too-new symbol in a program only is refused, and names it" \
  "lib/crashpad_handler needs GLIBC_2.38" -- 2.72.4 "$ON_FLOOR" \
  "STUB_SYMBOLS_crashpad_handler=$ON_FLOOR$(undef GLIBC_2.38 strlcpy)"

expect_red "objdump failing on a program is refused, and names it" \
  "could not read $PROGRAMS/lib/crashpad_handler" -- 2.72.4 "$ON_FLOOR" \
  "STUB_FAIL_crashpad_handler=1"

# The handler sorts first; the one without its bit comes after it.
programs_bundle every
elf "$PROGRAMS/lib/zz_helper" 644
expect_red "every program is checked for its bit, not only the first" \
  "lib/zz_helper is a program without its execute bit" -- 2.72.4 "$ON_FLOOR"
# And the summary names what was found, not what was expected.
chmod 755 "$PROGRAMS/lib/zz_helper"
expect_green "the summary names every program it checked" \
  "Programs checked for their execute bit: lib/crashpad_handler lib/zz_helper." \
  -- 2.72.4 "$ON_FLOOR"

# The mode, not whether the user running the guard may execute it: CI runs it
# as the files' owner, and root may execute anything with any bit set. Neither
# is the user who starts an installed app.
programs_bundle owner-only
chmod 744 "$PROGRAMS/lib/crashpad_handler"
expect_red "a program only its owner may run is refused" \
  "lib/crashpad_handler is a program without its execute bit for" \
  "everyone (mode 744)" \
  -- 2.72.4 "$ON_FLOOR"

# Each bit on its own: a mode short of exactly one is what tells "all three"
# from any two - 750, a copy under umask 027, is the realistic one.
for mode in 655 745 750; do
  programs_bundle "missing-one-$mode"
  chmod "$mode" "$PROGRAMS/lib/crashpad_handler"
  expect_red "a program missing one execute bit ($mode) is refused" \
    "everyone (mode $mode)" -- 2.72.4 "$ON_FLOOR"
done

# A link ships as a link. One out of the bundle is missing on the user's
# machine however good its target is here, so a good target is the test; one
# inside it is refused as well, as the bundle needs none.
programs_bundle link-out
elf "$TMP/outside-handler" 755
mkdir -p "$PROGRAMS/bin"
ln -s "$TMP/outside-handler" "$PROGRAMS/bin/crashpad_handler"
expect_red "a link out of the bundle is refused, however good its target" \
  "::error::bin/crashpad_handler is a link" -- 2.72.4 "$ON_FLOOR"

programs_bundle link-in
mkdir -p "$PROGRAMS/bin"
ln -s ../lib/crashpad_handler "$PROGRAMS/bin/crashpad_handler"
expect_red "a link inside the bundle is refused too, and hides no other fault" \
  "::error::bin/crashpad_handler is a link" "needs GLIBC_2.38" \
  -- 2.72.4 "$ON_FLOOR$(undef GLIBC_2.38 strlcpy)"

# Every kind of link, so that none is first taken for something else: the app
# binary, set aside from the programs; one named like a library, which would
# go to objdump; one to a directory, which would be walked; and one to
# nothing, which would fail to open and stop the run.
programs_bundle app-link
elf "$TMP/outside-app" 755
rm "$PROGRAMS/qunleashed"
ln -s "$TMP/outside-app" "$PROGRAMS/qunleashed"
expect_red "the app binary as a link is refused too" \
  "::error::qunleashed is a link" -- 2.72.4 "$ON_FLOOR"

programs_bundle lib-link
elf "$TMP/outside-lib.so" 644
ln -s "$TMP/outside-lib.so" "$PROGRAMS/lib/libplugin.so"
expect_red "a link named like a library is refused, not read as one" \
  "::error::lib/libplugin.so is a link" -- 2.72.4 "$ON_FLOOR"

programs_bundle dir-link
elf "$TMP/outside-dir/helper" 755
ln -s "$TMP/outside-dir" "$PROGRAMS/lib/extra"
expect_red "a link to a directory is refused, not walked" \
  "::error::lib/extra is a link" -- 2.72.4 "$ON_FLOOR"

programs_bundle link-dangling
mkdir -p "$PROGRAMS/bin"
ln -s "$TMP/nowhere" "$PROGRAMS/bin/crashpad_handler"
expect_red "a dangling link is refused, and hides no other fault" \
  "::error::bin/crashpad_handler is a link" "needs GLIBC_2.38" \
  -- 2.72.4 "$ON_FLOOR$(undef GLIBC_2.38 strlcpy)"

# sentry looks for its handler beside the app and in bin/ as well as in lib/,
# so a program in either is the same program.
programs_bundle bin
elf "$PROGRAMS/bin/crashpad_handler" 644
expect_red "a program in bin/ is checked too" \
  "bin/crashpad_handler is a program without its execute bit" \
  -- 2.72.4 "$ON_FLOOR"

# The error prefix is what tells this one from lib/'s message.
programs_bundle beside
elf "$PROGRAMS/crashpad_handler" 644
expect_red "a program beside the app is checked too" \
  "::error::crashpad_handler is a program without its execute bit" \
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
  "Programs checked for their execute bit: lib/crashpad_handler." \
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
programs_bundle so-inside
elf "$PROGRAMS/lib/crashpad_handler.sock-helper" 644
expect_red "a program with .so inside its name is still a program" \
  "lib/crashpad_handler.sock-helper is a program without its execute bit" \
  -- 2.72.4 "$ON_FLOOR"
programs_bundle so-suffix
elf "$PROGRAMS/lib/helper_also" 644
expect_red "a program whose name merely ends in so is still a program" \
  "lib/helper_also is a program without its execute bit" \
  -- 2.72.4 "$ON_FLOOR"

# Required by name, or a bundle with no program at all checks nothing and
# passes.
programs_bundle missing
rm "$PROGRAMS/lib/crashpad_handler"
expect_red "a bundle without the crash handler is refused" \
  "lib/crashpad_handler is not in the bundle as an ELF program" \
  -- 2.72.4 "$ON_FLOOR"
expect_red "a missing crash handler does not hide a too-new symbol" \
  "lib/crashpad_handler is not in the bundle as an ELF program" \
  "needs GLIBC_2.38" -- 2.72.4 "$ON_FLOOR$(undef GLIBC_2.38 strlcpy)"

# By path, not by name, and not by any program at all: a handler somewhere
# else means the layout moved, and EXPECTED_PROGRAMS has to move with it.
programs_bundle moved
mkdir -p "$PROGRAMS/bin"
mv "$PROGRAMS/lib/crashpad_handler" "$PROGRAMS/bin/crashpad_handler"
expect_red "another program does not stand in for the crash handler" \
  "lib/crashpad_handler is not in the bundle as an ELF program" \
  -- 2.72.4 "$ON_FLOOR"

programs_bundle not-elf
printf 'not a program' >"$PROGRAMS/lib/crashpad_handler"
chmod 755 "$PROGRAMS/lib/crashpad_handler"
expect_red "a crash handler that is not an ELF image is refused" \
  "lib/crashpad_handler is not in the bundle as an ELF program" \
  -- 2.72.4 "$ON_FLOOR"

# Tab completion adds a trailing slash, and a bundle can be reached through a
# link. Taken as given, a slash breaks the guard's comparison of what find
# prints with "$bundle/...", so the handler goes unmatched and the summary
# carries absolute paths; a link is listed as itself rather than walked,
# so the bundle is refused as a link with no libraries. Hence green runs, and
# the message from its first character.
programs_bundle slash
for given in "$PROGRAMS/" "$PROGRAMS//"; do
  SUT_BUNDLE="$given"
  expect_green "a good bundle given as ${given#"$TMP"/} is accepted" \
    "Programs checked for their execute bit: lib/crashpad_handler." \
    -- 2.72.4 "$ON_FLOOR"
done
ln -s "$PROGRAMS" "$TMP/linked-bundle"
SUT_BUNDLE="$TMP/linked-bundle"
expect_green "a bundle given through a link is walked, not skipped as a link" \
  "Programs checked for their execute bit: lib/crashpad_handler." \
  -- 2.72.4 "$ON_FLOOR"
chmod 644 "$PROGRAMS/lib/crashpad_handler"
SUT_BUNDLE="$PROGRAMS/"
expect_red "a trailing slash on a bad bundle names the program as usual" \
  "::error::lib/crashpad_handler is a program without its execute bit" \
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
  "Programs checked for their execute bit: lib/crashpad_handler." \
  -- 2.72.4 "$ON_FLOOR" "CDPATH=$TMP/cdpath-decoy"
cd "$OLDPWD"

# Root reads everything, so this case means nothing there.
if ((EUID != 0)); then
  programs_bundle unreadable
  printf 'secret' >"$PROGRAMS/lib/locked"
  chmod 000 "$PROGRAMS/lib/locked"
  expect_red "a file that cannot be read is refused, not skipped" \
    "Cannot read $PROGRAMS/lib/locked" -- 2.72.4 "$ON_FLOOR"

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
expect_green "the bundle is found from the repository root" \
  "Programs checked for their execute bit: lib/crashpad_handler." \
  -- 2.72.4 "$ON_FLOOR" "QU_REPO_ROOT=$ROOT"

chmod 644 "$ROOT/build/linux/x64/release/bundle/lib/crashpad_handler"
expect_red "the release path refuses a program without its bit" \
  "::error::lib/crashpad_handler is a program without its execute bit" \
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
