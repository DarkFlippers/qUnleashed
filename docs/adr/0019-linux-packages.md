# 0019. Linux ships as a .deb, an .rpm and an AppImage

Status: Accepted (2026-12-10). Implemented: `.github/scripts/build/linux_package.sh`
builds all three from the bundle `build/linux.sh` stages, and
`linux/packaging/` holds what they add around it.

## Context

Until 0.19.0 the Linux download was one file per architecture: a shell script
with a tarball of the bundle appended, which unpacked the whole app under
`/tmp` on every start, ran it, and deleted it on exit. It installed nothing,
so:

- **No menu entry and no icon.** On Wayland a window's icon comes from the
  `.desktop` file whose name matches the app ID, and none was installed, so
  KDE showed a generic "W" (#502).
- **A start cost an unpack.** Every launch wrote about 70 MB to `/tmp` and
  removed it again (#546).
- **USB needed `dialout`.** Nothing could install a udev rule, so a Flipper's
  serial port opened only for a user in that group, and otherwise failed with
  "Permission denied (code 13)".
- **Nothing declared what the app needs.** The engine loads EGL and GLES with
  `dlopen`, which `ldd` cannot see, and a minimal Fedora aborts at start
  without them.

The maintainer of #502 asked for AppImage, .deb and .rpm by name.

## Decision

### 1. Three formats per architecture, from one script

`qunleashed_<version>_linux_<arch>.deb`, `.rpm` and `.AppImage`, for x64 and
arm64. `build/linux.sh` stages the stripped, stamped copy of the bundle as
before and hands it to `linux_package.sh`, which builds:

- **the .deb and the .rpm** with nfpm, from one config,
  `linux/packaging/nfpm.yaml`. The bundle goes to `/opt/qunleashed`, a link
  `/usr/bin/qunleashed` points at it, and the `.desktop` file, AppStream
  metainfo, icon and udev rule go where each belongs;
- **the AppImage** from the AppImage project's static type 2 runtime and a
  squashfs image made with `mksquashfs`. The bundle sits at
  `usr/lib/qunleashed` inside it, so `AppRun`, the `.desktop` file and the
  icon at the top are not inside the bundle the check reads.

nfpm and the runtime are downloaded at fixed versions and refused unless they
match a pinned SHA-256. The self-extracting launcher is gone.

### 2. Each package is opened again and checked

After building, the script opens all three - `dpkg-deb -x`, `rpm2cpio`,
`unsquashfs` - and runs `check_linux_abi.sh` over the bundle inside each.
That is the check the built bundle already passes, now over what ships: a
packager can reset a mode or drop a file, and a mode is what #625 shipped
wrong.

### 3. The dependencies are declared, the ones `ldd` cannot see included

Measured on the 0.19.0 bundle: everything it links from the system, plus EGL
and GLES, which libepoxy loads at start.

- **.deb**: package names, with an alternative for each library Ubuntu 24.04
  and Debian 13 renamed in the 64-bit `time_t` transition
  (`libgtk-3-0t64 | libgtk-3-0`). The C library and GLib carry the floor
  `check_linux_abi.sh` enforces: `libc6 (>= 2.35)`, `libglib2.0-0 (>= 2.72)`.
- **.rpm**: library capabilities, `libgtk-3.so.0()(64bit)`, which rpm
  generates for every shared library on Fedora and openSUSE alike, where the
  package names differ (`gtk3` and `libgtk-3-0`, `libglvnd-egl` and
  `libEGL1`). The floor is `libc.so.6(GLIBC_2.35)(64bit)`; no distribution
  with glibc 2.35 has a GLib older than 2.72.
- **Both**: `bluez`, which Bluetooth LE talks to over D-Bus, and `xdg-utils`,
  which opens links in the browser.

`lib/libdartjni.so` asks for `libjvm.so` and `libjawt.so`. It comes with
`sentry_flutter`'s `jni`, is loaded only when Java is used, and never is on
Linux, so neither is a dependency.

### 4. The udev rule grants the session, not a group

`70-qunleashed.rules` tags the Flipper's serial port, 0483:5740 with the
manufacturer string "Flipper Devices Inc.", with `uaccess`: the user signed
in at the computer can open it, and nobody else. The manufacturer string is
there because 0483:5740 is ST's generic virtual COM port. A post-install
script reloads udev so a Flipper already plugged in is covered, and does
nothing where there is no udev, such as in a container.

There is no rule for DFU mode, 0483:df11: the app detects a Flipper in DFU
and does not write to it.

### 5. The maintainer address is a placeholder

`DarkFlippers <noreply@q.unleashedflip.com>`. A .deb requires a name and an
address. GitHub has no noreply address for an organisation, and there is no
mailbox yet.

## Rejected alternatives (and why)

- **Flatpak.** It needs a runtime and a manifest per GTK and Flutter version,
  its sandbox needs holes for Bluetooth and USB serial, and Flathub has its
  own review. It is worth reconsidering when Flathub is the goal, not as a
  fourth download.
- **Snap.** Its sandbox has the same holes and needs Canonical's store.
- **An apt or dnf repository.** That is what "updates through apt" means, and
  it is a project of its own: hosting, signing keys and their rotation. The
  packages are a step toward it.
- **appimagetool or linuxdeploy.** Both are published as rolling "continuous"
  builds, which cannot be pinned by digest. linuxdeploy would also copy the
  system's GTK into the image, and the app is built to use the host's (the
  floor in `docs/releasing.md`).
- **`/usr/lib/qunleashed` rather than `/opt/qunleashed`.** Either works,
  because the bundle finds its libraries through its own RUNPATH. `/opt` is
  where third-party packages put a self-contained tree, and it keeps the
  bundle in one place on every distribution.
- **Keeping the self-extracting file beside the packages.** The AppImage
  covers its one advantage, no install, without unpacking on every start.

## Consequences

- **The release job needs three more tools** on its image: `squashfs-tools`,
  `rpm2cpio` and `cpio`, installed in `auto-release.yml`, and two downloads,
  pinned in `linux_package.sh`. A pin that stops resolving fails the
  pull-request test, `linux_package_test.sh`, first.
- **The packages are not signed.** apt installs a local .deb without a
  signature. zypper asks, or needs `--allow-unsigned-rpm`. That changes with
  a repository.
- **An AppImage gets neither the udev rule nor a menu entry** unless something
  like AppImageLauncher integrates it, so on a system that does not, USB
  needs `dialout` as before.
- **The app does not update itself on Linux.** A newer version installs over
  the old one, the same way the first was installed.

## Migration: what happens to legacy code

`.github/scripts/build/linux_launcher.sh` and its test are deleted, and so is
the CI step that ran them. A user of the old file has nothing to remove:
it never left anything behind but its unpacked copy, which it deleted itself.
