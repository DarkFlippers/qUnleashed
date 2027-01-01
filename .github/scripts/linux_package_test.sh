#!/usr/bin/env bash
# Covers build/linux_package.sh, which runs only inside the Linux release job,
# so without this a regression is found by main's next dev build - a failed
# Linux job holds back publishing on every platform - or by a user whose
# package will not install.
#
# Real tools, a fixture bundle: nfpm and the AppImage runtime are downloaded
# and checked against their pinned digests as the release does, and
# --check-pins fetches the arm64 nfpm too, which only the arm64 release runner
# otherwise downloads. The check each packaged bundle gets is a stub that
# records what it was handed; check_linux_abi_test.sh covers the real one.
set -Eeuo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$HERE/build/linux_package.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
failures=0

pass() { printf '  ok    %s\n' "$1"; }
fail() {
  printf '  FAIL  %s\n' "$1"
  [[ -n "${2:-}" ]] && printf '%s\n' "$2" | sed 's/^/          /'
  failures=$((failures + 1))
}
expect() {
  local label="$1" want="$2" got="$3"
  if [[ "$got" == "$want" ]]; then pass "$label"; else
    fail "$label" "want: $want"$'\n'"got:  $got"
  fi
}
# $1 holds the line $2 exactly.
holds() {
  if grep -qxF -- "$2" <<<"$1"; then pass "$3"; else fail "$3" "$1"; fi
}

for tool in dpkg-deb dpkg rpm rpm2cpio cpio zstd vercmp mksquashfs unsquashfs curl od awk; do
  command -v "$tool" >/dev/null 2>&1 || {
    echo "::error::$tool is required: apt-get install squashfs-tools rpm rpm2cpio cpio zstd pacman-package-manager" >&2
    exit 1
  }
done

# Records the path it is handed and the program's mode there. FAIL_CHECK
# makes it fail, to show the script stops on a bundle that fails.
STUB="$TMP/check"
cat >"$STUB" <<'EOF'
#!/usr/bin/env bash
echo "$1 $(stat -c %a "$1/lib/helper")" >>"$CHECK_LOG"
[[ -z "${FAIL_CHECK:-}" ]]
EOF
chmod 0755 "$STUB"

# Two programs and a library at the modes the build installs them with. The
# app is a script that says it started, so the AppImage can be run.
BUNDLE="$TMP/bundle"
mkdir -p "$BUNDLE/lib" "$BUNDLE/data/flutter_assets"
printf '#!/bin/sh\necho "qunleashed started: $*"\n' >"$BUNDLE/qunleashed"
chmod 0755 "$BUNDLE/qunleashed"
printf 'helper' >"$BUNDLE/lib/helper" && chmod 0755 "$BUNDLE/lib/helper"
printf 'library' >"$BUNDLE/lib/libapp.so" && chmod 0644 "$BUNDLE/lib/libapp.so"
printf '{}' >"$BUNDLE/data/flutter_assets/version.json"
# A mode a 022 umask would narrow, so an extraction that applies the umask -
# tar without -p, for a user other than root, as CI's is - fails the listing.
chmod 0775 "$BUNDLE/data"

# The names in a `tar -tv` listing, which `dpkg-deb -c` also prints, on stdin.
names() { awk '{ $1 = $2 = $3 = $4 = $5 = ""; print }' | sed 's/^ *//'; }

# Which packaged bundles the stub was handed, from its log $1, as
# deb/opt/qunleashed 755|rpm/...
checked() { sed -E 's#^.*/(deb|rpm|archlinux|appimage)/#\1/#' "$1" | paste -sd'|'; }

# Field $2 of the Arch package $1's .PKGINFO, a line per value.
pkginfo() { tar --zstd -xOf "$1" .PKGINFO | awk -F' = ' -v key="$2" '$1 == key { print $2 }'; }

# Packages $BUNDLE as version $1 for $2 into $TMP/dist-$1-$2, each bundle
# checked by the stub; output in $out.
package() {
  CHECK_LOG="$TMP/checked-$1-$2"
  : >"$CHECK_LOG"
  out="$(CHECK_LOG="$CHECK_LOG" QU_PACKAGE_CHECK="$STUB" \
    "$SCRIPT" "$BUNDLE" "$1" "$2" "$TMP/dist-$1-$2" 2>&1)"
}

