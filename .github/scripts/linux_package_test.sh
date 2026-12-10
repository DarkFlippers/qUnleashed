#!/usr/bin/env bash
# Covers build/linux_package.sh, which runs only inside the Linux release job,
# so without this a regression is found by main's next dev build - a failed
# Linux job holds back publishing on every platform - or by a user whose
# package will not install.
#
# Real tools, a fixture bundle: nfpm and the AppImage runtime are downloaded
# and checked against their pinned digests as the release does, so a pin that
# no longer resolves fails here first. The check of each packaged bundle is a
# stub that records what it was handed; check_linux_abi_test.sh covers the
# real one.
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

for tool in dpkg-deb dpkg rpm rpm2cpio cpio mksquashfs unsquashfs curl; do
  command -v "$tool" >/dev/null 2>&1 || {
    echo "::error::$tool is required: apt-get install squashfs-tools rpm rpm2cpio cpio" >&2
    exit 1
  }
done

# Records the path it is handed and the crash handler's mode there. FAIL_CHECK
# makes it fail, to show the script stops on a bundle that fails.
STUB="$TMP/check"
cat >"$STUB" <<'EOF'
#!/usr/bin/env bash
echo "$1 $(stat -c %a "$1/lib/crashpad_handler")" >>"$CHECK_LOG"
[[ -z "${FAIL_CHECK:-}" ]]
EOF
chmod 0755 "$STUB"

# Two programs and a library at the modes the build installs them with.
BUNDLE="$TMP/bundle"
mkdir -p "$BUNDLE/lib" "$BUNDLE/data/flutter_assets"
printf 'app' >"$BUNDLE/qunleashed" && chmod 0755 "$BUNDLE/qunleashed"
printf 'handler' >"$BUNDLE/lib/crashpad_handler" && chmod 0755 "$BUNDLE/lib/crashpad_handler"
printf 'library' >"$BUNDLE/lib/libapp.so" && chmod 0644 "$BUNDLE/lib/libapp.so"
printf '{}' >"$BUNDLE/data/flutter_assets/version.json"

# Packages $BUNDLE as version $1 into $TMP/dist-$1; the output is in $out.
package() {
  export CHECK_LOG="$TMP/checked-$1" QU_PACKAGE_CHECK="$STUB"
  : >"$CHECK_LOG"
  out="$("$SCRIPT" "$BUNDLE" "$1" x64 "$TMP/dist-$1" 2>&1)"
}

echo "linux_package.sh"

if ! package 0.19.0; then
  fail "a release packages" "$out"
else
  base="$TMP/dist-0.19.0/qunleashed_0.19.0_linux_x64"
  expect "the three files are named for the asset version and arch" \
    "$base.AppImage $base.deb $base.rpm" "$(echo "$TMP/dist-0.19.0"/*)"
  expect "the .deb carries the release version" "0.19.0-1 amd64" \
    "$(dpkg-deb -f "$base.deb" Version Architecture | awk '{print $2}' | xargs)"
  expect "the .rpm carries the release version" "0.19.0-1 x86_64" \
    "$(rpm -qp --qf '%{VERSION}-%{RELEASE} %{ARCH}' "$base.rpm" 2>/dev/null)"
  expect "the AppImage is executable" 755 "$(stat -c %a "$base.AppImage")"

  # EGL and GLES are loaded at start, not linked, so nothing else declares
  # them, and without them a minimal install aborts before its first frame.
  depends="$(dpkg-deb -f "$base.deb" Depends)"
  requires="$(rpm -qpR "$base.rpm" 2>/dev/null)"
  for want in libegl1 libgles2 "libc6 (>= 2.35)"; do
    [[ "$depends" == *"$want"* ]] && pass ".deb depends on $want" ||
      fail ".deb depends on $want" "$depends"
  done
  for want in 'libEGL.so.1()(64bit)' 'libGLESv2.so.2()(64bit)' 'libc.so.6(GLIBC_2.35)(64bit)'; do
    grep -qxF "$want" <<<"$requires" && pass ".rpm requires $want" ||
      fail ".rpm requires $want" "$requires"
  done

  listing="$(dpkg-deb -c "$base.deb")"
  for want in "./opt/qunleashed/lib/crashpad_handler" "./usr/bin/qunleashed -> /opt/qunleashed/qunleashed" \
    "./usr/share/applications/com.darkflippers.qunleashed.desktop" \
    "./usr/share/metainfo/com.darkflippers.qunleashed.metainfo.xml" \
    "./usr/share/icons/hicolor/512x512/apps/com.darkflippers.qunleashed.png" \
    "./usr/lib/udev/rules.d/70-qunleashed.rules"; do
    [[ "$listing" == *"$want"* ]] && pass ".deb holds $want" || fail ".deb holds $want" "$listing"
  done
  [[ "$(rpm -qpl "$base.rpm" 2>/dev/null)" == *"/usr/lib/udev/rules.d/70-qunleashed.rules"* ]] &&
    pass ".rpm holds the udev rule" || fail ".rpm holds the udev rule"

  # Every package opened again and its bundle checked, with the handler's mode
  # intact in each.
  expect "the bundle in each package is checked, its handler still 755" \
    "deb/opt/qunleashed 755|rpm/opt/qunleashed 755|appimage/usr/lib/qunleashed 755" \
    "$(sed -E 's#^.*/(deb|rpm|appimage)/#\1/#' "$CHECK_LOG" | paste -sd'|')"
fi

if ! package 0.19.0-dev.110330; then
  fail "a dev build packages" "$out"
else
  base="$TMP/dist-0.19.0-dev.110330/qunleashed_0.19.0-dev.110330_linux_x64"
  deb_version="$(dpkg-deb -f "$base.deb" Version)"
  expect "the .deb carries the dev version as a prerelease" "0.19.0~dev.110330-1" "$deb_version"
  expect "the .rpm carries the dev version as a prerelease" "0.19.0~dev.110330" \
    "$(rpm -qp --qf '%{VERSION}' "$base.rpm" 2>/dev/null)"
  dpkg --compare-versions "$deb_version" lt 0.19.0-1 &&
    pass "a dev build sorts before the release it leads to" ||
    fail "a dev build sorts before the release it leads to"
fi

export FAIL_CHECK=1
if package 0.19.0; then
  fail "a packaged bundle that fails its check fails the script" "$out"
else
  [[ "$out" == *"failed its check"* ]] &&
    pass "a packaged bundle that fails its check fails the script" ||
    fail "a packaged bundle that fails its check says so" "$out"
fi
unset FAIL_CHECK

refused() {
  local label="$1" says="$2" out
  shift 2
  if out="$("$SCRIPT" "$@" 2>&1)"; then fail "$label: exited zero" "$out"
  elif [[ "$out" != *"$says"* ]]; then fail "$label: does not say \"$says\"" "$out"
  else pass "$label"; fi
}
refused "a version without three parts is refused" "not a version" "$BUNDLE" 0.19 x64 "$TMP/x"
refused "an architecture the release does not build is refused" "No packages for armv7" \
  "$BUNDLE" 0.19.0 armv7 "$TMP/x"
refused "a directory without the app is refused" "not a built bundle" "$TMP" 0.19.0 x64 "$TMP/x"

if ((failures)); then
  echo "::error::linux_package.sh: $failures case(s) failed."
  exit 1
fi
echo
echo "All checks passed."
