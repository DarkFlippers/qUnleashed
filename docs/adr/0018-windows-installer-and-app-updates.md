# 0018. Windows gets a per-user installer, and the app updates itself from the release's checksum list

Status: Accepted (2026-12-06). Amended the same day for #538: one Windows
download in place of three, with the setup inside it, and the app's own setup
and uninstall windows - §9. Amended again the same day: the app's own update
runs in that window, "Updating qUnleashed…", rather than with nothing on
screen - §5. Amended 2026-12-08 for #581: the download no longer remembers
Just run, and goes through §9's choice on every start - §9. Amended again the
same day: an installed copy of this version or newer is offered Open beside
Reinstall rather than started without asking - §9. Amended 2026-12-24: the
download puts back what went missing from its unpacked copy - §9. Amended
2026-12-30 for #863: the setup inside the download is `qunleashed_setup.exe`,
not `setup.exe` - §9.

Implemented, apart from §7: the installer is `windows/packaging/qunleashed.iss`,
built by `.github/scripts/build/windows.ps1` in the Windows job of
`auto-release.yml`; the check and the update are `lib/services/app_update/`,
and the update's window `lib/services/windows_setup/` and `lib/main.dart`.
The winget submission and the job that keeps it current wait on two things only
a maintainer can do, listed in §7.

## Context

A Windows user gets two downloads today: a self-extracting EXE and a raw ZIP.
Neither installs anything - no Start menu entry, no uninstall entry, nothing a
package manager can see - and nothing tells the user a newer build exists. The
`app_dev` push that announces a dev build reaches only the platforms where
`PushService.isSupported` is true, and Windows is not one of them.

The sibling .NET project ChameLab solved the same problem and is the model
here: an Inno Setup installer, a quiet periodic check against the release
feed, a Stable/Development channel, a hash check before anything runs, and an
installer started with "wait for me to exit" that relaunches the app.

The longer-term goal is winget. That shapes the installer choice more than
anything else: winget installs a given installer type with switches it already
knows, and only some types make an unattended per-user install possible.

## Decision

### 1. Inno Setup, installed per user

`windows/packaging/qunleashed.iss`, compiled by `ISCC` in the Windows release
job, ships beside the existing EXE and ZIP as
`qunleashed_<version>_windows_x64_setup.exe`.

