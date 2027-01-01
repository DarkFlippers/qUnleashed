# 0013. Sentry is the second channel, wired into the chokepoints that exist

Status: Accepted (2026-10-09), amended 2026-12-24, 2026-12-25, 2026-12-27,
2026-12-29 and 2026-12-30.
**Nothing is reported until the user has answered**, in a window that blocks and
is shown to everybody once. After an **Allow**, reports are sent automatically.
#705.

**Replay is built, uploaded on errors only.** §1's decision, with §6.4's gate
opened rather than stepped over: `onErrorSampleRate` is 1.0 behind the second
switch and `sessionSampleRate` is a flat zero.

**"Errors only" is the upload, not the capture**, which §8 has said all along
and this block briefly said the opposite of. `onErrorSampleRate` above zero
makes `replay.isEnabled` true, and `replayStarted` starts the recorder
unconditionally - `replayIsBuffering` only withholds the replay id from the
scope. So the screen is captured continuously into a ring buffer the native
SDK discards unless a failure arrives. The first one sends the last 30 seconds
of it and then everything that follows, until the session ends or an hour is
up; no option sends only the buffer. What makes that acceptable to offer
is that the masks in §6.4 run **at capture time**, so the buffer never holds
card bytes, a key, a capture or a location to begin with - and that §6.4 looks
after what a masked one could still be told from; what makes it honest
is that `diagnosticsReplaySubtitle` and §1's notice both say so in those terms,
rather than letting a user infer "errors only" means "recorded only then".

The session rate is zero by decision and not by omission. What it would add is
not more recording - that is already happening - but whole sessions **leaving**
the device, into the same cache measured discarding error events under load
(`client_discard`/`cache_overflow` on 2026-10-11, two of the three errors
captured that day), buying nothing the buffered minute before a failure does
not already carry.

**Replay is Android and iOS 17 only.** `ReplayIntegration` gates on
`supportsReplay`, so the four desktop targets and web record nothing whatever
the rates say; below iOS 17 it would, and §6.4 has why it may not. The Diagnostics row is therefore dropped on those platforms
(`DiagnosticsSettings.replaySupported`), which is the same judgement that
drops it when sharing is off: a switch that does nothing is worse than no
switch, and here it also promised a recording that never happens. Restarting
the SDK for a rate no recorder will read is gated on the same flag - on
Linux `Sentry.close()` is a synchronous FFI call that cannot be interrupted,
and on Windows a close of up to five seconds on a worker.

Phase 1 is built and **an event has been seen to arrive**: a forced Dart
error from a local Windows build reached `dark-flippers` as
`qunleashed@0.15.0-local` in environment `local`, through the `guarded` hook,
carrying the operation's label. One of the five platforms, so the phase is not
done - but the path exists rather than merely compiling.

`lib/services/telemetry/` is the only place in `lib/` importing the SDK, held
by `test/sentry_import_guard_test.dart`; `Telemetry.start` runs in `_initCore`
on both entry points and never throws; the Diagnostics switch and §1's
window are on screen; `guarded` failures arrive as issues, fingerprinted;
§6.2's scrubber runs on everything sent; and CI passes the DSN and uploads
debug files under the release name `derive_version.sh` derives.

**Phase 2 is built.** Sentry Logs take `LogService`'s kept entries through
`keptSink`, with `caught` at info as §5 asks; flipperlib's commentary is
breadcrumbs and the level pin rises to `info` while somebody is listening; the
registry's routes are named and `SentryNavigatorObserver` turns them into
transactions; `tracesSampleRate` is 1.0 per §8; every `AppHttp` request is a
span; a ufbt `error` or `critical` now reaches the log rather than only the
Assembler console; and `traced` covers all six operations §2 names, plus the
ufbt job.

**Phase 3 is built apart from the flipperlib observer.** Replay is on for
errors with §6.4's surfaces masked by type, the second switch is on the
Diagnostics screen, and `SentryScreenshotWidget` wraps the app at `runApp` -
without it the recorder finds no render object and skips every frame after one
log line that release builds do not carry.

`SentryScreenshotWidget` and **not** `SentryWidget`, which every SDK example
reaches for. `SentryWidget` also mounts `SentryUserInteractionWidget`, which is
what `enableUserInteractionBreadcrumbs` and `enableUserInteractionTracing`
need - both default true. That would have added a breadcrumb source §4 says
does not exist ("breadcrumbs come from flipperlib only"), carrying a ten-deep
list of ancestor widget labels that §6.2's scrubber does not reach, since
`scrubEvent` goes one level into breadcrumb data and a list of maps is two, and
the app keys rows with file names and `/ext` paths. It would also have added a
`ui.action.click` transaction per tap at `tracesSampleRate: 1.0`, on all six
platforms - the same envelope pressure this document uses to justify
`sessionSampleRate: 0`. Both flags are pinned off in `options.dart` so a later
swap back to `SentryWidget` costs a failing diff rather than reopening either
quietly.

**Metrics are wired, as two counters.** §2's USB row is one, and its
`classifyConnectError` row the other: a kind the classifier knows becomes
`device.connect.failed`, carrying the kind, the transport and whether the app
dialled or the user did, plus a breadcrumb in a `connection` category of its
own. An unknown string over BLE goes the other way, to an issue fingerprinted
on that string with device identifiers taken out of it - so the list is one
entry per unlearned string rather than one per Flipper, which is what makes it
the classifier's to-do list. The identifier rule stops at twelve characters and
not eight, because eight merged two Windows HRESULTs into one issue and the
second cause would never have been learned.

