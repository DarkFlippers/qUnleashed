## Main changes
- Version: 0.20.1
- Firmware: **One install at a time on a Flipper, whichever connection it is on** (by @mishamyte | PR #748 | Closes #747)
- Firmware: **An install over Bluetooth goes on after lost connections, and recommends a USB cable first** (by @mishamyte | PR #757 | Closes #750)
- Connection: **A Flipper on Bluetooth that is plugged in too can be switched to USB with one tap, also right before a firmware install** (by @mishamyte | PR #779 | Closes #769)
## Other changes
- Android: **Builds go to Google Play's closed test, and every download of a version has the same version number** (by @mishamyte | PR #743)
- Android: **Notifications have an icon of their own in the status bar, not a white circle** (by @mishamyte | PR #746 | Closes #745)
- Connection: **An upload the Flipper refuses stops at once instead of sending the rest of the file** (by @mishamyte | PR #749)
- Android: **Google Play says what is new in a build** (by @mishamyte | PR #754)
- Firmware: **An install says when the Flipper stopped answering and what to do, instead of breaking off midway** (by @mishamyte | PR #756 | Closes #751)
- Archive: **Download and Plotter no longer do nothing when a key's local copy cannot be opened** (by @mishamyte | PR #763 | Closes #761)
- Android: **Google Play says what is new in each dev build, not everything since the last release** (by @mishamyte | PR #770)
- Fixed: **On Windows and Linux a failed connection says so at once, also when error reports cannot be sent** (by @mishamyte | PR #772 | Closes #771)
- Files: **A folder that is uploaded, copied or downloaded no longer loses whole subfolders when the Flipper is busy or the connection drops** (by @mishamyte | PR #773 | Closes #766)
- Archive: **Captures in your own folders under wardriving are synced, and are on the map** (by @mishamyte | PR #782 | Closes #780)
- Fixed: **The editor no longer damages a file when the disk is full, when its line breaks are mixed, or when it has characters the editor cannot read** (by @mishamyte | PR #787)
- Fixed: **The editor asks before it closes with unsaved changes** (by @mishamyte | PR #787 | Closes #790)
- Map: **Moving a pin no longer damages the capture when the disk is full or the file is locked** (by @mishamyte | PR #787 | Closes #791)
