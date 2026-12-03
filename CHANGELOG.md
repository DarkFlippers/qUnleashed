## Main changes
- Version: 0.18.2
## Other changes
- Fixed: on an Android device with no USB service the device picker reported a Bluetooth fault and never looked for a Flipper over Bluetooth, because asking what was plugged in over USB failed and the scan listed USB first; a device that cannot list USB now scans Bluetooth as usual, and a Flipper already connected over USB is not dropped when a later listing fails (by @mishamyte | PR #525 | Closes #524)
