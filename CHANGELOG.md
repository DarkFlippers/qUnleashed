## Main changes
- Version: 0.19.0
## Other changes
- Fixed: on Linux, the version line at the foot of the Tools screen showed no build number, and crash reports from Linux could not be told apart by build, because Flutter's Linux build leaves the build number out of the file the app reads it from; the Linux build now writes it in (by @mishamyte | PR #540 | Closes #539)
