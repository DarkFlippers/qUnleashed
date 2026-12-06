## Main changes
- Version: 0.19.0
- Windows: **An installer, and updates from inside the app** - Windows now has a setup that installs qUnleashed for your account, with no administrator prompt, a Start menu entry and an uninstall entry, and the app checks for a newer build every few hours; Settings → App updates shows the installed version, lets you choose the Stable or Development channel, and installs the newer build and restarts the app in one step, and an icon in the side rail says when one is waiting. The portable EXE and the ZIP now include the Visual C++ runtime, so they start on a PC that does not have it, and the app offers them the release page instead of updating them in place (by @mishamyte | PR #536)
## Other changes
