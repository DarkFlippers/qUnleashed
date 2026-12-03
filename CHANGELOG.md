## Main changes
- Version: 0.18.2
## Other changes
- Fixed: on Android with Bluetooth off, connecting to a remembered Flipper - by tapping it, or automatically at launch - blamed a fault in your phone's software, because the app dialled the Flipper anyway after waiting five seconds for Bluetooth to come on and the Bluetooth plugin crashed on the dial; it now stops before dialling and asks you to turn Bluetooth on (by @mishamyte | PR #526 | Closes #436)
- Fixed: on an Android device with no USB service the device picker reported a Bluetooth fault and never looked for a Flipper over Bluetooth, because asking what was plugged in over USB failed and the scan listed USB first; a device that cannot list USB now scans Bluetooth as usual, and a Flipper already connected over USB is not dropped when a later listing fails (by @mishamyte | PR #525 | Closes #524)