echo "linux_package.sh"

if ! package 0.19.0 x64; then
  fail "a release packages" "$out"
else
  base="$TMP/dist-0.19.0-x64/qunleashed_0.19.0_linux_x64"
  expect "the four files are named for the asset version and arch" \
    "$base.AppImage $base.deb $base.pkg.tar.zst $base.rpm" "$(echo "$TMP/dist-0.19.0-x64"/*)"
  expect "the .deb carries the release version" "0.19.0-1 amd64" \
    "$(dpkg-deb -f "$base.deb" Version Architecture | awk '{print $2}' | xargs)"
  expect "the .rpm carries the release version" "0.19.0-1 x86_64" \
    "$(rpm -qp --qf '%{VERSION}-%{RELEASE} %{ARCH}' "$base.rpm" 2>/dev/null)"
  expect "the Arch package carries the release version" "0.19.0-1 x86_64" \
    "$(pkginfo "$base.pkg.tar.zst" pkgver) $(pkginfo "$base.pkg.tar.zst" arch)"

  # EGL, GLES, libusb and libudev are loaded at run time, not linked, so
  # nothing else declares them: without the first two a minimal install
  # aborts before its first frame, and without libusb firmware repair is gone.
  # And the floor, as check_linux_abi.sh enforces it.
  floor="$("$HERE/check_linux_abi.sh" --print-floor)"
  glibc="$(awk '$1 == "GLIBC" { print $2 }' <<<"$floor")"
  glib="$(awk '$1 == "glib-2.0" { print $2 }' <<<"$floor")"
  depends="$(dpkg-deb -f "$base.deb" Depends | tr ',' '\n' | sed 's/^ //')"
  requires="$(rpm -qpR "$base.rpm" 2>/dev/null)"
  for want in libegl1 libgles2 libusb-1.0-0 libudev1 "libc6 (>= $glibc)" \
    "libglib2.0-0t64 (>= $glib) | libglib2.0-0 (>= $glib)"; do
    holds "$depends" "$want" ".deb depends on $want"
  done
  for want in 'libEGL.so.1()(64bit)' 'libGLESv2.so.2()(64bit)' 'libusb-1.0.so.0()(64bit)' \
    'libudev.so.1()(64bit)' "libc.so.6(GLIBC_$glibc)(64bit)"; do
    holds "$requires" "$want" ".rpm requires $want"
  done
  arch_depends="$(pkginfo "$base.pkg.tar.zst" depend)"
  for want in libglvnd libusb systemd-libs "glibc>=$glibc" "glib2>=$glib"; do
    holds "$arch_depends" "$want" "the Arch package depends on $want"
  done
  # pacman shows the description on one line: the summary the .deb has, not
  # the paragraph run on after it.
  deb_description="$(dpkg-deb -f "$base.deb" Description)"
  expect "the Arch package describes itself in the .deb's summary" \
    "${deb_description%%$'\n'*}" "$(pkginfo "$base.pkg.tar.zst" pkgdesc)"
  expect "the Arch package names its packager" "DarkFlippers <noreply@q.unleashedflip.com>" \
    "$(pkginfo "$base.pkg.tar.zst" packager)"

  deb_files="$(dpkg-deb -c "$base.deb" | names)"
  rpm_files="$(rpm -qp --qf '[%{FILENAMES} -> %{FILELINKTOS}\n]' "$base.rpm" 2>/dev/null)"
  arch_files="$(tar --zstd -tvf "$base.pkg.tar.zst" | names)"
  for file in /opt/qunleashed/lib/helper \
    /usr/share/applications/com.darkflippers.qunleashed.desktop \
    /usr/share/metainfo/com.darkflippers.qunleashed.metainfo.xml \
    /usr/share/mime/packages/com.darkflippers.qunleashed.xml \
    /usr/share/icons/hicolor/512x512/apps/com.darkflippers.qunleashed.png \
    /usr/lib/udev/rules.d/70-qunleashed.rules; do
    holds "$deb_files" ".$file" ".deb holds $file"
    holds "$rpm_files" "$file -> " ".rpm holds $file"
    holds "$arch_files" "${file#/}" "the Arch package holds $file"
  done
  holds "$deb_files" "./usr/bin/qunleashed -> /opt/qunleashed/qunleashed" ".deb links /usr/bin/qunleashed"
  holds "$rpm_files" "/usr/bin/qunleashed -> /opt/qunleashed/qunleashed" ".rpm links /usr/bin/qunleashed"
  holds "$arch_files" "usr/bin/qunleashed -> /opt/qunleashed/qunleashed" "the Arch package links /usr/bin/qunleashed"
  # Owned, so removing the package removes the folder.
  holds "$rpm_files" "/opt/qunleashed -> " ".rpm owns /opt/qunleashed"
  holds "$arch_files" "opt/qunleashed/" "the Arch package owns /opt/qunleashed"

  reload="$(<"$HERE/../../linux/packaging/udev-reload.sh")"
  expect ".deb reloads udev after install" "$reload" "$(dpkg-deb -I "$base.deb" postinst 2>&1)"
  expect ".deb reloads udev after removal" "$reload" "$(dpkg-deb -I "$base.deb" postrm 2>&1)"
  rpm_scripts="$(rpm -qp --scripts "$base.rpm" 2>/dev/null)"
  for want in "postinstall scriptlet" "postuninstall scriptlet"; do
    [[ "$rpm_scripts" == *"$want"*"udevadm control --reload-rules"* ]] &&
      pass ".rpm has a $want that reloads udev" || fail ".rpm has a $want that reloads udev" "$rpm_scripts"
  done
  # Arch's systemd reloads udev itself, from a pacman hook.
  [[ "$arch_files" != *.INSTALL* ]] &&
    pass "the Arch package runs no script of its own" ||
    fail "the Arch package runs no script of its own" "$arch_files"

  # Every package opened again and its bundle checked, with the program's mode
  # intact in each.
  expect "the bundle in each package is checked, its program still 755" \
    "deb/opt/qunleashed 755|rpm/opt/qunleashed 755|archlinux/opt/qunleashed 755|appimage/usr/lib/qunleashed 755" \
    "$(checked "$CHECK_LOG")"

  # Started the way a user starts it: through its own runtime, which finds the
  # image, then AppRun, which finds the app. Extracted, so no FUSE is needed.
  expect "the AppImage starts the app" "qunleashed started: --flag" \
    "$(cd "$TMP" && env -u VERBOSE APPIMAGE_EXTRACT_AND_RUN=1 "$base.AppImage" --flag 2>&1 || true)"
