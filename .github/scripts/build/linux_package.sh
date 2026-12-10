#!/usr/bin/env bash
# Packages a built Linux bundle as a .deb, an .rpm, an Arch package and an
# AppImage, then opens each one again and checks the bundle inside it.
#
#   linux_package.sh BUNDLE_DIR ASSET_VERSION ARCH DIST_DIR
#   linux_package.sh --check-pins
#
# BUNDLE_DIR is the stripped, stamped copy build/linux.sh stages, ASSET_VERSION
# is 0.19.0 or 0.19.0-dev.110330, ARCH is x64 or arm64. Writes
# qunleashed_<ASSET_VERSION>_linux_<ARCH>.{deb,rpm,pkg.tar.zst,AppImage} into
# DIST_DIR.
# --check-pins downloads every pinned tool, for both architectures, and checks
# each against its digest. docs/adr/0019-linux-packages.md is the decision;
# linux_package_test.sh is the test, and QU_PACKAGE_CHECK lets it swap the
# check each packaged bundle gets, check_linux_abi.sh otherwise.
set -Eeuo pipefail
unset CDPATH

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
APP_NAME="qunleashed"
APP_ID="com.darkflippers.qunleashed"

# Pinned by digest, so a file replaced upstream fails the build rather than
# building our packages or riding inside the AppImage. Keyed by the machine
# each one runs on: nfpm runs on the build host, the runtime on the user's.
NFPM_VERSION="2.49.0"
declare -A NFPM_SHA256=(
  [x86_64]="2afaa5ffb5e3493402e31e7c67a5a1fb42133e3f66fc315ca0051934125561c7"
  [aarch64]="d4eee71839e92c68cbd3b101640bad32d2856fc551acae0635be9118e48c9d9c"
)
RUNTIME_VERSION="20251108"
declare -A RUNTIME_SHA256=(
  [x86_64]="2fca8b443c92510f1483a883f60061ad09b46b978b2631c807cd873a47ec260d"
  [aarch64]="00cbdfcf917cc6c0ff6d3347d59e0ca1f7f45a6df1a428a0d6d8a78664d87444"
)

die() {
  local line
  for line in "$@"; do echo "::error::$line" >&2; done
  exit 1
}

require() {
  local tool
  for tool in "$@"; do
    command -v "$tool" >/dev/null 2>&1 || die "$tool is required."
  done
}
require curl sha256sum tar

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# Downloads $1 to $2 and refuses it unless it hashes to $3.
fetch() {
  curl -fsSL --retry 3 -o "$2" "$1" || die "Could not download $1."
  echo "$3  $2" | sha256sum -c --quiet - ||
    die "$1 does not match its pinned digest. Refusing to package with it."
}

# nfpm for machine $1 (x86_64 or aarch64), unpacked to $work/nfpm-$1/nfpm.
fetch_nfpm() {
  mkdir -p "$work/nfpm-$1"
  fetch "https://github.com/goreleaser/nfpm/releases/download/v$NFPM_VERSION/nfpm_${NFPM_VERSION}_Linux_${1/aarch64/arm64}.tar.gz" \
    "$work/nfpm-$1.tar.gz" "${NFPM_SHA256[$1]}"
  tar -xzf "$work/nfpm-$1.tar.gz" -C "$work/nfpm-$1" nfpm
}

# The AppImage runtime for machine $1, to $work/runtime-$1.
fetch_runtime() {
  fetch "https://github.com/AppImage/type2-runtime/releases/download/$RUNTIME_VERSION/runtime-$1" \
    "$work/runtime-$1" "${RUNTIME_SHA256[$1]}"
}

if [[ "${1:-}" == --check-pins ]]; then
  for machine in x86_64 aarch64; do
    fetch_nfpm "$machine"
    fetch_runtime "$machine"
  done
  echo "Every pinned download matches its digest."
  exit 0
fi

