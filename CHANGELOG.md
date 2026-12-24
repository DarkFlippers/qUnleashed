## Main changes
- Version: 0.19.1
- Telemetry: **The app asks before it sends a report, and links its privacy policy** (by @mishamyte | PR #717 | Closes #705)
## Other changes
- Telemetry: **Reports from Windows and Linux carry the install ID, so their users are counted** (by @mishamyte | PR #699 | Closes #698)
- Firmware: **A build that can't be downloaded says why on the card, suggests a VPN or proxy, and offers a file instead** (by @mishamyte | PR #701 | Closes #687)
- Windows: **The downloaded app opens again after an antivirus or a cleaner removed one of its unpacked files, instead of saying that flutter_windows.dll was not found** (by @mishamyte | PR #722)
- macOS: **Long text no longer breaks in the middle of a word** (by @mishamyte | PR #706 | Closes #688)
- Files: **Opening another folder while files are being deleted or moved no longer deletes files of the same name there, or moves the rest into it** (by @mishamyte | PR #721 | Closes #718)
- Fixed: **New file no longer empties an existing new.txt, a folder moved into itself is no longer deleted, and a folder that could not be downloaded is reported** (by @mishamyte | PR #721)
- Tools: **The first heading in Classic for registration no longer looks cut off** (by @mishamyte | PR #709)
- Files: **Right-clicking a file on a computer opens its menu at the pointer, and on a selection the menu acts on all of it** (by @mishamyte | PR #712 | Closes #690)
- Windows: **Choosing a file no longer freezes the app when the last folder was on a network drive that is offline** (by @mishamyte | PR #711 | Closes #489)
- CLI: **The terminal and the device logs say when the app stopped reconnecting, and Retry tries again** (by @mishamyte | PR #710 | Closes #467)
- Telemetry: **Reports leave out more file names, damaged key dictionary lines and unreadable capture lines** (by @mishamyte | PR #716)
- Apps: **An app that has a plugin of its own installs as the app, not as the plugin, when it is built on this computer** (by @mishamyte | PR #714)
- Fixed: **Apps with a value in their manifest's defines, and settings apps, build on this computer as they do with ufbt** (by @mishamyte | PR #714)
- Fixed: **A toolchain download cut short on Windows is downloaded again, instead of failing every install after it** (by @mishamyte | PR #714)
- Telemetry: **Screen recordings no longer give away keys at the end of a list, under the text magnifier or through the hex keypad** (by @mishamyte | PR #719)