fi

if ! package 0.19.0-dev.110330 x64; then
  fail "a dev build packages" "$out"
else
  base="$TMP/dist-0.19.0-dev.110330-x64/qunleashed_0.19.0-dev.110330_linux_x64"
  deb_version="$(dpkg-deb -f "$base.deb" Version)"
  rpm_version="$(rpm -qp --qf '%{VERSION}-%{RELEASE}' "$base.rpm" 2>/dev/null)"
  expect "the .deb carries the dev version as a prerelease" "0.19.0~dev.110330-1" "$deb_version"
  expect "the .rpm carries the dev version as a prerelease" "0.19.0~dev.110330-1" "$rpm_version"
  dpkg --compare-versions "$deb_version" lt 0.19.0-1 &&
    pass "dpkg sorts a dev build before the release it leads to" ||
    fail "dpkg sorts a dev build before the release it leads to"
  expect "rpm sorts a dev build before the release it leads to" -1 \
    "$(rpm --eval "%{lua: print(rpm.vercmp('$rpm_version', '0.19.0-1'))}")"
  arch_version="$(pkginfo "$base.pkg.tar.zst" pkgver)"
  expect "the Arch package carries the dev version in the version" "0.19.0dev.110330-1" "$arch_version"
  expect "pacman sorts a dev build before the release it leads to" -1 \
    "$(vercmp "$arch_version" 0.19.0-1)"
  expect "pacman sorts a dev build after the release before it" 1 \
    "$(vercmp "$arch_version" 0.18.2-1)"
fi

# arm64 is packaged on its own runner and nowhere else before a release: the
# runtime it gets and the architecture it is labelled with are checked here,
# with this host's nfpm, as there.
if ! package 0.19.0 arm64; then
  fail "an arm64 release packages" "$out"
