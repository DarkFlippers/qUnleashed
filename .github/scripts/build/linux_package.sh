#!/usr/bin/env bash
# Packages a built Linux bundle as a .deb, an .rpm and an AppImage, then opens
# each one again and checks the bundle inside it.
#
#   linux_package.sh BUNDLE_DIR ASSET_VERSION ARCH DIST_DIR
#
# BUNDLE_DIR is the stripped, stamped copy build/linux.sh stages, ASSET_VERSION
# is 0.19.0 or 0.19.0-dev.110330, ARCH is x64 or arm64. Writes
# qunleashed_<ASSET_VERSION>_linux_<ARCH>.{deb,rpm,AppImage} into DIST_DIR.
# docs/adr/0019-linux-packages.md is the decision; linux_package_test.sh is the
# test.
#
# Overridable so the test can run without the network or a real bundle: NFPM
# and APPIMAGE_RUNTIME (paths to the tools, downloaded and verified when
# unset) and QU_PACKAGE_CHECK (what checks each packaged bundle,
# check_linux_abi.sh by default).
set -Eeuo pipefail
unset CDPATH

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
APP_NAME="qunleashed"
APP_ID="com.darkflippers.qunleashed"

# Pinned by digest, so a release replaced upstream fails here rather than
# shipping inside our packages. Bump both halves together.
NFPM_VERSION="2.49.0"
NFPM_SHA256_x64="2afaa5ffb5e3493402e31e7c67a5a1fb42133e3f66fc315ca0051934125561c7"
NFPM_SHA256_arm64="d4eee71839e92c68cbd3b101640bad32d2856fc551acae0635be9118e48c9d9c"
RUNTIME_VERSION="20251108"
RUNTIME_SHA256_x64="2fca8b443c92510f1483a883f60061ad09b46b978b2631c807cd873a47ec260d"
RUNTIME_SHA256_arm64="00cbdfcf917cc6c0ff6d3347d59e0ca1f7f45a6df1a428a0d6d8a78664d87444"

die() {
  local line
  for line in "$@"; do echo "::error::$line" >&2; done
  exit 1
}

(($# == 4)) || die "usage: linux_package.sh BUNDLE_DIR ASSET_VERSION ARCH DIST_DIR"
bundle="$1"
asset_version="$2"
arch="$3"
dist="$4"

[[ -f "$bundle/$APP_NAME" ]] || die "No $APP_NAME in $bundle: not a built bundle."

case "$arch" in
  x64) deb_arch=amd64 machine=x86_64 ;;
  arm64) deb_arch=arm64 machine=aarch64 ;;
  *) die "No packages for $arch: the release builds x64 and arm64 only." ;;
esac

# 0.19.0, or 0.19.0-dev.110330 split at its first dash: nfpm writes the second
# half as a prerelease, 0.19.0~dev.110330, which sorts before 0.19.0.
version="${asset_version%%-*}"
prerelease=""
[[ "$asset_version" == *-* ]] && prerelease="${asset_version#*-}"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] ||
  die "$asset_version is not a version this script can package (want 0.19.0 or 0.19.0-dev.N)."
[[ -z "$prerelease" || "$prerelease" =~ ^[0-9A-Za-z.]+$ ]] ||
  die "The prerelease part of $asset_version holds characters dpkg or rpm would refuse."

for tool in curl sha256sum mksquashfs unsquashfs dpkg-deb rpm2cpio cpio stat; do
  command -v "$tool" >/dev/null 2>&1 || die "$tool is required."
done

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$dist"

# Downloads $1 to $2 and refuses it unless it hashes to $3.
fetch() {
  curl -fsSL --retry 3 -o "$2" "$1" || die "Could not download $1."
  echo "$3  $2" | sha256sum -c --quiet - ||
    die "$1 does not match its pinned digest. Refusing to package with it."
}

nfpm="${NFPM:-}"
if [[ -z "$nfpm" ]]; then
  digest_var="NFPM_SHA256_$arch"
  tarball="nfpm_${NFPM_VERSION}_Linux_${machine/aarch64/arm64}.tar.gz"
  fetch "https://github.com/goreleaser/nfpm/releases/download/v$NFPM_VERSION/$tarball" \
    "$work/nfpm.tar.gz" "${!digest_var}"
  tar -xzf "$work/nfpm.tar.gz" -C "$work" nfpm
  nfpm="$work/nfpm"
fi