(($# == 4)) || die "usage: linux_package.sh BUNDLE_DIR ASSET_VERSION ARCH DIST_DIR"
bundle="$1"
asset_version="$2"
arch="$3"
dist="$4"

[[ -f "$bundle/$APP_NAME" ]] || die "No $APP_NAME in $bundle: not a built bundle."

case "$arch" in
  x64) deb_arch=amd64 machine=x86_64 elf_machine=62 ;;
  arm64) deb_arch=arm64 machine=aarch64 elf_machine=183 ;;
  *) die "No packages for $arch: the release builds x64 and arm64 only." ;;
esac
case "$(uname -m)" in
  x86_64 | amd64) host=x86_64 ;;
  aarch64 | arm64) host=aarch64 ;;
  *) die "No nfpm is pinned for a $(uname -m) build host." ;;
esac

# 0.19.0, or 0.19.0-dev.110330 split at its first dash. A prerelease starts
# with a letter, which is what makes pacman sort it before the release.
[[ "$asset_version" =~ ^([0-9]+\.[0-9]+\.[0-9]+)(-([A-Za-z][0-9A-Za-z.]*))?$ ]] ||
  die "$asset_version is not a version this script can package (want 0.19.0 or 0.19.0-dev.N)."
version="${BASH_REMATCH[1]}"
prerelease="${BASH_REMATCH[3]}"

# The floor check_linux_abi.sh enforces, so what apt, dnf and pacman are told
# cannot drift from it.
floor="$("$ROOT_DIR/.github/scripts/check_linux_abi.sh" --print-floor)" ||
  die "check_linux_abi.sh could not print the floor."
glibc="$(awk '$1 == "GLIBC" { print $2 }' <<<"$floor")"
glib="$(awk '$1 == "glib-2.0" { print $2 }' <<<"$floor")"
[[ -n "$glibc" && -n "$glib" ]] || die "check_linux_abi.sh --print-floor names no GLIBC or glib-2.0."

require mksquashfs unsquashfs dpkg-deb rpm2cpio cpio zstd stat od

mkdir -p "$dist"
dist="$(cd -- "$dist" && pwd)"
base="$dist/${APP_NAME}_${asset_version}_linux_${arch}"

fetch_nfpm "$host"
nfpm="$work/nfpm-$host/nfpm"
fetch_runtime "$machine"
runtime="$work/runtime-$machine"

# --- .deb, .rpm and Arch package ------------------------------------------
# Written into a copy of the config here: nfpm expands variables in its
# metadata, and in a path only where an entry asks it to, and never in the
# scripts the config names.
declare -A placeholder=(
  [QU_PKG_ARCH]="$deb_arch" [QU_PKG_VERSION]="$version"
  [QU_PKG_PRERELEASE]="$prerelease" [QU_PKG_BUNDLE]="$bundle"
  [QU_PKG_SOURCE]="$ROOT_DIR" [QU_PKG_GLIBC]="$glibc" [QU_PKG_GLIB]="$glib"
)
# The config with every placeholder filled in, on stdout.
filled_config() {
  local config var
  config="$(<"$ROOT_DIR/linux/packaging/nfpm.yaml")"
  for var in "${!placeholder[@]}"; do
    config="${config//"\${$var}"/"${placeholder[$var]}"}"
  done
  [[ "$config" != *'${'* ]] || die "linux/packaging/nfpm.yaml names a variable this script does not set."
  printf '%s\n' "$config"
}
filled_config >"$work/nfpm.yaml"
for packager in deb rpm; do
  "$nfpm" package --config "$work/nfpm.yaml" \
    --packager "$packager" --target "$base.$packager" >/dev/null ||
    die "nfpm could not build the .$packager."
done

