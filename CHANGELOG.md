## Main changes
- Version: 0.19.0
- Windows: **An installer, and updates from inside the app** - Windows now has a setup that installs qUnleashed for your account, with no administrator prompt, a Start menu entry and an uninstall entry; the app checks for a newer build every few hours, Settings → App updates shows the installed version, lets you choose the Stable or Development channel and updates and restarts the app in one step, and an icon in the side rail says when a newer build is waiting; a copy that runs without being installed - the portable EXE or the ZIP - is sent to the release page instead (by @mishamyte | PR #536)
## Other changes
- Fixed: on Windows, the portable EXE and the ZIP did not start on a PC without the Visual C++ Redistributable, because they did not carry the runtime it provides; both now include it (by @mishamyte | PR #536)
- Fixed: on Linux, the version line at the foot of the Tools screen showed no build number, and crash reports from every Linux dev build of a version were filed together, because Flutter's Linux build leaves the build number out of the file the app reads it from; the Linux build now writes it in (by @mishamyte | PR #541 | Closes #539)
