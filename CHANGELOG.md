## Main changes
- Version: 0.19.0
## Other changes
- Fixed: on Linux, the version line at the foot of the Tools screen showed no build number, and crash reports from every Linux dev build of a version were filed together, because Flutter's Linux build leaves the build number out of the file the app reads it from; the Linux build now writes it in (by @mishamyte | PR #541 | Closes #539)