# nfpm 2.49.0 leaves the prerelease out of an Arch package's version, so a dev
# build would install as the release it leads to. Arch's copy carries it in
# the version, with no separator: pacman sorts 0.19.0dev.110330 before 0.19.0,
# and with `~`, `.` or `_` after it. It also keeps only the description's
# first line, which pacman shows as all of it. ADR 0019 has the rest.
placeholder[QU_PKG_VERSION]="$version$prerelease"
placeholder[QU_PKG_PRERELEASE]=""
filled_config | awk '
  /^description:/ { print; description = 1; next }
  description == 1 && /^  / { print; description = 2; next }
  description == 2 && /^  / { next }
  { description = 0; print }
' >"$work/nfpm-archlinux.yaml"
"$nfpm" package --config "$work/nfpm-archlinux.yaml" \
  --packager archlinux --target "$base.pkg.tar.zst" >/dev/null ||
  die "nfpm could not build the Arch package."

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
# Each package opened again. The AppImage's head is read the way its runtime
# reads it on a user's machine - the image starts where the runtime's ELF
# ends, after its section headers - and read rather than run, so either
# architecture's is checked on any host, as the test does for arm64 on x64.
mkdir -p "$work/deb" "$work/rpm" "$work/archlinux"
dpkg-deb -x "$base.deb" "$work/deb" || die "dpkg-deb could not open the .deb it built."
(cd "$work/rpm" && rpm2cpio "$base.rpm" | cpio -idm --quiet) ||
  die "rpm2cpio could not open the .rpm it built."
# -p keeps the modes, as pacman does, whatever this user's umask.
tar --zstd -xpmf "$base.pkg.tar.zst" -C "$work/archlinux" ||
  die "tar could not open the Arch package it built."
elf() { od -An -tu"$2" -j"$1" -N"$2" "$base.AppImage" | tr -d ' '; }
[[ "$(od -An -tx1 -N4 "$base.AppImage" | tr -d ' ')" == 7f454c46 &&
  "$(elf 18 2)" == "$elf_machine" ]] ||
  die "The AppImage does not start with a $machine runtime, so it would not start."
offset=$(($(elf 40 8) + $(elf 58 2) * $(elf 60 2)))
[[ "$offset" == "$(stat -c %s "$runtime")" ]] ||
  die "The AppImage's runtime looks for its image at byte $offset, not where it was written."
unsquashfs -q -no-progress -d "$work/appimage" -o "$offset" "$base.AppImage" \
  >/dev/null || die "unsquashfs could not open the AppImage it built."
[[ "$(stat -c %a "$work/appimage/AppRun")" == 755 ]] ||
  die "The AppImage's AppRun lost its mode 755, so the AppImage would not start."

# Then the bundle in each, against the one that was built: every path, type,
# mode and size, so a file a packager dropped or a mode it reset is caught
# whatever the check after it reads - #625 was a mode. Then that check, the
# release's own guard unless the test swaps it.
listing() {
  (cd "$1" && find . -mindepth 1 -type f -printf '%y %m %s %P\n' \
    -o -printf '%y %m - %P %l\n') | LC_ALL=C sort
}
built="$(listing "$bundle")" || die "Could not list the bundle at $bundle."
check="${QU_PACKAGE_CHECK:-$ROOT_DIR/.github/scripts/check_linux_abi.sh}"
for packaged in "$work/deb/opt/$APP_NAME" "$work/rpm/opt/$APP_NAME" \
  "$work/archlinux/opt/$APP_NAME" "$work/appimage/usr/lib/$APP_NAME"; do
  name="${packaged#"$work"/}"
  echo "Checking the bundle packaged at $name:"
  got="$(listing "$packaged")" || die "Could not list $name."
  if [[ "$got" != "$built" ]]; then
    mapfile -t difference < <(diff <(printf '%s\n' "$built") <(printf '%s\n' "$got"))
    die "The bundle packaged at $name is not the bundle that was built:" \
      "${difference[@]:0:20}"
  fi
  "$check" "$packaged" || die "The bundle inside a package failed its check; see above."
done

echo "Built:"
printf '  %s\n' "$base.deb" "$base.rpm" "$base.pkg.tar.zst" "$base.AppImage"