**Amended 2026-12-06 (#538): the setup is no longer an asset of its own.** It
ships inside the one Windows download, and the download hands it the
arguments it is started with when any of them starts with `/` (§9).
Everything below about the setup holds for the download.

- **Per user** (`PrivilegesRequired=lowest`, so `{autopf}` is
  `%LOCALAPPDATA%\Programs` and `DefaultDirName={autopf}\qUnleashed` puts
  the app in `%LOCALAPPDATA%\Programs\qUnleashed`). No UAC prompt to install, and none
  to update, which is what lets the app replace itself without asking for
  elevation every few days on the dev channel.
- **A fixed `AppId`.** It is how Windows, Inno and winget recognise the same
  product across versions. See Consequences.
- **`CloseApplications=yes`.** The Restart Manager closes a running copy
  rather than failing on a locked file: an interactive install asks first, a
  silent one does it unless told `/NOCLOSEAPPLICATIONS`.
- **`{app}\data` is overwritten, not cleared first.** An `[InstallDelete]`
  would keep a dropped asset from lingering, but Inno Setup does not undo
  one: an update that failed after clearing `data\` left a copy that could
  not start. A file a newer build no longer ships stays until uninstall,
  which removes every file any version installed.
- **A marker file beside the executable**, `.qunleashed-installation`. The
  app reads it to tell an installed copy, which it can replace, from a
  portable one, which it must not.

Inno Setup is free, including for commercial use; the author asks commercial
users to buy a license but does not require it, and this project is free
software.

### 2. The MSVC runtime ships beside the executable

`windows/CMakeLists.txt` includes `InstallRequiredSystemLibraries`, so
`vcruntime140.dll`, `vcruntime140_1.dll` and `msvcp140.dll` are copied into the
bundle. This is Microsoft's documented app-local deployment. It makes the app
run unpacked from the download (§9) on a machine with no Visual C++
Redistributable, not just installed. `windows.ps1` refuses a bundle without those three
files, because a missing runtime only shows up on a clean machine and none of
ours is one.

### 3. The feed is the release's `SHA256SUMS`, not the GitHub API

Each track is one fixed-name asset:

| Track | URL |
|---|---|
| Stable | `releases/latest/download/SHA256SUMS` |
| Development | `releases/download/dev/SHA256SUMS` |

That file already exists - `checksums.sh` writes it for every release - and it
carries everything the check needs: each asset's name, which spells its
version, and its digest. Reading it costs no API quota. The unauthenticated
GitHub API allows 60 requests an hour per IP address, which an office behind
one NAT would share.

Parsing is tolerant ([0005](0005-tolerant-decoding.md)): a line it cannot read
is skipped and named in the log, and the check answers from the rest. A 404 on
the `dev` track means "no dev release right now" and is logged, not failed:
that release is deleted and recreated on every push to `main`, so it is absent
while the release job uploads, and stays absent after a job that failed in
between. `releases/latest` always exists, so a 404 there means the latest
release has no `SHA256SUMS` - one made by hand - and is a failure.

**Amended 2026-12-08: the notes come the same way.** The update prompt shows
the release's notes, and the API's `body` field would have been the obvious
source - and the quota this section avoids. So the publish job writes the
release page's body into `dist/` as `RELEASE_NOTES.md` before `SHA256SUMS` is
written, and uploads it with the rest. The manifest then says whether a
release has notes, so one published before this costs no request at all, and
it gives their digest: the app shows notes only when they hash to it, because
the `dev` release is replaced on every push and notes read a moment after the
check can be the next build's. Notes that do not match are given up until a
check finds another build. Notes that cannot be read are tried again by the
next check and when the prompt opens - the `dev` release is published before
its files finish uploading, so its manifest can list notes that are not there
yet. Either way the prompt is as it was before there were any.

### 4. Two channels, and the default follows the build

- **Stable** reads the latest release.
- **Development** reads both tracks and offers the newer. Just after a
  release, the release is newer than every dev build of its version until the
  next push to `main` replaces `dev`. One track failing does not hide the
  other; the check fails only when both do.

A user who never chooses gets the channel of the build they installed. Choosing
is stored under `app_update.channel`.

Ordering is by version, then a release above every dev build of the same
version, then dev builds by build number. That is the order CI produces them
in ([0014](0014-build-identity.md)): a dev build of `0.18.2` is a build *toward*
`0.18.2`. A `local` build has nothing a published one is newer than, so it
never checks.

### 5. The handoff: verify, start the installer, close

1. Download the release's Windows download - since §9 the one file, which
   opens the window below and runs the setup inside it - to
   `%TEMP%\qunleashed-update\`, under a name of this attempt's own: one that
   gave up may still be running from its file. A 404 here means the
   release was replaced since the check - `dev` is, on every push - so the app
   checks again and offers the build that replaced it. When checking again
   finds the same file, the release lists a setup that is not there - an
   upload still running, or one that failed after `SHA256SUMS` went up - and
   the update fails with a warning.
2. Compute its SHA-256 and compare it with the line in `SHA256SUMS`. A
   mismatch deletes the file and fails the update.
3. Remove the last update's `setup.log`, so a setup that dies before it
   opens its own is not reported with an old one, and write
   `pending-update.txt` beside the setup, naming the version.
4. Create `update-window-<attempt>.ready` beside it and start it detached,
   with
   `--update --app-pid=<pid> --log=<file> --ready=<that file>`
   (`lib/services/windows_setup/switches.dart`). No argument starts with `/`,
   so the download runs the app - unpacked into a folder of its own, removed
   once it exits - and the app opens its window at "Updating qUnleashed…",
   with a progress bar and a line saying it opens again by itself. Once the
   window's first frame is drawn it deletes the file, and runs the setup
   beside it with
   `/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /CLOSEAPPLICATIONS /WAITPID=<pid> /RELAUNCH=1 /LOG=<file>`.
   When the setup went through, the window closes: the setup has started
   the new version. A setup that failed, or did not run, is shown in the
   window with Close and Retry - there may be nothing else on screen, since
   a setup that fails before its own code runs starts nothing again.
5. Wait for the file to go, then close through `windowManager.close()`, the
   same graceful path as the window's close button: the Flipper is
   disconnected and telemetry flushed. Until then the app says it is
   installing, so the screen is never empty. If closing fails, the setup's
   own wait runs out and the Restart Manager closes the app instead, so the
   screen stays on "installing".

The file is a claim, the same as the uninstall's (§9): whichever side deletes
it first has the update. The app gives up by deleting it itself - after 60
seconds, which the unpacking of the whole app under an antivirus can come
near, or at once when the download writes into it that the window ended
without taking it, or could not be unpacked or started. It then stays open,
shows the update as failed, and removes the note, since nothing was
installed. A window that comes later finds the file gone and closes without
installing. Both sides try a held file again for two seconds. Only one held
past the app's tries, and let go before the window's run out, lets both go
on - the app saying the update failed, and saying the file was held, and the
window installing all the same, the Restart Manager closing the app for it;
held past the window's tries too, the window closes without installing.
The window never falls back to running the app it unpacked, which would put
a copy that disappears when it exits beside the old one. Each attempt
downloads to, and waits on, a file of its own, so a window still coming
from one that gave up cannot take a later attempt's. The app's start
removes old downloads but never a ready file, which may be the claim of an
update another copy of the app is waiting on.

From #551 until this window, 0.19.0 dev builds passed the setup's switches
to the download itself, and the setup ran with nothing on screen until the
app came back; the download still takes them, for winget and for those
builds.

`/WAITPID` and `/RELAUNCH` are this installer's own parameters (`[Code]`).
The installer waits up to 60 seconds for the process to exit before it
touches a file, and relaunches only when asked *and* silent. A winget install
passes neither, so it waits for nothing and launches nothing.

A setup that fails after the app has closed is shown in the update window,
with the end of its log and Retry; a close asked for while it ran does not
take the failure off screen. Because the window asks for a relaunch, the
setup's `DeinitializeSetup` also starts the app either way, once its own code
has run: the new version after an install that went through, the copy
already installed after one that did not. A setup that fails before its own
code runs starts nothing, and the window is then the only account. When
there is no whole copy to start - or,
after a failed update, the setup stopped before it knew the install folder -
or Windows will not start it, a message box says whether the install went
through (`UpdateDidNotStart`) or not (`UpdateDidNotFinish`), and names the
setup's log and the release page. The copy that starts reads
`pending-update.txt`: if it is older than the version the note names, or
the note names no version, the update did not take, and the app warns with
the end of the setup's log. If the check that follows offers any newer
build, the screen shows the update as failed. The note is removed once read,
as far as it can be; one that cannot be read stays for the next start. So
only the first copy a failed update starts reports it: after a Retry fails
too, the window is the account.

A portable copy, one without the marker, is never replaced in place. It is
offered the release page instead.

What the hash check protects against is a truncated or corrupted download, not
a compromised release. `SHA256SUMS` is published by the same job as the setup
it describes, so anyone who could replace one could replace both. Signing is
what closes that, and is not part of this decision.

### 6. Where the user sees it

Settings → App updates: the installed version, the status, the channel, and
the update button (or the release page for a copy that was not installed). At the foot of the desktop rail, pinned outside the
destinations' scroll, a button filled with the accent colour appears while a
newer build is known, and shows a progress ring in place of its icon while the
update downloads and installs. It opens a prompt with the same update button,
so the update runs from any screen without leaving it - the badge, then Update
and restart - and the App updates screen is behind the prompt's Settings
button. A background check never shows "checking", and a background failure
never replaces an update already found with an error. Nothing opens by itself:
a prompt that appears unasked would land in the middle of a Flipper operation.

### 7. winget (not yet done)

Two steps need a maintainer, and a third follows from them:

1. **The first submission is manual.** A pull request to
   `microsoft/winget-pkgs` adding `DarkFlippers.qUnleashed`, made with
   `wingetcreate new` or `komac new` from the stable setup's URL. Manifest
   points: `InstallerType: inno` and `Scope: user`. No custom switches: winget
   runs an Inno setup silently, and a silent one closes a running copy by
   itself. A moderator reviews the first one by hand. Since §9 the installer
   URL is the one download, which a tool inspecting it sees as a plain
   executable rather than an Inno setup, so the manifest states `inno` itself;
   every switch winget passes for that type starts with `/` and reaches the
   setup unchanged. Its uninstall runs the entry's `QuietUninstallString`,
   which is silent, so winget is never shown the app's uninstall window.
2. **A token.** Komac opens its pull requests from a fork of `winget-pkgs`
   under the token's account. That means a classic personal access token with
   `public_repo` and a fork of `winget-pkgs` on that account, stored as a
   repository secret.
3. **Then the job.** A `komac update` step in `auto-release.yml`, run for
   stable releases only. It has to be *in* that workflow. The release is
   published with `GITHUB_TOKEN`, and events caused by `GITHUB_TOKEN` do not
   start other workflows, so a separate `on: release` workflow would never run.

Dev builds stay off winget. Every push to `main` deletes the `dev` release and
its files, so a manifest pointing at one would be a 404 within hours.

### 8. Windows only, for now

The check would carry to macOS and Linux with one change: `ReleaseAsset` and
`ReleaseManifest` read only the `_windows_x64` file names, so the feed would
have to learn each platform's. Apart from that and `WindowsInstaller`,
nothing in `lib/services/app_update/` is Windows-specific. It stops at
Windows because only there does it finish the job: elsewhere it
could only send the user to a release page. A macOS update in place needs a
signed and notarized app to hand over to, which this project does not ship,
and Linux has an AppImage, a tarball and distribution packages, each updated
its own way. Turning the check on for them, with the release page as the only
action, is a one-line change to `AppUpdateController`'s platform test when
someone wants it.

### 9. One download, with the setup inside it, and the app's own windows

*Added 2026-12-06 (#538).*

A release carries one Windows file, `qunleashed_<version>_windows_x64.exe`.
It is the self-extracting launcher the portable EXE always was
(`windows/packaging/launcher.cs`), and the ZIP it carries now holds the setup
beside the app, as `qunleashed_setup.exe`: not `setup.exe`, which Windows'
application compatibility shims to load DLLs such as `version.dll` unsafely,
as Inno Setup warns (#863).

- **Started with a switch** - any argument that begins with `/` - it
  unpacks only the setup, runs it with the same arguments, waits, and exits
  with its exit code. That is how winget (§7) and the release job's smoke
  test drive it, so to both the download *is* the Inno setup. It shows
  nothing, unless it cannot run the setup at all and `/RELAUNCH=1` says the
  app has already closed - the update of a dev build from before the update
  window: then a message box is the only one left to say so.
- **Started with `--update`** - the in-app update (§5) - it unpacks the whole
  app into `%TEMP%\qunleashed-setup-<guid>`, starts it with `%TEMP%` as its
  working folder and the same arguments, waits, and removes the folder. The
  app opens its window at "Updating qUnleashed…". When the window ends
  without taking the update, or the app cannot be unpacked or started, the
  download writes why into the file the updating app waits on, which then
  shows the update as failed. When the app could not be unpacked or started
  and the updating app has already stopped waiting, a box says so
  instead.
- **Started any other way**, it unpacks the app to
  `%TEMP%\qunleashed-self-<hash>` and starts it, as before. A later start
  checks that every file it unpacked is still there at its size, and puts
  back those that an antivirus or a cleaner took. One that cannot be put back
  does not stop the start: when the app then fails, a box names it, and
  without `qunleashed_setup.exe` it opens with no window to choose in. The
  app finds `qunleashed_setup.exe` beside itself - nothing else puts one
  there - and, between `_initCore` and `_runApp`, opens a small fixed window
  in place of itself
  (`lib/pages/windows_setup/setup_window.dart`), in the app's theme and
  language under the About screen's header:
  - nothing installed: **Install**, Just run, Cancel;
  - an older copy, or one whose version cannot be compared: **Update**, Just
    run, Cancel;
  - this version or newer: **Open qUnleashed**, Reinstall, Just run, Cancel.
    Open starts the installed copy and ends this process; Reinstall installs
    this version over it, whichever is newer. When that copy will not start -
    its snapshot is missing when the window opens, or Open finds it missing
    or Windows refuses it - the window says why and offers **Reinstall**,
    Just run, Cancel.

  An installed copy never asks: it has no `qunleashed_setup.exe` beside it,
  and its §1 marker rules it out even if one appeared there.

  Install runs the setup silently with `/CLOSEAPPLICATIONS` and waits, then
  offers to open the installed copy. Just run starts the app in the same
  process, for that start only: the next start of the download goes through
  the choice above again. The installed copy is read from the uninstall entry
  (`InstalledCopy`), not from §1's marker, which only says whether *this*
  copy is installed.

  **Amended 2026-12-08 (#581): Just run is no longer remembered.** 0.19.0
  dev builds left a marker beside the unpacked executable so that download
  stopped asking, which left a double-click on that version no way to
  install it short of clearing `%TEMP%`: the copy it starts is portable and
  cannot install itself, and the same file, even downloaded again, reuses
  the folder named for the file's hash, with the marker still in it. The download is the installer, and whoever
  starts it is choosing. The cost: the window's size and place are kept only
  for a run whose first window is the app's (`ShowFirst` in
  `windows/runner/flutter_window.cpp`), so the app run this way opens at the
  default size every time.

  **Amended 2026-12-08: an installed copy of this version or newer no longer
  starts without asking.** Dev builds of 0.19.0 before this started that copy
  and ended, with no window of the download's own, so the download of the
  version already installed - or of an older one - could not install over it:
  such a copy reached the window only when it failed to start. It now asks
  like every other start, for the same reason as above, with Open as the
  button Enter presses, since opening is what that double-click most often
  wants. The text above Reinstall says that an open copy is closed first.
- **Uninstalling goes through the app too.** Inno's uninstaller, started from
  Windows and not silently, creates a file, starts `qunleashed.exe
  --uninstall --ready=<file> --uninstaller=<itself>` (`InitializeUninstall`)
  and waits up to 20 seconds for the app to delete that file, which it does
  once its window's first frame is drawn. Then it ends, before anyone can
  answer the window. When the file stays - a copy that crashes or hangs on the
  way - it deletes the file itself, retrying for two seconds when something
  holds it, and goes on with the stock uninstall, so a broken copy can always
  be removed. Whichever delete comes first wins, so a window that opens later
  finds the file gone and closes rather than stand beside the stock
  uninstall; only a file held past the retries lets one stay. It watches the
  file, not the process: a copy that dies at once still costs the whole
  wait. The window asks whether the app's settings and cache go too - off by
  default - then runs the
  uninstaller that started it again with `/FROMAPP=1 /SILENT /WAITPID=<pid>`,
  and `/DELETEDATA=<list>` when asked, and closes. It is told which
  uninstaller rather than looking beside itself, because in a folder another
  Inno setup used first that is `unins001.exe` or later, and `unins000.exe`
  there is the other program's. The uninstaller waits for it, removes the
  app, then deletes what the list names. The app writes the list because it
  knows its own folders
  (`appDataToDelete`); the uninstaller does the deleting because the app holds
  the crash reporter's database open until it exits. What the list holds is
  the support folder, `%APPDATA%\com.darkflippers\qUnleashed`, and the
  files and folders the app left in `%TEMP%`, every one named `qunleashed…`.
  **Never the user's own files**: the app keeps them in a folder named
  `qUnleashed` wherever they go - the folder the user chose, Documents, or
  the support folder when Documents would not open - so every folder of that
  name inside what would go is kept, and nothing on the list is, holds or is
  inside one. That covers a folder chosen before and since replaced, which
  nothing else remembers, and one whose choice cannot be read. The folders
  the app would use today are kept as well, for where a name cannot tell:
  the files folder is the support folder itself, or holds it. What holds a
  kept folder is listed by what is in it, the same way down. A link named
  `qUnleashed` - a files folder moved elsewhere and left as a junction - is
  kept like a folder, and never followed. A window that cannot open does not
  start the app instead: it ends, and the uninstaller goes on by itself. A
  silent uninstall - winget, a script - asks nothing and keeps everything,
  as it always did.
- **The app's window rather than a branded Inno wizard.** Branding the wizard
  would have been an hour's work. The app's own window is what ChameLab does
  and what was asked for: one design, in the app's theme and language. The
  stock wizard still appears for anyone who hands the download a switch that
  is not a silent one.
- **What only a build needs stays out.** `*.pdb`, `*.lib` and `*.exp` are
  excluded from the download and the setup alike; nothing loads them.
- **Every pull request runs the launcher over a stand-in for the app**
  (`windows_launcher_test.ps1`), and so does the release job before it builds
  the download: both ways of starting the app, and what is put back.
- **Every pull request runs `windows.ps1` past its Flutter call**
  (`windows_build_test.ps1`), with a stand-in Flutter and an Inno Setup the
  real ISCC checks: its refusals on the build - a missing library, runtime DLL
  or PDB, a build-only file in the ZIP - and `qunleashed.iss`'s own are met
  there before a release meets them (#858).
- **The release job smoke-tests the download** (`windows_smoke_test.ps1`) before anything
  is uploaded: install, reinstall with the update's `/CLOSEAPPLICATIONS` and
  `/WAITPID`, a silent uninstall that keeps the data, and the app's uninstall
  call with a list written by hand, which it deletes, removing the install
  folder whole. That the app's own list never names the user's files is a unit
  test (`test/windows_uninstall_test.dart`). By hand only: the windows, which
  widget tests cover but no job clicks through; the hand-over from an
  uninstall started from Windows; the app's own update through its window;
  and `/RELAUNCH`.

The cost is size: the download carries the app twice, loose and inside the
setup, which roughly doubles it. Fetching the setup when Install is pressed
would keep it small, at the price of an install that needs a network.

### 10. The setup registers the Flipper's file types (2027-01-01, #775)

Under "Open with" for every type the app opens but `.txt`. The app is also the
default for an extension no program has, for the user or for everyone, except
`.sub`, which is a subtitle too, and `.js`, which Windows runs. The uninstaller
removes what is ours and leaves that default, which another program may have
taken since. The portable copy registers nothing.

A start with a file gives it to the open window. One that cannot be reached,
because it runs as administrator or does not answer, is passed over, and the
file gets a window of its own. A start without a file still opens a second
window, as before.

## Rejected alternatives (and why)

- **MSIX.** Installing one outside the Store requires a code-signing
  certificate the machine trusts, and this project has none. Its package
  identity also redirects some of the app's own writes into a per-package
  location, which would move where existing users' data is.
- **WiX / MSI.** Per-user MSI is awkward to get right, the toolchain is
  heavier, and winget gains nothing over an Inno installer.
- **NSIS.** Free, and winget knows it too. Inno has the Restart Manager
  built in, and its Pascal `[Code]` section made `/WAITPID` a few lines.
  ChameLab already uses it, so one pattern serves both projects.
- **Squirrel / Velopack.** Each brings its own update runtime into the
  process and its own release layout. Both are worth having for delta
  updates, which an app this size, updated a few times a week, does not need.
- **The GitHub releases API for the feed.** See §3: a rate limit shared per
  address, for information the checksum list already has.
- **A helper copy of the app that waits and then runs the installer**
  (ChameLab's approach). The installer can wait for the PID itself, so the
  waiting stays out of any process of ours. The update window (§5) is such a
  copy all the same, and it was taken for what the installer cannot do -
  show that an update is under way - not for the waiting, which is still
  `/WAITPID`'s. The same holds for ChameLab's uninstall helper, a copy of
  the app in `%TEMP%` that stays to show the result: the uninstaller waits
  for the app's PID (§9), and its own progress window shows the rest.
- **An uninstaller that waits for the app's window and acts on its answer.**
  The hand-off would then leave two uninstallers alive over one
  `unins*.dat`, which Inno Setup does not provide for. The first waits only
  until the window is up, and ends before it can be answered; the app starts
  a second.
- **An uninstaller that hands off without waiting at all.** It cannot tell a
  window that opened from a copy that crashed on the way, so a broken copy
  could never be uninstalled.
- **An app that creates the file rather than deletes it.** The uninstaller
  could then not take back a wait it had given up on: a window that opened
  after the 20 seconds would stand beside the stock uninstall, and answering
  both would run two uninstallers at once. A file each side deletes is one
  only the first can delete.
- **A folder outside `%TEMP%` for the download's unpacked copy, or a fresh one
  at each start.** An antivirus takes files from any folder, and elsewhere no
  cleaner would ever remove the copies of older versions. Unpacking at each
  start writes a hundred megabytes and shows nothing meanwhile.

## Consequences

- **The `AppId` GUID in `qunleashed.iss` is permanent.** A different one is a
  second product: it installs beside the first, keeps its own uninstall entry,
  and to winget is a package nobody has.
- **Every Windows build from now on ships a setup.** The release job sets
  `QUNLEASHED_REQUIRE_SETUP`, so a runner without `ISCC` fails the job instead
  of publishing a release the in-app update cannot use. Locally the setup is
  skipped with a warning.

  **Amended 2026-12-06 (#538):** `ISCC` is required on every machine that
  builds for Windows, and the switch is gone. The setup is inside the one
  download now, so a build without it has nothing to install with.
- **Releases before this one have no setup.** Someone running an older
  portable EXE is pointed at the release page. They have to install once by
  hand, and from then on the app updates itself.
- **The installer is unsigned.** SmartScreen warns on a manual first install
  of a download it has not seen often. An in-app update downloads without the
  browser's mark-of-the-web, so it should not be prompted; that is untested
  until the first dev build with a setup can update to the next. Whether Smart
  App Control on Windows 11 blocks an unsigned setup has not been tested.
- **The app's data is not in the install folder.** Settings and documents
  live under the user's profile (`path_provider`), so replacing
  `%LOCALAPPDATA%\Programs\qUnleashed` wholesale loses nothing. Anything that
  starts writing next to the executable breaks this.

## Migration: what happens to legacy code

Nothing is replaced. The self-extracting EXE and the raw ZIP stay, for people
who want a portable copy, and the update screen treats them as such.

**Amended 2026-12-06 (#538): replaced after all.** The raw ZIP and the separate
setup are gone from the release; the one download is the portable copy, through
Just run, as well as the installer. Releases before 0.19.0 keep the files they
were published with. Their portable EXE has the one download's name, so the
check reads it as one, but no copy that has the check is older than 0.19.0, so
none is ever offered it. The dev builds published before this change look for
a `_setup.exe` that new releases no longer have, so a copy installed from one
is sent to the release page once, installs the one download by hand, and
updates itself from then on.
