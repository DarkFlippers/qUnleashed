## Main changes
- Version: 0.19.0
- Windows: an installer, and updates from inside the app (by @mishamyte | PR #536)
- Windows: an update button at the foot of the rail, and a prompt to update (by @mishamyte | PR #547)
- Windows: one download that installs, updates or just runs, and an uninstall that asks (by @mishamyte | PR #551 | Closes #538)
- Windows: an Updating window while the app updates itself, and a taller setup window (by @mishamyte | PR #553)
- App updates: keep a build found during the dev release's swap, and ask before stopping Flipper work (by @mishamyte | PR #555 | Closes #548, #549)
- Linux: build the Linux release for arm64, and remove the app's copy from /tmp when it exits (by @mishamyte | PR #545 | Closes #500, #542)
- Desktop: a side bar that names its destinations (by @mishamyte | PR #556)
## Other changes
- Fixed: on Windows, the app did not start on a PC without the Visual C++ Redistributable, because the download did not carry the runtime it provides; it now includes it (by @mishamyte | PR #536)
- Linux: write the build number into the Linux build's version.json (by @mishamyte | PR #541 | Closes #539)
