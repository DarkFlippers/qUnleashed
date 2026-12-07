## Main changes
- Version: 0.19.0
- Windows: **An installer, and updates from inside the app** (by @mishamyte | PR #536)
- Windows: **An update button at the foot of the rail, and a prompt to update** (by @mishamyte | PR #547)
- Windows: **One download that installs, updates or just runs, and an uninstall that asks** (by @mishamyte | PR #551 | Closes #538)
- Windows: **An Updating window while the app updates itself, and a taller setup window** (by @mishamyte | PR #553)
- App updates: **Keep a build found during the dev release's swap, and ask before stopping Flipper work** (by @mishamyte | PR #555 | Closes #548, #549)
- Linux: **Build the Linux release for arm64, and remove the app's copy from /tmp when it exits** (by @mishamyte | PR #545 | Closes #500, #542)
- Desktop: **A side bar that names its destinations** (by @mishamyte | PR #556)
- Tools: **A Device logs page that streams the device's log over USB and saves it to a file** (by @mishamyte | PR #565)
- Theme: **Snow over the app from December 1 to January 14, with a switch in Theme settings to turn it off** (by @mishamyte | PR #566)
## Other changes
- Fixed: **On Windows, the app did not start on a PC without the Visual C++ Redistributable, because the download did not carry the runtime it provides; it now includes it** (by @mishamyte | PR #536)
- Linux: **Write the build number into the Linux build's version.json** (by @mishamyte | PR #541 | Closes #539)
- Device page: **Line the header up with the cards on a wide window** (by @mishamyte | PR #557)
- Back: **A page out of sight no longer takes it, and Files at its root no longer closes the app** (by @mishamyte | PR #558)
- Device: **Decide the info card from the page's width, so the details stay reachable beside the side bar** (by @mishamyte | PR #559)
- Infrared: **Back steps out of a folder or a search before it closes the library** (by @mishamyte | PR #563 | Closes #561)
- Desktop: **Remember the window's size and place between runs** (by @mishamyte | PR #564)
