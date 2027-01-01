# 0019. Linux ships as a .deb, an .rpm, an Arch package and an AppImage

Status: Accepted (2026-12-10), amended 2026-12-30 and
2027-01-01. Implemented: `.github/scripts/build/linux_package.sh`
builds all four from the bundle `build/linux.sh` stages, and
`linux/packaging/` holds what they add around it.

## Context

Until 0.19.0 the Linux download was one file per architecture: a shell script
with a tarball of the bundle appended, which unpacked the whole app under
`/tmp` on every start and ran it from there. It installed nothing, so:

- **No menu entry and no icon.** On Wayland a window's icon comes from the
  `.desktop` file whose name matches the app ID, and none was installed, so
  KDE showed a generic "W" (#502).
- **A start cost an unpack.** Every launch wrote about 70 MB to `/tmp`, and
  every stable release up to 0.18.2 left it there (#542, #546).
- **USB needed the serial-port group.** Nothing could install a udev rule, so
  a Flipper's serial port opened only for a user in the group that owns serial
  ports - `dialout` on most distributions, `uucp` on Arch - and otherwise
  failed with "Permission denied (code 13)".
- **Nothing declared what the app needs.** The engine loads EGL and GLES with
  `dlopen`, which `ldd` cannot see, and a minimal Fedora aborts at start
  without them.

xMasterX, who maintains Unleashed, asked for AppImage, .deb and .rpm by name
in #502. Arch has neither apt nor dnf, so the AppImage was all an Arch user
had - with the serial-port group, and root for firmware repair.

## Decision

### 1. Four formats per architecture, from one script

`qunleashed_<version>_linux_<arch>.deb`, `.rpm`, `.pkg.tar.zst` and
`.AppImage`, for x64 and arm64. `build/linux.sh` stages the stripped, stamped
copy of the bundle as before and hands it to `linux_package.sh`, which builds:

- **the .deb, the .rpm and the Arch package** with nfpm, from one config,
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

After building, the script opens all four - `dpkg-deb -x`, `rpm2cpio`,
`tar`, `unsquashfs` - and compares the bundle inside each with the one that was
built, path by path with type, mode and size, then runs `check_linux_abi.sh`
over it. A packager can reset a mode or drop a file, and a mode is what #625
shipped wrong. The AppImage's head is read the way its runtime reads it: an
ELF for the right machine, whose image starts where the ELF ends.

### 3. The dependencies are declared, the ones `ldd` cannot see included

Measured on the 0.19.0 bundle: every library it links that GTK 3 does not
already bring, plus four it loads at run time - EGL and GLES, which libepoxy
loads at start; libusb, through which firmware repair writes to a Flipper in
DFU mode; and libudev, which watches for a Flipper being plugged in.

- **.deb**: package names, with an alternative for each library Ubuntu 24.04
  and Debian 13 renamed in the 64-bit `time_t` transition
  (`libgtk-3-0t64 | libgtk-3-0`). The C library and GLib carry the floor
  `check_linux_abi.sh` enforces, filled in from its `--print-floor`:
  `libc6 (>= 2.35)`, and GLib `>= 2.72` on both of its names.
- **.rpm**: library capabilities, `libgtk-3.so.0()(64bit)`, which rpm
  generates for every shared library on Fedora and openSUSE alike, where the
  package names differ (`gtk3` and `libgtk-3-0`, `libglvnd-egl` and
  `libglvnd`). The floor is `libc.so.6(GLIBC_2.35)(64bit)`; no distribution
  with glibc 2.35 or later has a GLib older than 2.72.
- **Arch package**: package names, which are the same on Arch Linux ARM -
  `libglvnd` for EGL and GLES, `systemd-libs` for libudev, and `libgcc` and
  `libstdc++` rather than `gcc-libs`, which on Arch now brings every runtime
  GCC ships. The floor is `glibc>=2.35` and `glib2>=2.72`.
- **All three**: `bluez`, which Bluetooth LE talks to over D-Bus, and
  `xdg-desktop-portal`, the only way the file picker opens a dialog. The
  portal's backend, which draws it, comes with the desktop.

`lib/libdartjni.so` asked for `libjvm.so` and `libjawt.so`. It came with
`sentry_flutter`'s `jni`, is loaded only when Java is used, and never is on
Linux, so neither was a dependency. **Amended 2026-12-30, #847:** it is no
longer built for Linux at all - `linux/CMakeLists.txt` tells CMake not to look
for a JDK - and `check_linux_abi.sh` refuses a bundle that has it.

### 4. The udev rule grants the session, not a group

`70-qunleashed.rules` tags two devices with `uaccess`, so the user signed in
at the computer can open them without joining a group:

- **the Flipper's serial port**, 0483:5740 with the manufacturer string
  "Flipper Devices Inc.". The string is there because 0483:5740 is ST's
  generic virtual COM port.
- **the STM32 bootloader of DFU mode**, 0483:df11, which firmware repair
  writes to through libusb. It reports nothing that tells a Flipper from
  another STM32 board in DFU mode, so the rule covers any of them.

In the .deb and the .rpm, a script run after install and after removal
reloads the rules and replays both the USB and the tty devices, so a Flipper
already plugged in is covered without a replug, and does nothing where there
is no udev, such as in a container. The Arch package has no script: Arch's
systemd does the same for every package that installs a rule, from a pacman
hook (`35-systemd-udev-reload.hook`), replaying every device unless the
system opts out.

### 5. The Arch package carries a dev build's suffix in its version

pacman has no field for a prerelease, and nfpm 2.49.0 leaves the prerelease
out of an Arch package's version, keeping it only in the file name it would
pick. A dev build would then install as `0.19.0-1`, the release it leads to.
So the Arch package is built from a copy of the config whose version is
`0.19.0dev.110330`, with no separator, which pacman sorts after 0.18.2 and
before 0.19.0, as `vercmp` confirms in the test. With dpkg's `~`, or a `.` or
a `_`, pacman sorts it after 0.19.0. The copy also keeps only the
description's first line: pacman shows the description as one line, and nfpm
would run the paragraph on after it.

### 6. The maintainer address is a placeholder

`DarkFlippers <noreply@q.unleashedflip.com>`. A .deb requires a name and an
address, and the Arch package names the same one as its packager. GitHub has
no noreply address for an organisation, and there is no mailbox yet.

### 7. The packages register the Flipper's file types (2027-01-01, #777)

The `.deb`, the `.rpm` and the Arch package install a MIME definition, and the
`.desktop` file names its types. `*.sub` is a subtitle too, so its weight is 40,
below the subtitles' 50, and a `.sub` is a Flipper file only by its first line.
Scripts (`.js`) and BadUSB (`.txt`) are left out. No script of ours refreshes
the caches: the distributions do, through triggers and hooks. The AppImage
registers nothing by itself.

## Rejected alternatives (and why)

- **Flatpak.** It needs a runtime and a manifest per GTK and Flutter version,
  its sandbox needs holes for Bluetooth and USB serial, and Flathub has its
  own review. It is worth reconsidering when Flathub is the goal, not as one
  more download.
- **Snap.** Its sandbox has the same holes and needs Canonical's store.
- **An AUR package, `qunleashed-bin`.** It would let an AUR helper install
  and update the app, but it needs an AUR account, an SSH key for CI to push
  with, and a PKGBUILD bumped with every release. That PKGBUILD would
  repackage a release download anyway, so this package is a step toward it.
- **An apt or dnf repository.** That is what "updates through apt" means, and
  it is a project of its own: hosting, signing keys and their rotation. The
  packages are a step toward it.
- **appimagetool or linuxdeploy.** Each would be one more tool to pin for
  what `mksquashfs` and `cat` already do here. linuxdeploy would also copy
  the system's GTK into the image, and the app is built to use the host's
  (the floor in `docs/releasing.md`).
- **`/usr/lib/qunleashed` rather than `/opt/qunleashed`.** Either works,
  because the bundle finds its libraries through its own RUNPATH. `/opt` is
  where third-party packages put a self-contained tree, and it keeps the
  bundle in one place on every distribution.
- **Keeping the self-extracting file beside the packages.** The AppImage
  covers its one advantage, no install, without unpacking on every start.

## Consequences

- **The release job needs four more tools** on its image: `squashfs-tools`,
  `rpm2cpio`, `cpio` and `zstd`, installed in `auto-release.yml`, and two
  downloads per architecture, pinned in `linux_package.sh`. The pull-request
  test, `linux_package_test.sh`, fetches all four pins, so one that stops
  resolving fails there first. Its CI step also installs `zstd`, and
  `pacman-package-manager` for `vercmp`.
- **The packages are not signed.** apt installs a local .deb without a
  signature, and so does `pacman -U`; dnf warns and goes on. zypper asks, or
  needs `--allow-unsigned-rpm`. That changes with a repository; #632 is the
  apt and rpm one.
- **An AppImage gets no udev rule**, so USB from one needs the serial-port
  group as before, and firmware repair in DFU mode needs root: the group
  owns the serial port, not the USB device libusb opens. AppImageLauncher
  and the like add a menu entry and an icon, never a udev rule.
- **Arch does not start Bluetooth for a package.** `bluez` arrives with
  `bluetooth.service` stopped, as every Arch service does, so Bluetooth LE
  works once it is enabled, which most Arch desktops already have. The
  README says so.
- **The app does not update itself on Linux.** A newer version installs over
  the old one, the same way the first was installed.

## Migration: what happens to legacy code

`.github/scripts/build/linux_launcher.sh` and its test are deleted, and so is
the CI step that ran them. Every stable release up to 0.18.2 ran the app with
`exec`, so its cleanup never ran, and each launch left an unpacked copy of
about 70 MB under `$TMPDIR` (`/tmp` by default) as `qunleashed-self-<pid>`.
Nothing removes those now. A `/tmp` cleared at boot loses them at the next
restart; elsewhere they can be deleted by hand.