`connectFailureSink` is the fifth hook `_wireSinks` installs, and it is filled
from the `catch` of every connect attempt the app makes rather than from one
place: the picker's scan and its two dials, the CLI page's channel and
`LinkService`'s CLI restore, both auto-dials, and the home-screen widget's cold
link - which reports at all only because `Telemetry.start` runs in `_initCore`
rather than `_runApp`. **Not** from `showConnectionFailedDialog`, which looks
like the chokepoint and is not: it is skipped when the widget is gone and no
auto path reaches it. And not from `AutoConnectHintCard`, which classifies
inside `build`, where a report would fire on every rebuild (#135/#136).

**A cancel is not a failure, and one path had to be taught that.** `connect`
and `_open` set an activity, so `disconnectDevice` marks the key cancelled and
they swallow the abort; the remembered-BLE dial goes straight to
`connectBleAddress` and sets none, so flipperlib's own `BLE connect aborted`
arrived in `_autoDial`'s catch like any other failure - and being a string no
needle matches, it filed an issue per cancel in the list above. `_autoDial`
now checks `_userDisconnectedKey`, the same signal `_maybeAutoConnect` refuses
to re-dial on. A review caught this; no test would have.

Two gaps worth knowing rather than smoothing over. A counter that does not
fire reads as a zero, so the two windows where the hooks outlive a live hub -
a `_tearDown` whose close threw, and the replay-switch restart this document
already calls a blackout - show as *no connect failures* rather than as a gap.
And the SDK swallows its own send failures into `options.log`, which is gated
on `debug`, which is `LogService.printing`, which is false in a release build:
a dropped metric is recorded nowhere but Sentry's own client reports. An
`options.logger` bridge into `caught` would fix that for every channel at
once and is not in this phase.

What is left of the phase is the `FlipperRpcObserver` PR in flipperlib, §3.

Two things about it are uncomfortable and are written down rather than
smoothed over. Masking by widget type means
`telemetry/options.dart` imports three pages for their types, pointing a
service at the UI; the alternative, `SentryMask` in the pages, puts the SDK
outside this folder and breaks §2. And the first version of this shipped with
two surfaces masked when seven needed it - see §6.4, which now states the rule
rather than only the list.

Owed and not in the phase table: §3's submodule commits as release commits
rather than event tags. The Android R8 mapping is no longer among them - the
Sentry Android Gradle Plugin mints its UUID in `android/app/build.gradle.kts`
and `upload-debug-symbols` sends it, #343. Facts last checked against the tree
2026-10-17; git holds how the decision got here.

Build identity — release, channel, commit — is its own decision,
[0014](0014-build-identity.md). This one consumes it.

## Context

The app has one route from "it failed" to a bug report, and it runs through
the user. `LogService` says so in its own doc: errors and warnings are kept in
a bounded history because "there is no second channel: no crash reporting",
and `LogSettingsPage` is "the only route from 'it failed' to something a bug
report can carry". Someone has to notice, open Settings → Log, copy, and paste
into an issue.

Some failures cannot take even that route. The MIFARE recovery (`lib/modules/cpp`,
including the `nfc-tools` submodule), libusb in the DFU path and libserialport
are native code behind `dart:ffi`. A fault there ends the process, and the
history it would have been written to goes with it.

The project is in Sentry's open-source programme, which bills as a Sponsored
Business plan. Its quotas are far above what the app produces — §8 has the
figures.

One SDK, `sentry_flutter`, covers all five shipped platforms:

| | Dart errors | Native crashes | ANR / hangs | Crash-free rate | Replay |
|---|---|---|---|---|---|
| Android | yes | Java + NDK | yes | yes | yes |
| iOS | yes | yes | yes | yes | yes |
| macOS | yes | yes | yes | to verify | no |
| Windows | yes | Breakpad | no | no | no |
| Linux | yes | Breakpad | no | no | no |

Windows and Linux have no offline cache either: an event raised without a
network is lost.

What constrains the shape more than the SDK does:

- **`_initCore` must never throw**, and it runs on two entry points.
  `SentryFlutter.init` throws `ArgumentError` on a null DSN.
- **The app already funnels failures.** `LogService` keeps every error and
  warning; `guarded()` names every future nobody waits on; the uncaught
  handlers catch what nothing else does; `classifyConnectError` sorts BLE
  failures into kinds. Each of these took a sweep to get right
  ([0008](0008-swallowed-errors.md), #23, #89, #103).
- **Submodules are other repositories** and are not to take a dependency on a
  vendor SDK.
- **What the app handles is sensitive**: card dumps, MIFARE keys and UIDs,
  Sub-GHz captures, GPS, Flipper names, file names, and a map API key inside
  tile URLs. `LogService._redact` exists because a log is pasted into public
  issues.

## Decision

### 1. Nothing before an answer; after a yes, sent automatically

Reversed twice; the dates and both arguments are in Rejected alternatives,
under **Reporting on by default, before asking**.

**Nothing is sent until the user has answered.** `diagnostics.consent` has
three states and one key: absent is a question nobody has answered, `true` and
`false` are the two buttons. Absent sends nothing and is asked at the next
launch. After an **Allow** there is nothing more to do: errors and crashes,
Sentry Logs, traces and metrics go as they happen.

**The gate is in `Telemetry.start`, not at the call to it.** Every path that
starts reporting goes through there, so `widgetMain()`'s isolate - which has
no user to ask and no window to ask in - is covered with no code of its own:
it reports nothing until the app has been opened and answered, and reports as
before from then on. A crash in a widget session before that answer is one
nobody hears about. `Telemetry` listens to the setting from the moment it is
constructed, so the answer itself starts the SDK, in the same launch.

**The window blocks.** No swipe, no tap outside, no Back; two buttons of the
same size, **Allow** and **Don't allow**. It is a decision with two outcomes,
and a third way out would be an answer nobody gave. **Only a tap is an
answer**: a window that goes away without one - the process killed, a route
popped from above it - is asked again. The answer is stored at the tap and not
at **Continue**, which only closes what is by then a confirmation.

**Everybody is asked, once**, whatever they had told the notice before it. That
one said sharing was already on, so neither leaving it nor turning it off
answered this question. The keys it used, `diagnostics.share_logs`,
`diagnostics.notice_shown` and the recording's `diagnostics.share_replay`, are
left on the disk, and no yes in them can start anything now. One no is still
read: a recording turned off in Settings then is offered turned off here.

The window says what is sent, what never is, that it can be changed in
Settings, and links the privacy policy, which About links too. It is raised
from `AppShell`'s first frame, which is on the `_runApp` path and nowhere
else: not from `_initCore`, which must never throw and has no UI.

One switch moves the same key afterwards: Settings → Diagnostics, **Share logs
with developers**. Turning it off calls `Sentry.close()`, which also shuts the
native SDK and the handlers; turning it back on starts it again. One switch
and not one per category, because "performance" and "metrics" as separate
controls are a distinction nobody can act on - the same data in a different
shape, neither of them the screen - and every extra switch is friction that
buys no privacy the first one did not.

**The recording has a switch of its own**, in the window and in Settings,
Android and iOS only. Separate because it is the one category whose cost a
user can feel - §8 is the detail, and the short of it is that buffer mode
records all the time and only *uploads* on a failure, so about +13% CPU and
+5% memory on Android and +6% CPU on iOS is paid by every session, not by the
ones that go wrong. Somebody who wants crashes reported and does not want that
should be able to say so without losing the first switch; that is a real
choice, where "performance" against "metrics" was not.

**It starts on in the window**, as #705 asked for, except for somebody who had
turned the recording off in Settings before there was a window: being asked once
more must not undo that. `diagnostics.share_replay` was written only when that
switch was moved, so a `false` there is somebody's no - and where the store did
not open to say, the switch starts off as well.

Nothing is recorded or sent before **Allow**, the row says in its own words what
a recording is, and one tap on it turns the recording off. After **Allow** the
window says whether the recording is on. **The switch is on the screen whenever
Allow is**: its row does not scroll with the rest, and where height is short the
picture is halved for it, or left out. Before that, a 360x640 phone and any
phone on its side had **Allow** on the screen and the switch below the fold.

It was built starting off, for one day, and the case for that has not gone
away. The footing is consent, and the EU's court held that a pre-ticked box is
not consent (Planet49, C-673/17) - in a case that also had a button to press
next to the box. **Decided on 2026-12-25 with that risk known and accepted**:
the price of starting off was fewer recordings. If it is challenged, what moves
is `DiagnosticsSettings.offerReplay`, which the switch starts from, and the rest
of §1 stands without it.

**Don't allow** stores it as off, whatever it showed, so turning sharing on in
Settings a month later does not start a recording along with it.

A yes does not lower the stakes on the masks in §6, and §6's gate holds: the
hex editor and the remote-desktop screen are checked in a recorded replay
before replay ships at all, and it ships to a `dev` build first. An unmasked
card dump leaving a device is the one failure in this ADR that cannot be taken
back.

~~The Log screen stays, and so does Copy. It is the route for anyone who turns
sharing off, and the history it shows is the same text Sentry receives.~~
There is no "send this now" button: sending is not something the user does.

**Amended 2026-10-10: the Log screen goes, and so does the history behind
it.** The struck sentence was wrong, and wrong in a way worth leaving visible
rather than editing out, because it is the kind of wrong that ships: it kept a
whole mechanism alive on the strength of a reader nobody had checked for.

Sentry is *the* channel, not a second one. The in-memory history was built
because there was no other, and keeping it alongside Sentry means two
mechanisms with two scrub levels, two notions of what a repeat is, and 172
test assertions pinning the one that no longer has a consumer. The route it
preserved - a user notices, opens Settings, copies, pastes into an issue - is
the route this ADR exists to replace. Preserving it "for anyone who turns
sharing off" is preserving the manual fallback for the 1% who opted out, at
the cost of the 99% path being the simpler one. (Those shares were the
default's. A question will have more people on the other side of it, and the
conclusion does not lean on the number: a log only its owner can see still
reached nobody.)

What this costs, stated plainly because it is real: **no DSN means no
diagnostics.** In a build with no `QU_SENTRY_DSN`, or with the switch off,
nothing records a failure that the screen in front of the user does not already
name. A developer still has the console. A user has the screen and nothing
else, and if they want to report something they describe it in words. That is
the accepted price.

What replaces it, so the trade is readable:

| Was | Is |
|---|---|
| `LogService.history`, a 500-entry `ListQueue` | nothing; `keptSink` forwards and returns |
| `_remember`'s fold, rendered as `(400×)` | `_isNewLine`, which drops the repeat and renders nothing |
| Diagnostics' log list, Copy, Clear, caution | the share switch, alone |
| `Scrub`'s two levels - on-screen and outbound | `Scrub.outbound`, the only one left |
| `BuildStamp.header`, the copied log's first line | `TelemetryPlan.tags`, on every event |

### 2. One folder imports Sentry, and it plugs into what exists

`lib/services/telemetry/` is the only place allowed to import `package:sentry*`
— a ratchet test on `analyzer`, as [0004](0004-ratchet-not-lint.md) prescribes.
The rest of the app keeps calling `LogService`, `guarded` and the classifier
as it does now.

| Chokepoint | What reaches Sentry |
|---|---|
| `_initCore` | Init, after `LogService.initialize()` and the read of the answer, with its own catch, and only when that answer is a yes (§1). A preference store that will not open is a question without an answer: nothing is sent, and it is asked again. Sentry saves and calls the `FlutterError.onError` and `PlatformDispatcher.onError` it finds, so `LogService`'s handlers going in first keeps both. One init serves `main()` and `widgetMain()`: `promote` reuses the engine. |
| `LogService._emit`, kept entries | Sentry Logs, through a `keptSink` hook in the shape of flipperlib's `Log.sink`. **The first of a run only**: one RPC timeout produces hundreds of identical lines, which is why the fold coalesces them. That coalescing was not visible from `_emit` - `_remember` returned `void` and folded silently - so it has to report whether the line was new. With the buffer gone under §1's amendment the fold *is* that answer, and `_isNewLine` is all that is left of it. |
| `LogService.caught`, §5 | The same `keptSink`, sent at Sentry's **info** level rather than `warning`. The 48 failures a release build keeps no record of today, §5. |
| `guarded(what, …)` | An issue, fingerprinted on `what` and the error type — the best grouping key the app has. |
| `AssemblerController.markLocalFault` | Added after the fact, in the same shape: a `FapToolchainException` - a toolchain binary that is there and would not start, or ran and exited non-zero without printing anything - is an issue through `recordFailure`, which is `guarded`'s own record and sink, once a run - besides the error line `markLocalFault` keeps for it every time, so the first of a run is kept twice. The other local faults are ones the user's machine raises and the user can usually fix - an SDK not downloaded, a binary gone, a `gcc` that says its compiler is (#357), a folder that cannot be read - and stay error logs, which `markLocalFault` writes with what ran when a tool did: dartufbt throws them on unlogged. The case that earned it was a PATH that left Windows' `cc1.exe` without its DLL: a local build failed whenever the app's PATH held no other copy of it, and Sentry had it only as error logs nothing alerts on, on 0.17.2 and 0.18.2. |
| `classifyConnectError` | `unknown` over BLE becomes an issue; every other kind, and `unknown` over USB, is a metric and a breadcrumb. The issue list is then the BLE platform strings the classifier has not learned yet. USB is counted instead because the needles were written against BLE stacks: a USB failure either matches one of the generic ones (`timeout`, `not found`, `unauthorized`) and lands under a Bluetooth-flavoured kind, or matches nothing - and an issue per unmatched string is one per replug, in a list there is no USB vocabulary to learn it into. Giving the classifier that vocabulary is a flipperlib change, §3. A cancel is neither a count nor an issue: a dial the user called off is not a failure. |
| `flipperUsbFaultSink` | Added 2026-12-25 with usb_serial 0.6 (#657), whose drivers can fail where 0.5.2 passed everything for sent. A USB failure on Android with the cable still in - an open, the port's settings, a DTR change, a write, a link that ended by itself, a close that left the Flipper's shell running - is a `device.usb.failed` counter with the operation, the kind and the driver, an error log line, and an issue for the first of its operation and kind in a run, with the size of the write and the times beside the driver's own sentence. Once a run, because a Flipper that stopped taking data fails every reconnect the same way. A cable that is pulled out fails whatever was going on in the same words, so flipperlib waits a second and reports nothing if the device went in it or is not listed after it: then the lines that say the link dropped are breadcrumbs, though a step the drop cut short - an open, the CLI handshake, a device info fetch - may still log an error of its own. It fails them at once, so a call that ran out of its time is reported without the wait: a frozen Flipper is what people unplug. Never the bytes, a file or a name. A USB permission the user did not give is not a failure. |
| `AppHttp` | Hand-made spans. Nothing instruments `dart:io` `HttpClient`, and the map's tile client is left out: URLs and query strings are always sent, and tile URLs carry the Carto key. |

A `traced(name, ...)` helper in the same folder covers the operations a user
waits on: connect, firmware install, file transfer (counting restarts — an
upload restarts after auto-reconnect), app install, DFU and MIFARE recovery
(duration and attack kind only, never keys or UIDs).

All six are wired, plus the ufbt job. `traced` starts its own transaction
rather than a child span, because `SentryNavigatorObserver` finishes a
screen's transaction seconds after the route settles and a two-minute install
would have nothing left to attach to. DFU is called from inside an install, so
it arrives as a child span of `firmware.install`, and the two durations answer
different questions: was the install slow, and was it slow because it fell back
to DFU.

**An operation is a child of the one that called it.** Amended 2026-12-27, #771.
`traced` asked the SDK's scope what was running, and that scope is one for the
whole app, so an operation that only overlapped another became a part of it. A
child is not counted as an operation, and one still running when its parent
finished arrived as `deadline_exceeded` whatever became of it. In the week
before, 4,083 app installs were counted and 8,749 more were not, nearly all of
them queued behind another. The operation is now a zone value, read by
`operationSpan`, and only what the operation calls sees it. App installs,
firmware installs and connections counted before that change are not comparable
with those counted after it: there are more of each now.

**An app install is timed from when the queue gets to it**, with the wait noted
as `queued_ms`. One that is called off arrives as `cancelled` rather than as a
failure, and one that is called off before its turn is not reported.

**Nobody waits for a report to be sent.** The SDK's `finish` ends when the
report is handed over: to the native SDK on Android, iOS and macOS, which keeps
it on disk and sends it later, and to Sentry itself on Windows and Linux.
`traced` waits for the first and not for the second, or a connection that failed
on a computer that cannot reach Sentry would show its error only when that
request gave up.

**The restart count is the library's own.** `client/api/storage.dart` starts an
interrupted upload again from offset 0 and says so through `onRestart`: once,
or for a firmware install's uploads, which are `persistent`, for as long as
they get further. `test/transfer_restart_count_test.dart` drives the real
library through a fake that drops the link. *Amended 2026-12-26 (#750): it was
read off progress falling back before, which missed a drop ahead of the first
frame.*

**What is deliberately not attached**, because §6 governs this more than the
types do: a build alias, an app alias and a MIFARE card's UID or keys. The
first two are the user's own names for things and no pattern in `Scrub`
recognises one; the third is what §6 names outright. What the recovery reports
is which nonce sources existed and how many units of work the run had.

It gained `trace.failed()`, which §2 did not anticipate: several of these
return a failure instead of raising one - `FirmwareInstaller.install` answers
with a state - so without it every failed install would arrive as a successful
transaction. A real duration with a false verdict is worse than
no transaction at all.

**Amended 2026-12-26: a failed install says why** (#752). In the two weeks
before it, `firmware.install` failed for reasons its span did not hold, and the
only way to them was the log of each session, read one by one. `failure` is now
a name from a fixed list, `InstallFailure`: `link-lost`, `no-answer`,
`usb-write`, `flipper:<status>`, `recovery:<what>` and the rest, and `other` for
an exception the list does not know yet. It is never the error's text, which can hold a
file name or an address, so §6 has nothing to take out of it. `UpdateError` cannot
be built without one, and a test holds the sentences of flipperlib it is read
from to the ones flipperlib writes.
An install ended by the user's own disconnect is `cancelled` and not a failure,
and `recovery` marks one that ran as a DFU recovery, because the two fail for
different reasons and were counted together.

What is **not** an issue: an ordinary `LogService.error`. It carries a string,
not the exception, and many are expected — a timeout, a dropped link. Those
are logs, linked to the trace and the session they happened in.

### 3. Submodules expose hooks; the app owns the adapter

No submodule depends on Sentry. Each says what happened in its own types, and
`lib/services/telemetry/` turns that into Sentry calls.

- **flipperlib.** Errors already reach `LogService` through `Log.sink`; nothing
  changes for them. While reporting is on, `Log.level` is raised to `info` and
  `info` becomes a breadcrumb only, so a crash arrives with "link lost →
  reconnecting → reconnected" in front of it.

  Two things that is, concretely. `attachFlipperlibSink` pins the level to
  `warning` whenever nothing is printing, which is every release build, and
  its doc says why: history gets the transport faults and session failures a
  bug report needs, plus the degraded-but-not-broken class a warning is for,
  and nothing below those. The pin was `error` when this was first written and
  #232 raised it one step, which narrows the gap this closes rather than
  changing its shape: `info` is still unreachable in a release build.
  Reporting raises the pin again, to `info`; it is a change to a recorded
  decision rather than a setting that already allows it, and the pin returns
  to `warning` when reporting is turned off. And the hook belongs in
  `_flipperlibSink`, **before** it calls `_emit` - see the section below for
  why it cannot sit inside `_emit`. Request tracing needs a PR there:
  a `FlipperRpcObserver` constructor parameter on `FlipperClient`, no-op by
  default ([0002](0002-dependencies-are-passed-in.md)), called **synchronously
  inside `callRpcFrames`** at enqueue, send and completion. Synchronously,
  because a span is found through the caller's zone and the queue worker runs
  in another one. `callRpcFramesMulti` is a second door into the same queue -
  it reaches `_requireSessionFor(priority)` directly rather than through
  `callRpcFrames` (`client/client.dart:1342`) - so the observer goes in at the
  session, or in both, or every multi-frame call is untraced.

  Beside `Log.sink` the library has one hook, `flipperUsbFaultSink`, §2. It is
  global too, not a constructor parameter: a switch puts it on and takes it off
  while links are open, and the transport that calls it is made by a `const`
  platform class, which has nowhere to keep one.
- **dartufbt.** No change. `UfbtLogger.addSink` gives the app its events:
  `error` and `critical` go to `LogService.error` — today they reach only the
  Assembler console — and progress `started → finished/failed` becomes a span.
- **nfc-tools** (C, flipperdevices). Covered by native crash capture; needs
  its debug information kept on every platform.

Sentry is told `package:flipperlib` and `package:dartufbt` are the app's own
(`addInAppInclude`), or their frames are collapsed as third-party. Code
mappings point each at its own repository.

### 4. Breadcrumbs come from flipperlib only, and `_emit` is not touched

Decided 2026-10-02, after reading what the alternative costs.

The app's `info` is not reachable in a release build, and not merely quiet.
`info` opens with `if (!infoOn) return;`, and `infoOn` is a `const` derived
from `QLOG`, which defaults to `kDebugMode` - so in a release build the guard
is a const false and the call sites shake out of the binary. There is nothing
there to hook.

Making them reachable means making `infoOn` true, and the levels are ordered:
`infoOn` implies `errorOn`, and `printing` *is* `errorOn`. A release build that
could emit app-side breadcrumbs is therefore a release build that prints
everything to the platform log. That is not a trade worth making for
commentary.

Even in a talking build the hook would be awkward in the obvious place.
`_emit` opens with `if (level == null && !console) return;`, which is #187: five
sites out of six are dropped, and each used to buy a timestamp first. A
breadcrumb hook would have to sit above that return and would reinstate the
stamp, plus a scrub, since a breadcrumb is sent and §6 scrubs everything
sent.

flipperlib is the other way round, which is what makes this decision
available at all. Its `Log.level` is a mutable static and `Log.info` checks it
at runtime - only `debug` and `trace` sit behind the `debugBuild` const - so
raising the level in a release build genuinely produces lines, where the same
move on the app's side produces nothing without recompiling it.

So breadcrumbs have one source: **flipperlib, hooked in `_flipperlibSink`
before it calls `_emit`.** `info` from the library becomes a breadcrumb and is
dropped as it is today; `warning` and `error` keep going to `history`, and
reach Sentry as Logs through the `keptSink` above. The app's own `info` feeds
nothing, which is what it does now.

What that buys is the sequence worth having - "link lost → reconnecting →
reconnected" in front of a crash - at a cost that only exists while reporting
is on, and only for the library's traffic rather than the whole app's.

What it gives up is app-side commentary before a crash. That is the right
trade only while the app's `info` sites are genuinely commentary, which is
exactly the question #103 asks about 48 of them. See the Consequences.

### 5. A third level, `caught`, for a failure worth keeping and not worth alerting on

Decided 2026-10-02. This reverses a rule `info`'s own doc states, so the
reversal is argued rather than asserted.

**Where a log goes today.** `_emit` has two destinations and neither is a file:
`history`, a 500-entry `ListQueue` in memory, and `debugPrint`. In a release
build nothing prints, so `error` and `warn` land in that queue and nothing else
does. The queue dies with the process - which is the FFI case this ADR opens
with - and with a restart, and the one way out of it is Settings → Log → Copy
and a human pasting the result somewhere.

**The gap.** 48 `LogService.info` calls sit inside a `catch` — the figure
`test/log_level_budget_test.dart` is at today, and the remainder after #107,
#108, #110, #111 and #115 took it down from the 117 #103 opened with. Those
sweeps raised the sites that were nobody's second surface, so the 48 left are
the ones the triage ruled *do* have one: the budget file says so area by area,
and says "read through" for all of them but `pages/tools`.

Which is the gap, stated precisely. `info` is not quiet in a release build, it
is absent: `infoOn` is a const and those call sites leave the binary. So for 48
failure paths the *user* is told and no *record* exists anywhere — not the
history, not the clipboard, and after this ADR, not Sentry either. A bug report
about one of them carries a user saying "it failed" and a log with nothing in
it. That is a narrower claim than the one #103 was opened on, and it is the one
this section argues from: the reader who is missing is the developer, not the
user.

**The mechanism already exists.** `_emit`'s two axes are independent, and
`warn` already uses the combination needed: kept in release, printed only in a
talking build. So the third level is one line.

```dart
static void caught(String msg) =>
    _emit('[caught] $msg', level: KeptLevel.caught, console: infoOn);
```

The prefix is what `keptSink` reads to send it as a Sentry log at **info**
level rather than `warning`, so these are searchable without firing the
alerting that `warn` is for. It is called `caught` because that is where it
belongs - inside a catch - and because the distinction from `warn` is the
audience, not the severity: `warn` is a failure somebody should look at,
`caught` is a failure somebody may need to read about later.

**The rule, and it is narrow on purpose.** `caught` is for a failure where the
operation did not do what was asked. Commentary about something merely absent
stays `info` and stays out of the binary.

The quota is not the reason for the narrowness - the open-source programme
allows far more logs than this app can produce. The reason is the person
reading them. Applied to `pages/archive`'s 24 sites, which is the densest
area:

| | `caught` | stays `info` |
|---|---|---|
| `list`, `read`, `write`, `delete`, `mkdir`, `rename`, `appStart` refused | 12 | |
| `refresh`, `syncCategory`, `sync` failed | 3 | |
| `$path is unavailable`, `no hardware name` | | expected absence |
| `md5 check <path> failed`, per file in a sync | | the per-sync summary at `warn` covers it (#194) |
| `read <path> failed`, per file in a sync | | **amended 2026-10-12**, same argument - see below |
| `[Map] location stream`, `[StorageCards] watchStorage` | | stream noise, repeats. **Amended 2026-12-28**, see below |

**Amended 2026-10-12: the per-file `read` in a sync leaves `caught`.** It was
ruled into the 12 above, on the general principle that an operation the user
asked for and did not get is worth keeping. Three days of real volume says the
principle has an exception and this is it: that one site produced 2267 entries
from a single sync, 94% of everything the project sent, because a dead
transport turns one fault into one failure per queued file. The burst
overflowed the SDK's envelope cache, and what the cache evicted was **error
events** - `client_discard`/`cache_overflow` on 2026-10-11, two of the three
errors captured that day. Keeping those lines cost crash reports.

So it takes the `md5 check` row's treatment, for the row's own stated reason,
and the per-sync summary at `warn` carries it - now with a count per distinct
cause rather than one example, since a single `_lastReadError` slot would
otherwise report whichever failure happened to be last. The per-file line also
stops being the thing that notices a sync going wrong at scale: the loop waits
for the session and retries once before giving up, and says so as an outcome.

The general ruling stands for the other eleven. This row is an exception won by
measurement, which is the only thing that should buy one.

**Amended 2026-12-28: neither of the two streams is noise.** Core Location's
"not known yet", the reason the map's own comment gave, never leaves the plugin.
What does is a failure, such as location switched off while the map is open, so
it is at `caught` now, and a repeat folds. `watchStorage` had no failure to log:
flipperlib puts no error on that stream, so the callback is gone. #103

Fifteen of twenty-four. The three excluded kinds are also the only chatty ones,
so the boundedness #110 and #111 argued for is kept rather than traded away.

**What this reverses.** `LogService.info`'s doc says: *"There is no catch-all to
reach for instead. Pick a level at each site."* `caught` is a catch-all, and
that rule was right for its reader - a person scrolling five hundred lines on a
phone, where volume is noise and a wrong level is a line nobody finds. The
reader is what changed. Gathered and indexed, a surplus line costs nothing to
skip and a missing one cannot be recovered at all.

The per-site judgment does not disappear, it gets smaller: not "which of five
levels" but "did an operation fail, or is this commentary".

**The new way to game the ratchet, named before it is used.** Moving a site
from `info` to `caught` lowers `log_level_budget_test.dart` legitimately - the
budget counts failures reported only at a level release drops, and `caught` is
not one. That is the opposite of the anti-pattern CLAUDE.md lists, where the
number falls because a log was deleted. But it opens the mirror of it: moving
*commentary* to `caught` would also lower the number, while putting noise in
front of whoever reads Sentry.

So `caught` gets a ratchet of its own, a ceiling per area, as
[0004](0004-ratchet-not-lint.md) prescribes for anything the project wants a
bounded amount of. Five use `test/ratchet.dart` today - `bare_catch`,
`build_io`, `client_reach`, `log_level` and `unawaited` - so this is the sixth,
and the import guard in §2 the seventh. The sixth is the only one of them whose
number is meant to *rise* - once, as the triage lands, and not after.

**This is worth doing before Sentry exists.** `caught` reaches `history`
immediately, so the 48 become visible in Settings → Log on the next build,
months before `keptSink` is written. The ADR consumes the work; it does not
gate it.

### 6. Privacy is four layers, because no single one covers everything

1. **Not collected:** `sendDefaultPii: false`; no screenshots, no view
   hierarchy; print breadcrumbs off, since `LogService` feeds Sentry directly.

   **Amended 2026-12-20: Windows and Linux reports carry sentry-native's
   installation ID** (#698). On Android, iOS and macOS every event carries
   the native SDK's installation ID: sentry_flutter's
   `LoadContextsIntegration` copies the native scope's user onto any event
   with none, and sentry-android's `serializeScope` and sentry_flutter's
   Swift plugin fill in an ID when that scope has no user. sentry-native's
   binding loads no contexts, so nothing the Dart side sent from Windows or
   Linux carried a user, and in 0.19.0's first day the span user counts
   read 0 on either while 73 launches came in from Windows.

   sentry-native had an ID all along. In 0.16.6, the version sentry_flutter
   9.30.1 builds, it keeps a UUID in `<database>/installation_id` and uses it
   as every session's distinct ID. Since 0.14.1 it also fills it in as
   `user.id` on its own reports whenever their user has no `id`, and its
   global scope starts with an empty user, so its crash reports have carried
   it all along. `Telemetry.start` now reads that file once the SDK is up and
   sets the same UUID as the scope's user, on those two platforms only. The
   same value and not one of the app's own, because the scope sync hands the
   user to sentry-native's `set_user`, which would replace both the crash
   reports' user and the sessions' distinct ID with any other and count each
   install twice. With this one neither changes. A file that is missing or
   not in that shape leaves what the Dart side sends as it was, without a
   user, and says so at `caught`.

   What this depends on is sentry-native's file format, which its
   `sentry_database.h` documents and which is not a public API: a UUID on
   line 1, the DSN's public key on line 2. The reader checks the UUID's
   shape rather than trusting the file, so a format change shows up as that
   `caught` line and not as something else sent as the user. §7's bump to
   10 was the moment to look again, and to check whether sentry-native had
   since exposed the ID through its API, so the file read can go. 0.16.6
   has no getter for it, and neither has 0.17.8, the version 10.10.0
   builds, whose file is the same two lines. One for the scope's user would
   not do either: the ID
   is added to each event and never stored there. Set from Dart on
   Android, iOS or macOS a user would replace the native one, which is why
   the list is two platforms and not five.
2. **One scrubber, client-side.** `_redact` moves to `telemetry/scrub.dart`
   and gains file names under `/ext` and `/int` (the extension survives),
   coordinates and URL query strings.

   **Amended 2026-12-24: the file names it was missing.** A month of reports
   still held some. A folder with a space in it matched nothing,
   so the file behind it left whole; a comma, an apostrophe or a dot let part
   of a name out; and a copy in the phone's or the computer's own storage was
   not looked at, having no `/ext` in front. A name now runs to what ends a
   path in a message - a colon, a double quote, ` failed:`, the end of the
   line. A file with one of the Flipper's extensions, or a document's or a
   picture's, loses its name in any path, not only the Flipper's; in a URL,
   among the files the app was built with, and where it is one of the
   firmware's own key dictionaries, it keeps it. What is left is any
   other kind of file picked from the phone or the computer, and a name
   logged with no path and no quotes, which loses only its last word, and a
   script logged that way loses nothing - so a call site logs the path.
   Folders stay, as they were meant to. The user's own address goes too, in the
   one sentence that quotes it (`rate limit exceeded for <address>`); any other
   address in a message is the far end's, and stays.

   **Amended: two rules were removed.** It also held known Flipper names and
   long hex runs, and both are gone. A Flipper's name is generated unless its
   owner changed it, and a UID, a key, a MAC or a serial is the thing a report
   about this app has to contain - `recovered <hex> for sector 3` is not a
   report, it is the shape of one. §6.4's masks were opened for the same
   facts in the same change, with one exception §6.4 argues: a recovered key
   and a card UID stay masked in the replay. Everything else - device name,
   serial, BLE MAC, the `device info` dump - is open on all three channels.
   The old arrangement was the worst of both, a screen recording that showed
   nothing beside a log that said nothing.

   What that cost, named because it was not part of the decision: the FAAC
   `fix` is logged in hex by `seed_controller.dart` - `[Seed] searching ...`
   on every run, `[Seed] search failed for ...` when one fails - so that
   identifier now leaves intact. It names a remote rather than opening one,
   and the seed beside it is never logged, only `seed=<bool>`. The old rule
   did not reliably take it either: `toRadixString(16)` drops leading zeros,
   and the rule wanted eight characters with a letter among them.

   **§6.3's server-side rules are the other half and are not changed here.**
   If they still strip long hex runs, a key never reaches a report however
   this file is written, and the amendment is defeated in transit. Checking
   them is a console task, not a code one.

   The scrubber runs before every event, breadcrumb, log and transaction is
   sent - which, since the amendment to §1, is the only place it runs. It is
   applied in the sinks rather than in `_emit`, so the console keeps the real
   path: a
   developer reading their own terminal is not the threat model, and
   `<redacted>` there is a worse terminal for no gain.
3. **Server-side rules for the same patterns,** and "Prevent storing IP
   addresses" on. What Sentry derives from the address before dropping it -
   country, region, city - is kept, by decision (#705): a CDN or an API
   blocked in one country looks like any other timeout without it. So it is
   declared and described rather than scrubbed. Native crashes do not pass
   through Dart's `beforeSend`, and their module paths carry
   `C:\Users\<name>\…` — the Windows launcher extracts into `%TEMP%`.
4. **Replay masks, and two unmasks.** `maskAllText` masks text widgets. The hex editor paints
   card bytes with `TextPainter` (`pages/archive/editor/hex/view.dart`), and
   the remote-desktop screen is a `RawImage` fed the `ui.Image` that
   `remote/desktop/frame_decoder.dart` decodes
   (`remote/desktop/widgets/screen.dart:151`) — not an `Image` widget, so
   `maskAllImages` does not reach that one either. Neither surface is masked by
   anything the SDK does on its own.

   **The rule, which matters more than the list.** `maskAllText` reaches
   `Text`, `EditableText` and `RichText`; `maskAllImages` reaches `Image`,
   sparing root-bundle assets. A `CustomPainter` or a `RenderBox` that paints
   its own glyphs or pixels is none of those, so **every custom-painted
   surface in this app is unmasked until it is named** in
   `telemetry/options.dart`. (`maskAllText`'s own dartdoc says "only `Text`
   and `EditableText`" and is stale; `buildMaskingConfig` is the source of
   truth.)

   This was first written with two rules, for the hex editor and the remote
   screen. A review found five more, and the shape of the misses is the
   argument for stating the rule here:

   - `CodeEditor` (`re_editor`, a `RenderBox` painting through `_drawText`) is
     the editor a user **lands on** - `EditorMode.text` is the default and hex
     is the mode they switch into - so opening `/ext/nfc/card.nfc` shows the
     UID, ATQA, SAK and plaintext key block, and `.mfkey32.log`/`.nested.log`
     show nonce dumps. Masking the opt-in view and not this one was close to
     backwards.
   - `TerminalView` (`xterm`, also a `RenderBox`), where `storage read`, `nfc`
     and `subghz` output lands as raw text.
   - `PlotterView`, which paints the Sub-GHz pulse plot, with the bits,
     histogram and raw RF beside it being the same capture in other forms.
   - `FlutterMap`, which draws every tile as a `RawImage` - so a replay
     recorded the user's own position, auto-centred, with GPS-tagged pins on
     it, while §1's notice promised their location is never sent.
   - `RawImage` itself, as the net under the mechanism rather than another
     inventory only as good as its last reader. It was taken out again,
     because an icon is a `RawImage` in this app and every one came back as a
     box, and is back since the icons vouch for themselves: `QIcon` carries
     `VisibleSurface`, and a raw image nobody vouched for is masked. What it
     caught on its return is the picture under a dragged file, which has the
     file's name on it.

   Masked by enclosing type rather than per surface, and `WidgetFilter`
   stops descending on a mask decision, so a new widget inside any of them is
   covered the day it is written. Rules and not `SentryMask` in the widget
   trees, which would have put the SDK outside `telemetry/`.

   `test/telemetry_lifecycle_test.dart` asserts every rule is present **and
   that it masks rather than unmasks**, with the switch on and off. That
   second half was missing and mattered: `mask<T>()` and `unmask<T>()` both
   append a rule named after the type, so a name-based assertion passed either
   way - a reviewer made that one-word edit and the whole suite stayed green.
   `unmask` is the worst available outcome, because it applies to the subtree
   and short-circuits later rules, so it would defeat `maskAllText` inside the
   hex table too. The assertion now reads `privacy.toJson()`, which is public
   and carries the SDK's own `'mask'`/`'unmask'` description. The rule for a
   `RawImage` decides case by case and has a description of ours, so what that
   one does is `test/replay_masks_test.dart`'s to say.

   **The blanket also made the feature unusable, and that is the amendment.**
   `maskAllText` reaches every `Text` in the app, so the first replays to
   arrive were a rectangle where each button, tab and title had been - five
   minutes of silent video nobody could read. So what the app itself says is
   shown, and that is decided per text and not per widget: `AppText` knows
   every message in `app_en.arb` in the language the app is showing, and a
   `Text` that is exactly one of them - with any numbers in it, in capitals, or
   several joined by a dot - has no mask. A message with a name in it does not
   count, and neither does a bare number, a size or a percentage. An `Icon`
   shows too: a glyph the code picks, and a `RichText` underneath.

   The list of messages is generated and checked in,
   `telemetry/app_text.g.dart`, because the class `gen-l10n` writes cannot be
   asked for its own messages. It holds their names and no translation, so only
   a change to `app_en.arb` moves it: `dart run tool/app_text.dart`, and
   `test/app_text_test.dart` fails until that is run.

   **Only the safe direction is enumerated, and that is the whole argument.**
   Turning `maskAllText` off and listing the sensitive surfaces instead is
   the enumeration this section already rejected once, and it fails the wrong
   way round: a `Text` nobody thought of ships a card dump. Here the same
   oversight is a grey box.

   What is left is a name that is also one of the app's words, a folder called
   `Settings`. `SensitiveText` is on what shows a file, a folder or a signal by
   its name, and `QPageAppBar.titleIsName` says it of a page's title.
   `test/app_text_test.dart` finds a plain `Text` or a title given what the
   code calls a name or a folder. One passed on under another word, as a
   widget's `title`, it cannot see.

   **This replaced a rule for `ButtonStyleButton`**, which showed whatever a
   button held - every `IconButton` too - and stopped the walk there, so a
   `SensitiveSurface` inside one was never reached. The app bar's title, the
   settings and the lists of tools are not buttons and stayed boxes. The title
   could not be shown as a whole, because some pages pass it a file's name or a
   catalog app's.

   `VisibleSurface` stays for what is not the app's own words and has been
   looked at: the side bar and the bottom tabs with their update badge, the app
   bar's device subtitle and `FlipperInfoLine` - so a Flipper's name, its
   serial, its BLE MAC and the rest of `device info` are legible, matching
   §6.2's half of the same decision - the app's own pictures, and the notes of
   a release, of the app or a firmware.

   Recovered MIFARE keys and card UIDs stay masked in the replay although
   §6.2 no longer takes them out of logs, and the reason is copy:
   `diagnosticsShareSubtitle` and §1's notice both promise in as many words
   that keys are never sent. Changing that promise is a translation cycle
   across eight locales, so it is its own task rather than a line in this
   one. **The copy stays, and this is what it now rests on.** The promise
   says "never sent", not "hidden from the recording", so the replay masks
   alone would not keep it - §6.2's half decides it too. It holds by what is
   logged rather than by rule: the recovery tools log a sector and key
   *name*, a path, exception text, or the nonce of one reader attempt, and a
   cuid dictionary filename is still taken by `_flipperExtensions`. What the
   hex rule actually carried away was BLE addresses, serials, the `device
   info` dump, commit SHAs and the FAAC fix.

   **It stopped holding for a while, outside the folder that was measured.**
   #517's dictionary reader, in `lib/services/storage/`, logged a line of the
   wrong width as it stood, and one short of a character is a key in all but
   name; the seed tool did the same with a capture line it could not read, and
   the card reader with a reply it could not read, UID and all. All three now
   say what was wrong and not what it said. Measuring this again means all of
   `lib/`.

   So the sentence is true because of what the app happens to log, where it
   used to be true because a rule enforced it. That is a real weakening and
   it is the reason this paragraph exists: a future
   `LogService.error('[Recover] bad key $key')` makes the sentence false with
   nothing failing. Whoever adds a key to a log body owns rewriting the copy,
   or `Scrub` owns a call-site-scoped rule - a regex over shape cannot tell a
   key from a MAC, which is why the blanket went.

   **What actually triggers a replay upload**, since it is the fact this
   whole amendment turns on: the SDK keys on an event with a non-empty
   `exceptions` list (`ReplayEventProcessor` in 9, `ReplayIntegration` in
   10). A `captureMessage` is not one, and neither is
   a Sentry Log - so `LogService` at any of its three kept levels is
   replay-safe, and the level is never the lever. Two things followed from
   that. *Every* `guarded()` failure uploaded a replay, through
   `_reportGuarded`'s `captureException`, so silencing one call site handed the
   role to the next. And - true in 9, and the reason the lever had to be the
   call itself - `beforeSend` was no backstop: event processors ran first, so a
   filter there uploaded the replay and then dropped the event. 10 decides
   after `beforeSend` and sampling; the lever stays at the call.

   **That lever has now been pulled** (#333). `_reportGuarded` sends a
   `captureEvent` carrying a message and no exception, so a handled failure -
   any `guarded()` call site, and there are around a hundred and fifty - no
   longer flushes the replay buffer or converts the session to a recorded
   one. Not the `captureMessage` this paragraph first proposed: that takes no
   stack trace, and the frames are most of the value. `captureEvent` with a
   `stackTrace` keeps them, because the SDK parses a stack with no exception to
   hang it on into a thread, and `SentryEvent.stacktrace` falls back to that
   thread - which is the field the debug-image processor reads, so obfuscated
   frames still symbolicate.

   What it costs, in full, because "the exception moves into the message" is
   only the half a reader notices:

   - The issue header loses the exception type and value. They move into the
     message - the same sentence `guarded._record` writes to the log - and into
     the `guarded` context, which gains `type` and `error`. The fingerprint is
     unchanged, so existing issues keep their grouping; the level is now
     explicit at `error`, which is what the server defaulted an exception event
     to anyway.
   - **Console queries written against the exception interface stop matching
     handled failures**: the server-side `event.type`, the `interface_type`
     tag, and the `error.type`/`error.value` search fields are no longer
     populated for them. Nothing in the repository holds such a query; a saved
     search or dashboard widget might.
   - `Sentry.captureEvent` derives its client-report category from
     `SentryEvent.type`, which a hand-built event leaves null, where
     `captureException` passed `error` outright. So a guarded report **dropped
     by queue overflow** is now counted under `unknown`, and the errors-dataset
     view of client discards - the instrument that measured exactly this kind
     of loss, §1's envelope-cache eviction - no longer shows them. Setting the
     event's `type` would buy it back at the price of a payload field the
     server infers for itself; left alone deliberately, recorded here because
     it is the one cost nothing else would surface.
   - The context gains `stack`, which says whose frames the thread carries.
     `attachStacktrace` is on, so an empty stack is replaced by the reporting
     site's own; the exception path at least marked its substitution with
     `snapshot: true`, and a thread carries no such flag. Most of flipperlib
     rejects through a bare `completeError`, so the substituted case is the
     common one and a triager who cannot tell is one who reads
     `telemetry.dart`'s frames as the failure's.
   - `options.ignoreErrors` now applies to these events, which matched nothing
     before because they had no message. It is empty, and an entry added to it
     would silently drop whichever call sites its pattern matches.

   **What still uploads a replay**, and deliberately: an uncaught error, which
   reaches Sentry through the SDK's own handlers and a native crash through
   neither of them, and `_reportUnknownConnect` - one issue per platform
   connect string the classifier has not learned, bounded by the number of
   distinct strings, and the one handled failure where seeing what the user did
   *is* the finding. A feedback event would too; the app sends none.

   Both halves are held by a test, because neither can see the other.
   `test/guarded_replay_test.dart` asserts the behaviour - that a `guarded()`
   failure carries no `exceptions` list, that the frames are the failure's
   where it has any, and that grouping, level, context and scrub survive -
   because the symptom was replay quota in a console, which no count can see.
   `test/capture_exception_budget_test.dart` counts what can restore it.

   **A mask is a rectangle where the layout says a widget is, and three things
   go around one.** Found on 2026-12-24 by looking at thirteen recordings:

   - *Content drawn somewhere else.* Android stretches a list pulled past its
     end with a shader, which the render tree the masks are placed by knows
     nothing about: in a recording from 0.19.0 half of every key in Key
     Dictionaries stands beside its mask. `AppScrollBehavior` has no stretch
     while the screen is recorded, and a list of keys has one mask over the
     whole of it. The glass that enlarges the text under a dragged cursor is
     the same thing done by a filter, and is masked.
   - *Content drawn as a picture*, which is the `RawImage` rule above.
   - *Content that was never on the screen.* A recording holds where every
     touch landed, 114 of them in the one above, and a hex pad's keys do not
     move: the touches spell a typed key out whatever is painted over the pad.
     So while the screen is recorded there are no digits to touch, and hex is
     typed on the phone's own keyboard, whose touches the app is not given. On
     iOS that is so only from 17, where the keyboard became a process of its
     own, so below 17 nothing is recorded:
     `DiagnosticsSettings.replaySupported`.

   What the touches still say is what the user pressed in the app and the line
   a finger drew: the strokes of a drawing in Pixel Draw, whose canvas is
   masked, can be read back from them.

   `test/replay_masks_test.dart` runs the SDK's own `WidgetFilter` with these
   rules over real widgets, so what the rules come to is tested and not only
   that they are there. It cannot show a stretch: a test has no shaders, and
   Flutter falls back to a transform the masks do follow.

   Two things this gate still owes. **The hex editor and the remote-desktop
   screen have not been looked for in a recording**, which §1 asks for: nobody
   wrote down whether the thirteen had either in them. And there is **no runtime
   signal** if a rule stops matching: every SDK diagnostic about masking and
   capture is behind `RuntimeChecker.kDebugMode` and compiled out of release,
   so a mask that silently stops applying, or a missing
   `SentryScreenshotWidget`, would be invisible in a shipped build.

### 7. `sentry_flutter` 10.10.0, moved from 9.30.1

Every floor 10 raises is met here: Flutter 3.47.1 against its 3.44, Dart 3.13.1 against 3.12, Android
`minSdk` 29 against API 24, iOS 15.0 and macOS 12.0 against 15 and 12.

Swift Package Manager was the one requirement left: 10 needs it because it
drops CocoaPods for the native Cocoa SDK. **Amended 2026-12-29, #283:** the
Apple builds use it now, turned on by `flutter: config:` in `pubspec.yaml`; a
release build on GitHub's Macs built both platforms with it, and the macOS app
started.

9.30.1 pinned `jni` to 0.14.2 exactly, which moved `path_provider_android`
from 2.3.1 to 2.2.23 and dropped `jni_flutter`. 10.10.0 asks for `jni: ^1.1.0`
and gets 1.3.0. **Amended 2026-12-30, #845:** `path_provider_android` is back
on 2.3.2, with `jni_flutter` 1.1.1, which is Android only.

The code was written so that 10 would be close to a version bump, and it was.
What the move changed in the app:

- **`traceLifecycle` is set to `static`.** 10 sends each span as it finishes by
  default, and in that mode `Sentry.startTransaction` and `startChild` do
  nothing - and every span the app makes goes through those two. Moving to
  `Sentry.startSpan` waits on #843: on Android, iOS and macOS a streamed span
  carries no user, so the user counts would lose those three platforms.
- **`enableLogs` is gone**: 10 always sends Sentry Logs.
- `beforeSendLog` takes a `Hint`, as does `beforeSendMetric`, which only the
  tests set; and the logger's methods return nothing, so `_reportKept` no
  longer awaits them.
- `mask<T>()`, `unmask<T>()`, `maskCallback<T>()` and `attachViewHierarchy`
  are no longer experimental. The `// ignore:` lines went, and
  `attachViewHierarchy` is now set to false beside the rest of §6.1.
- **A send hook that throws drops what it held.** 9 sent it unscrubbed; 10
  drops it, and says why only to its own logger, which a release build
  compiles out. `scrubOrCount` keeps the drop and counts it as
  `telemetry.scrub_failed`, with the error's type.

What else it changed:

- **Windows and Linux catch native crashes with Breakpad**, 10's default, in
  the crashed process itself, instead of a `crashpad_handler` process beside
  it. The user's choice: the handler and `crashpad_wer.dll` leave the bundles,
  `check_linux_abi.sh` no longer requires a program, and the Linux build no
  longer installs zlib. What it gives up is what only an outside process
  sees: on Windows a fast-fail, which skips the process's own handlers and
  which crashpad caught through `crashpad_wer.dll`, and anywhere a crash that
  leaves the process too damaged to write its own report.
  The report also waits for the next launch: Breakpad writes it to disk
  and sentry-native sends it when it starts again, so a crash after which
  the app is never reopened, or reopened with sharing off, is not seen.
  `SENTRY_NATIVE_BACKEND=crashpad` at build time is the way back, with zlib
  back on the Linux runner and the handler required by name again in
  `check_linux_abi.sh`.
- **Windows starts sentry-native on a worker** since 10.6.0, so the platform
  thread no longer freezes during it or during a close, and a native crash
  before that start finishes is not caught. The app still waits for it once,
  at launch and before the first frame: `tagScope` awaits a native `setTag`, which queues behind the
  start, and the install-ID read relies on that (`install_id.dart`).
- **Android and iOS send an `app.start` transaction** on every cold start, as
  a root of its own: 10 removed `enableStandaloneAppStartTracing`, and it is
  on whenever tracing is. One more transaction per launch against §8.
- Native failed-request capture on iOS and macOS is opt-in in 10, and not
  turned on: the app's HTTP is `dart:io`, which it never saw.
- Error sampling runs after `beforeSend`; `sampleRate` is unset, so nothing is
  sampled out either way.
- An unhandled Flutter error counts against the session as unhandled rather
  than as a crash, on Android, iOS and macOS, where the session is the native
  SDK's; crash-free rates there go up from this build without anything being
  fixed. The event itself is still `fatal`. Windows and Linux sessions are
  sentry-native's and never saw a Dart error.
- The native SDKs: Cocoa 9.38.0 from 8.58.4, Android 8.69.1 from 8.56.0,
  sentry-native 0.17.8 from 0.16.6.

10 also has `SentryFlutter.replay` - start, stop, pause and resume a recording
without a restart. **Amended 2026-12-30, #844:** it cannot stand in for the
restart, and the replay switch keeps it. Android starts replay again at every
new session, so a `stop` does not hold; a buffer started while the error rate
is zero is never sent; and starting with a rate above zero and stopping at once
records the first moments with the switch off.

### 8. Sampling

Errors, traces, logs and metrics at 100%. Replay is `onErrorSampleRate: 1.0`
with `sessionSampleRate: 0`, Android and iOS. Revisited after a month of real
volume.

**Checked against the actual plan, 2026-10-09**, because 100% of everything is
only defensible with the headroom to pay for it. `dark-flippers` is on a
Sponsored Business plan: 5M errors, 1B spans, 5 TB logs, 5 TB metrics, 105K
replays (100K plus a 5K/month credit running to 2027-01-23), 10 GB
attachments. Nothing in this section changes against them.

**Pay-as-you-go is capped at $0**, which matters more than the quotas do. Going
over does not produce a bill, it drops events - so the risk of sampling
everything is losing data at the end of a bad month, never a surprise invoice.
That is the right direction for a decision nobody can take back once it has
shipped, and it is why the ceilings above are worth stating rather than
trusting.

**Two limits are ours and not the SDK's**, since 2026-12-27, #771. `maxSpans`
is 500 and not 1,000, because Sentry refuses a large transaction whole: in two
weeks it refused all 18 that had 962 spans or more, as `too_large`, and took
every smaller one, the largest of 817.
A folder upload gets there, with a span for each file. `maxCacheItems` is 100
and not 30, because the queue on Android, iOS and macOS drops the oldest report
for the newest and an error report waits in it like any other. Windows and
Linux have no such queue: what the Dart side reports there without a network is
lost.

**The org is on Sentry's EU region** (`de.sentry.io`), so events are stored in
the EU, which a store questionnaire will ask about.

**What that means, since "on error" invites the wrong reading.** It is not
"records on error only" - there is no recording the past. Buffer mode
records *continuously* into a ring buffer of the last 30 seconds, kept as
images in the app's cache folder, and uploads only once an error has occurred.
So the capture cost is paid all the time and only the network and the quota are
gated on a failure.

**Nor is it "sends the moment of the error".** The first exception event also
turns the session into a recorded one: what follows it is uploaded in segments
of five seconds until the session ends or an hour is up
(`BufferCaptureStrategy.convert` in sentry-android 8.56.0, `startFullReplay` in
sentry-cocoa 8.58.4, as read then; not read again for 8.69.1 and 9.38.0, which
10.10.0 brings). Found on 2026-12-24 in review; the app and policy 1.1 had
said the recording leaves only with an error, and both now say how far it goes.

Which is why `sessionSampleRate` stays 0. Raising it would upload whole
sessions of a screen showing card dumps, for sessions where nothing went
wrong, and buy nothing the seconds before a failure do not already carry.

## Rejected alternatives (and why)

**Firebase Crashlytics.** Firebase is already in the app for push, but
Crashlytics has no Windows or Linux, and nothing for logs or traces.

**`Sentry.captureException` at catch sites.** Several hundred sites, each a
judgement, when four chokepoints already see every failure that is recorded at
all — and the sweeps that made them see it are finished.

**A Sentry dependency in flipperlib.** Every consumer of the library would
inherit a vendor, and a hook in the library's own types is what makes the
behaviour testable from there.

**`sentry_logging`.** Neither submodule uses `package:logging`, and
`LogService` already funnels what does.

**Reporting on by default, before asking.** Declined on 2026-10-01, adopted on
2026-10-07, and **declined again on 2026-12-24** (#705). The first argument
against it was that F-Droid applies the Tracking anti-feature unless reporting
is opt-in and off by default, that IzzyOnDroid is stricter still for security
tools, and that these are the users who would notice.

What was wrong with that is that the app is on neither, and nothing schedules
it: [0014](0014-build-identity.md) names F-Droid once, as one channel a build
might come from. So the rejection defended a distribution that does not exist
against a cost that is certain - an opt-in crash reporter on a tool with this
audience collects from a single-digit share of installs, which is not enough
reports to find the fault in a BLE stack on a handset nobody on the project
owns. That is the whole reason for the decision, and trading it away for a
channel the project has not committed to was the wrong way round.

The premise is still the strong half, and it is answered rather than dropped.
A single-digit share is what an opt-in *setting* collects: one that is off,
somewhere in Settings, for people who go looking. It is not a measurement of a
question everybody has to answer, with two buttons of the same size and a
sentence on what the answer is for. What share says yes to that is not known,
and this ADR does not guess: compare the users Sentry counts per release with
the installs the stores and GitHub count, over the first release that asks. If
it comes out too low to find a fault with, what moves is the wording of the
window. The default does not move back.

What outweighed the premise is that the default could not be defended any
longer in the place it is about to ship. The project now has a privacy policy
and a Play closed test ahead of it, and both have to state on what footing the
data is taken. "Legitimate interest" was a workable answer for an error and a
stack trace. It is a poor one for what is sent today - logs, traces, a serial,
a MAC and a recording of the screen, from a tool with this audience - and the
notice that was supposed to carry it was recorded as shown before it had been
read. Asking first is also the shape F-Droid wants, which is a price no longer
paid rather than a reason.

**Every `LogService.error` as an issue.** No exception object to group on, and
most of them are expected.

**Profiling.** Alpha in 9, iOS and macOS only; 10 replaced it with a
continuous profiler that is experimental and covers the same two.

## Consequences

- A native crash is visible for the first time, symbolicated, on every
  platform. **Not on Linux until #625**: the crash handler shipped without
  its execute bit and never started - see the `crashpad_handler` bullet below.
- `classifyConnectError` gets a feed of the strings it misses.
- A new ratchet: `package:sentry*` imports outside `lib/services/telemetry/`.
- Every distributed build uploads debug files through `sentry_dart_plugin`:
  dSYMs, PDBs, and the Linux and Android native libraries; the R8 mapping
  through a second step in `upload-debug-symbols`, which the Dart plugin does
  not cover (`upload_proguard: false` in `pubspec.yaml`, which says why).
  **This bullet was true in the letter and wrong in
  the substance for three releases.** Uploading was never the hard part - the
  plugin hands whole build directories to `sentry-cli`, which reads any debug
  file in them, and it did upload something for every platform. The hard part
  is what a Release toolchain writes by default: no PDB at all from CMake's
  MSVC configuration, and no DWARF from its Linux one. What reached Sentry for
  those two was export tables and symbol tables, so a frame resolved to the
  nearest exported symbol and never to a file and line. Both are fixed in
  their respective `CMakeLists.txt`, and both build scripts now keep the debug
  information out of what ships. #310.

  The R8 mapping was the other half of the same gap, and was wrong in the
  letter too: the Gradle plugin was named here and never configured, so every
  Android Java and Kotlin frame arrived renamed and nothing mapped it back.
  `android/app/build.gradle.kts` now applies `io.sentry.android.gradle` with
  auto-install off and native symbols off - `sentry_dart_plugin` is the one
  place that sends those, for all six targets - but it is configured **not to
  upload at all**. It mints the mapping's UUID and ships it in the APK; the
  send is a second step in `upload-debug-symbols`, with its own pinned
  `sentry-cli`, which reads that UUID back out of a built APK and files the
  mapping under it.

  That split is not fastidiousness. The plugin's upload throws from inside its
  own `asSentryCliExec` action and is a finalizer of `assembleRelease`, so an
  unreachable Sentry fails the Android build and `set -e` in `android.sh` then
  skips the copy into `dist/` - a release discarded over symbolication, which
  is the one thing every other upload here is arranged to prevent. Uploading
  afterwards also means the mapping is addressed by the identifier that
  actually shipped rather than by one re-derived later, and that the APK build
  needs no token and no network. #343.
- Store paperwork. Google Play Data safety declares crash logs, diagnostics,
  device or other IDs, and - because replay is offered - screen recordings, as
  collected and optional, and **approximate location** for the city Sentry
  derives from the address (§6.3); App Store privacy labels for what
  [`releasing.md`](../releasing.md#the-privacy-manifest) lists, coarse location
  for that city among it, none of it linked to identity. The privacy policy at
  `qunleashed.app/legal/privacy-policy.html` has to describe consent as
  the footing before the release that carries §1's window, and say that the
  recording's switch starts on.
- **The answer starts the SDK late, once per user, and Sentry measures that as
  a slow launch.** The app start it reports runs from the start of the process
  to the first frame after init, so the launch in which somebody taps **Allow**
  arrives as a start of however long they read for; the SDK drops one over 60
  seconds. One event per user against some 5,800 Android and 300 iOS cold
  starts a week, with medians of 160 and 311 ms: read the median, not the mean,
  in the weeks after the release that asks. In that same launch most screens
  send no load time: the SDK's navigator observer looks up its display tracker
  when it is made, which is before the answer.
- **A preference file that is broken for good means the question at every
  launch**, since the answer has nowhere to live. 16 failed reads in 30 days,
  from a handful of Windows machines whose file had been zeroed. The answer
  holds for the run it was given in.
- **Kept log lines and metrics are batched.** Both go through one
  `TelemetryProcessor`, which keeps a buffer per
  kind - `logBuffer` and `metricBuffer`, each with its own counters and its own
  timer - and `close()` flushes both, which is why `Telemetry.closeForExit`
  gates its single drain on either kind having been handed over.
  Sentry buffers logs five seconds behind the line that produced them
  (`defaultFlushTimeout`), the only public drain is `Sentry.close()`, and
  nothing in sentry 9.30.1 - or 10.10.0 - lets the app shorten that window:
  `TelemetryBufferConfig` is unexported and `SentryOptions` still carries the
  `flushTimeoutMillis` TODO. `AppShutdown` closes the SDK before the window
  goes, so a desktop quit gets its last lines out. In 9 nothing else did. 10's
  `SentryWidgetsBindingObserver` flushes the buffers on every `inactive` and
  `paused` - 9 flushed only on `inactive`, and only without
  `SentryNavigatorObserver`, which §2 installs - so a phone sent to the background drains them too, and a desktop
  window drains them each time it loses focus. The headless isolate
  `widgetMain()` starts never reaches `_runApp`, so it has no flush on any
  platform. Issues are unbatched and unaffected.
- Desktop gets no crash-free rate and no offline cache. Mobile carries
  replay's overhead in **every** session rather than the ones that fail, since
  buffer mode records continuously and only uploads on a failure (§8): about
  +13% CPU and +5% memory on Android, +6% CPU on iOS, per Sentry's
  measurements, plus a few megabytes of ring buffer.
- **#103 gets a second argument.** Its 48 `LogService.info` calls inside a
  catch were left on the grounds that the UI resolves and the cause reaches a
  surface ([0008](0008-swallowed-errors.md)); the count was never the target.
  Once this lands, "a surface" also means the one a developer reads remotely,
  and `info` is not on it: `info` returns at `if (!infoOn) return;` and
  `infoOn` is false in every release build. A site that is commentary stays
  commentary; a site that is the last word on a failure now loses a second
  reader rather than one. The triage does not change, the stakes do.
- `_remember` becomes `_isNewLine`, which returns whether to forward, and
  `LogService` gains `caught` (§5).
  Those, the two hooks and the flipperlib level pin are the whole of what this
  changes outside `lib/services/telemetry/`.
- A sixth ratchet, a ceiling on `caught` per area — seventh counting the
  import guard above. It is the only one of them whose number is meant to rise
  once and then hold.
- And a further one, after #333: a ceiling of one on `Sentry.captureException`
  across `lib/`, because that call is what decides whether a handled failure
  uploads a session replay (§6) and no filter downstream of it can decline. The
  one it allows is `_reportUnknownConnect`.
- #103 stops being a parallel debt and becomes part of this, though less of it
  is left than its text says: the per-area triage is read through everywhere
  but `pages/tools`, and what the issue still holds open is the blind spots the
  ratchet cannot see — the `onError:` closures (#216's moved line and three
  before it), the bare catches (#118), the one-line wrapper (#119) and the two
  controllers that disagree about when an error reaches anyone (#114). The
  decision this section asks of it is therefore a re-ruling of 48 sites already
  ruled on, for a reader that did not exist when they were ruled, rather than a
  triage still to be done. #103 closed when the ratchet began to count the
  closures.
- **A JDK was required on the Windows runner**, not merely to be verified.
  `sentry_flutter` 9 pinned `jni` to 0.14.2, whose Windows CMake target made
  `find_package(JNI)` required; without one the configure step failed before
  anything compiled. 1.3.0, which 10 brings, only looks for one, and builds
  its desktop library only when it finds one. **Amended 2026-12-30, #847:**
  neither desktop job sets one up any more, and CMake is told not to look, so
  that library is never built: nothing on the desktop loads it, the Linux one
  needs `libjvm.so` and named the runner's JDK folder as its RUNPATH, and the
  Windows one imports `jvm.dll`. `check_linux_abi.sh` and
  `windows_smoke_test.ps1` refuse it, and require `libsentry.so` and
  `sentry.dll` (#846). On Linux the crash handler program the check required
  had stood for sentry-native until #841 removed it. On Windows nothing had
  ever checked for either, and the executable does not import `sentry.dll`:
  the Dart side opens it at run time.
- **The Linux runner needs libcurl headers.** `sentry_flutter` builds
  sentry-native from source during `flutter build linux`, where libcurl is its
  transport (`find_package(CURL REQUIRED)`). Without it the CMake configure
  stops at `Could NOT find CURL` before anything compiles, which is how the
  first dev build after this merged lost Linux. `auto-release.yml`'s apt list
  is the authority. zlib was crashpad's, and left the list with it (§7).
- **`windows/CMakeLists.txt` had to move one block.** sentry-native includes
  `GNUInstallDirs`, which clears
  `CMAKE_INSTALL_PREFIX_INITIALIZED_TO_DEFAULT` - and Flutter's template reads
  that flag *after* the plugins are configured, so its own override was skipped
  and the install step tried to write the bundle to `C:/Program Files`.
  Evaluating the block before the plugins fixes it and keeps the guard's
  intent. Verified by a clean configure: the prefix is Flutter's bundle dir
  again, and `sentry.dll`, `crashpad_handler.exe` and `crashpad_wer.dll` ship
  beside the executable. Since 10 only `sentry.dll` does (§7); an install
  updated in place keeps the other two until it is uninstalled, unused,
  because the setup removes nothing a newer version stops shipping.
- **IP storage is off, and the city stays.** The first real event carried
  `user.geo: UA, Brovary` with `sendDefaultPii: false` set, which read as the
  address being kept. Measured on 2026-12-24 over 30 days: none of 568 errors
  carries an address, and 466 carry a city, which Sentry works out on arrival.
  Nothing in the client turns that off, and §6.3 says why it is wanted.
- **The native crash database lives beside the executable by default**, which
  was asked about here and is now answered: a `flutter run` wrote
  `.sentry-native/` - an installation id and any unsent crash - into the
  repository root. On Linux that default loses the data rather than merely
  misplacing it, because the self-extracting launcher deletes
  its unpacked copy in `/tmp` when the process ends, taking with it exactly the
  crash that had not been sent on a platform with no offline cache.
  `nativeDatabasePath` now points at the application support directory, with
  the SDK's default as the fallback when `path_provider` will not answer: a
  report in an awkward place beats no report.
- **`crashpad_handler` did not keep its exec bit on Linux**, and nobody
  checked until 0.18.2 was started in a container. `linux/CMakeLists.txt`
  installed it with the libraries through `install(FILES)`, so every Linux
  build from 0.16.0 shipped it 0644, and every start logged
  `failed to spawn ... Permission denied (13)`: the handler that writes a
  native crash's minidump never ran. Everything a plugin bundles now goes
  through `install(PROGRAMS)`, and `check_linux_abi.sh` refuses a bundle
  with a program that lacks the bit. #625. Since 10 the bundle has no handler
  at all (§7).
- `SentryWidgetsFlutterBinding`, which this list once paired with the handler
  as still to verify before the first release, is moot - nothing installs it,
  because `_initCore` installs Flutter's own and swapping it would mean
  `main.dart` importing the SDK, which §2 forbids. `enableFramesTracking` is
  false for that reason, which is recorded at the option.

## Rollout

| Phase | Scope |
|---|---|
| 0 | Sentry project, server-side scrubbing, GitHub integration for the three repositories, alerts |
| 0a | `caught`, its ratchet, and the re-ruling of the 42 that remained of §5's 48 by the time it ran. Done first so no phase ships a failure nothing records. It was scheduled as independent of Sentry, on the grounds that `caught` reached the history without it; §1's amendment removed the history, so it is not independent any more and shipped in the same PR as 1 and 2 |
| 1 | Errors and crashes: dependency, `telemetry/`, the Diagnostics switch and §1's window, scrubber, `guarded` → issues, CI defines and symbol upload, the import ratchet |
| 2 | Logs and tracing: `keptSink` and the `_remember` return it needs, flipperlib breadcrumbs in `_flipperlibSink` with the level pin raised, named routes and `SentryNavigatorObserver`, `traced`, `AppHttp` spans, the dartufbt sink |
| 3 | Metrics, replay with its masks - verified in a recorded replay on a `dev` build before it reaches anyone, §1 - and the flipperlib observer |

Phase 1 is done when a `dev` build has delivered one forced Dart error and one
forced native crash from each of the five platforms, symbolicated.

## Migration: what happens to legacy code

No catch site changes. `guarded`, `LogService` and the classifier gain a
destination; the sites calling them do not move.

`LogService.info` keeps its meaning for every site that stays on it: not the
history, not Sentry, and absent from a release build altogether. What changes
is that it is no longer the only place a caught failure can go — §5 adds
`caught` for the ones where an operation did not do what was asked, and #103's
triage is what sorts the 48 between them. The budget in
`test/log_level_budget_test.dart` still counts the calls inside a catch, and
since #103 closed those in an error callback; a site leaving it for `caught` is
a legitimate fall rather than the deletion CLAUDE.md warns about, and the new
ceiling on `caught` is what keeps that from becoming a way to launder
commentary.

The 25 unnamed `MaterialPageRoute`s within features stay unnamed — 25 today,
and not one of them passes `settings`. Names are given once, in the `AppRoute`
registry, which is what the navigator observer needs to build transactions.