runtime="${APPIMAGE_RUNTIME:-}"
if [[ -z "$runtime" ]]; then
  digest_var="RUNTIME_SHA256_$arch"
  fetch "https://github.com/AppImage/type2-runtime/releases/download/$RUNTIME_VERSION/runtime-$machine" \
    "$work/runtime" "${!digest_var}"
  runtime="$work/runtime"
fi

base="$dist/${APP_NAME}_${asset_version}_linux_${arch}"

# --- .deb and .rpm ---------------------------------------------------------
# Written into a copy of the config here: nfpm expands variables in a few
# fields, and not in the paths of what it packages.
QU_PKG_ARCH="$deb_arch" QU_PKG_VERSION="$version" QU_PKG_PRERELEASE="$prerelease"
QU_PKG_BUNDLE="$bundle" QU_PKG_SOURCE="$ROOT_DIR"
config="$(<"$ROOT_DIR/linux/packaging/nfpm.yaml")"
for var in QU_PKG_ARCH QU_PKG_VERSION QU_PKG_PRERELEASE QU_PKG_BUNDLE QU_PKG_SOURCE; do
  config="${config//"\${$var}"/${!var}}"
done
[[ "$config" != *'${'* ]] || die "linux/packaging/nfpm.yaml names a variable this script does not set."
printf '%s\n' "$config" >"$work/nfpm.yaml"
for packager in deb rpm; do
  "$nfpm" package --config "$work/nfpm.yaml" \
    --packager "$packager" --target "$base.$packager" >/dev/null ||
    die "nfpm could not build the .$packager."
done

# --- AppImage --------------------------------------------------------------
# The bundle in a folder of its own, so that what the AppImage format puts at
# the top - AppRun, the .desktop file, the icon - is not inside the bundle the
# check below reads.
appdir="$work/AppDir"
mkdir -p "$appdir/usr/lib" "$appdir/usr/share/metainfo"
cp -a "$bundle" "$appdir/usr/lib/$APP_NAME"
install -m 0755 "$ROOT_DIR/linux/packaging/AppRun" "$appdir/AppRun"
install -m 0644 "$ROOT_DIR/linux/packaging/$APP_ID.desktop" "$appdir/$APP_ID.desktop"
install -m 0644 "$ROOT_DIR/linux/app_icon.png" "$appdir/$APP_ID.png"
install -m 0644 "$ROOT_DIR/linux/app_icon.png" "$appdir/.DirIcon"
install -m 0644 "$ROOT_DIR/linux/packaging/$APP_ID.metainfo.xml" \
  "$appdir/usr/share/metainfo/$APP_ID.appdata.xml"
mksquashfs "$appdir" "$work/image.squashfs" -root-owned -noappend -comp zstd \
  -quiet >/dev/null || die "mksquashfs could not build the AppImage's file system."
cat "$runtime" "$work/image.squashfs" >"$base.AppImage"
chmod 0755 "$base.AppImage"

# --- What shipped ----------------------------------------------------------
# Each package opened again, and the bundle inside it checked the way the
# built bundle was: a packager can reset a file's mode or drop a file, and
# the crash handler's mode is what #625 shipped wrong. The check is the
# release's own guard unless the test swaps it.
check="${QU_PACKAGE_CHECK:-$ROOT_DIR/.github/scripts/check_linux_abi.sh}"
mkdir -p "$work/deb" "$work/rpm"
dpkg-deb -x "$base.deb" "$work/deb" || die "dpkg-deb could not open the .deb it built."
(cd "$work/rpm" && rpm2cpio "$base.rpm" | cpio -idm --quiet) ||
  die "rpm2cpio could not open the .rpm it built."
unsquashfs -q -no-progress -d "$work/appimage" -o "$(stat -c %s "$runtime")" \
  "$base.AppImage" >/dev/null || die "unsquashfs could not open the AppImage it built."
[[ "$(stat -c %a "$work/appimage/AppRun")" == 755 ]] ||
  die "The AppImage's AppRun lost its mode 755, so the AppImage would not start."
for packaged in "$work/deb/opt/$APP_NAME" "$work/rpm/opt/$APP_NAME" \
  "$work/appimage/usr/lib/$APP_NAME"; do
  echo "Checking the bundle packaged at ${packaged#"$work"/}:"
  "$check" "$packaged" || die "The bundle inside a package failed its check; see above."
done

echo "Built:"
printf '  %s\n' "$base.deb" "$base.rpm" "$base.AppImage"
