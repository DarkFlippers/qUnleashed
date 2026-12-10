#!/bin/sh
# After install, upgrade or removal: makes the udev rules apply to a Flipper
# that is already plugged in, rather than from its next plug-in. The serial
# port is a tty device under the USB one, and an event on the USB device does
# not reach it, so each gets its own trigger. Best effort - a container or a
# chroot has no udev to tell, and a package must not fail to install over that.
if command -v udevadm >/dev/null 2>&1; then
  udevadm control --reload-rules >/dev/null 2>&1 || true
  udevadm trigger --subsystem-match=usb --attr-match=idVendor=0483 \
    >/dev/null 2>&1 || true
  udevadm trigger --subsystem-match=tty >/dev/null 2>&1 || true
fi
exit 0