else
  base="$TMP/dist-0.19.0-arm64/qunleashed_0.19.0_linux_arm64"
  expect "the arm64 .deb is for arm64" arm64 "$(dpkg-deb -f "$base.deb" Architecture)"
  expect "the arm64 .rpm is for aarch64" aarch64 "$(rpm -qp --qf '%{ARCH}' "$base.rpm" 2>/dev/null)"
  expect "the arm64 Arch package is for aarch64" aarch64 "$(pkginfo "$base.pkg.tar.zst" arch)"
  # e_machine, two bytes at 18: b7 00 is aarch64.
  expect "the arm64 AppImage starts with an aarch64 runtime" "b7 00" \
    "$(od -An -tx1 -j18 -N2 "$base.AppImage" | xargs)"
fi

if out="$("$SCRIPT" --check-pins 2>&1)"; then
  pass "every pinned download, arm64 included, matches its digest"
else
  fail "every pinned download, arm64 included, matches its digest" "$out"
fi

refused() {
  local label="$1" says="$2" out
  shift 2
  if out="$("$SCRIPT" "$@" 2>&1)"; then fail "$label: exited zero" "$out"
  elif [[ "$out" != *"$says"* ]]; then fail "$label: does not say \"$says\"" "$out"
  else pass "$label"; fi
}
CHECK_LOG="$TMP/checked-fail" FAIL_CHECK=1 QU_PACKAGE_CHECK="$STUB" \
  refused "a packaged bundle that fails its check fails the script" "failed its check" \
  "$BUNDLE" 0.19.0 x64 "$TMP/dist-fail"
# The stub failed it, at the first package, rather than whatever runs without it.
expect "the failing check is the one it was given" "deb/opt/qunleashed 755" \
  "$(checked "$TMP/checked-fail")"
# The release passes no QU_PACKAGE_CHECK, so check_linux_abi.sh runs and fails
# on the fixture, saying why in an ::error:: of its own - which neither a
# check that just fails nor a missing one would print.
if out="$("$SCRIPT" "$BUNDLE" 0.19.0 x64 "$TMP/dist-default" 2>&1)"; then
  fail "without QU_PACKAGE_CHECK the release's own guard runs: exited zero" "$out"
elif [[ "$out" != *"packaged at deb/opt/qunleashed:"*"::error::"*"::error::The bundle inside a package failed its check"* ]]; then
  fail "without QU_PACKAGE_CHECK the release's own guard runs" "$out"
else
  pass "without QU_PACKAGE_CHECK the release's own guard runs"
fi
refused "a version without three parts is refused" "not a version" "$BUNDLE" 0.19 x64 "$TMP/x"
refused "a version with anything before it is refused" "not a version" "$BUNDLE" v0.19.0 x64 "$TMP/x"
refused "a version with an empty prerelease is refused" "not a version" "$BUNDLE" 0.19.0- x64 "$TMP/x"
refused "a prerelease that pacman would sort after the release is refused" "not a version" \
  "$BUNDLE" 0.19.0-1 x64 "$TMP/x"
refused "an architecture the release does not build is refused" "No packages for armv7" \
  "$BUNDLE" 0.19.0 armv7 "$TMP/x"
refused "a directory without the app is refused" "not a built bundle" "$TMP" 0.19.0 x64 "$TMP/x"

# A download that does not hash to its pin is refused: a copy of the script
# with the pin spoiled, at the same depth so its ROOT_DIR resolves, beside the
# guard it reads the floor from.
mkdir -p "$TMP/spoiled/.github/scripts/build"
cp "$HERE/check_linux_abi.sh" "$TMP/spoiled/.github/scripts/"
sed -E 's/^(  \[(x86_64|aarch64)\]=")[0-9a-f]{64}"$/\1'"$(printf '0%.0s' {1..64})"'"/' \
  "$SCRIPT" >"$TMP/spoiled/.github/scripts/build/linux_package.sh"
chmod 0755 "$TMP/spoiled/.github/scripts/build/linux_package.sh"
SCRIPT="$TMP/spoiled/.github/scripts/build/linux_package.sh" \
  refused "a download that does not match its pin is refused" "does not match its pinned digest" \
  "$BUNDLE" 0.19.0 x64 "$TMP/x"

if ((failures)); then
  echo "::error::linux_package.sh: $failures case(s) failed."
  exit 1
fi
echo
echo "All checks passed."
