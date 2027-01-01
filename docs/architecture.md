# qUnleashed architecture (as-is)

> What the code on `main` (`35dd0f5`) does, with no verdicts and no
> recommendations — this is the input to the comparison in
> `architecture-review.md`. Counts were taken with `grep`/`find` over `lib/`;
> the analyzer state comes from the Dart MCP server.
>
> Line references into `flipperlib` are against the commit this repository
> pins, `81a4a8c` — that submodule moves independently, and its `dev` branch
> is already ahead. Anything cited as `client.dart:NN` is only findable at
> that commit.
>
> Where the codebase does one job in more than one way, it is marked **mixed**.

## 1. Project structure

`lib/` holds 458 `.dart` files:

| Directory | Files | Contents |
|---|---|---|
| `lib/pages/` | 232 | 7 features: `about`, `apps`, `archive`, `devices`, `flibler`, `option`, `tools` |
| `lib/modules/` | 130 | 3 local packages (see §12) |
| `lib/components/` | 44 | shared widgets and utilities |
| `lib/services/` | 41 | cross-cutting services |
| `lib/theme/` | 5 | theming |
| `lib/app/` | 5 | application shell |

**Mixed:** the top level is feature-first (`lib/pages/<feature>/`), and below it
layer-first (`lib/services/`, `lib/components/`). Inside a feature the shape
varies too: `lib/pages/devices/` has `controllers/`, `models/`, `widgets/` and
`firmware/`, while the other features keep their logic in files next to the UI
(§5).

**There are two entry points**, both in `lib/main.dart`:

- `main()` (`lib/main.dart:17`) — `_initCore()` then `_runApp()`.
- `widgetMain()` (`lib/main.dart:27`), marked `@pragma('vm:entry-point')` — a
  home-screen widget starts it while the app is not running. It brings up the
  same isolate without a UI and without the ambient services, holding only the
  connection (`BleForegroundService`). `promote` turns it into the full app.

Startup (`_initCore`, `lib/main.dart:44`) is sequential:
`WidgetsFlutterBinding.ensureInitialized()` → `registerAppRoutes()` →
`LogService.initialize()` → theme → locale → assembler settings →
`HomeWidgetService.instance.install(promote: _runApp)`. Then `_runApp`
(`lib/main.dart:54`) calls `runApp`, followed by `bootstrapAmbientServices()`
and `HomeWidgetSettings.instance.sync()`.

## 2. State management

There is no state-management package — no `provider`, no `riverpod`, no `bloc`.
(Checked: matches on `Provider`/`Bloc` in the code are `MapTileProvider` from
`flutter_map`, `SingleTickerProviderStateMixin`, `AtpBlock` and similar.)

What is used is Flutter's own machinery:

| Mechanism | Files |
|---|---|
| `setState(` | 56 |
| `extends ChangeNotifier` | 31 |
| `AnimatedBuilder` | 32 |
| `ValueNotifier` | 10 |
| `ListenableBuilder` | 6 |
| `ValueListenableBuilder` | 5 |
| `InheritedNotifier` / `InheritedWidget` | 2 / 2 |
| `StreamBuilder` | 0 |

`StreamBuilder` is never used, even though the transport layer exposes a
`Stream` (§6): connection state reaches the UI through `ChangeNotifier`.

**Mixed:** three ways to rebuild on a `Listenable` coexist — `AnimatedBuilder`
(32), `ListenableBuilder` (6) and `ValueListenableBuilder` (5).

`ChangeNotifier` classes live inside features rather than in one layer: 4 in
`lib/pages/apps/data`, 2 each in `lib/services/connection`,
`lib/pages/devices/controllers` and `lib/pages/archive/editor/hex`, and one
each in 19 more directories.

## 3. Dependency injection / service location

There is no container (`get_it`: 0 matches). Dependencies arrive three ways:

1. **Hand-rolled singletons** — 30 declarations of the form
   `static final X instance = ...`: `LogService`,
   `QAppThemeController.instance`, `QLocaleController.instance`,
   `AssemblerController.instance`, `HomeWidgetService.instance`,
   `FirmwareRepository.instance`, `PushService.instance` and others. They are
   reached directly from anywhere.
2. **The `FlipperOneClient()` factory singleton**
   (`lib/modules/flipperlib/lib/flipperlib.dart:28`) — it does not have the
   `static final instance` shape, so it is not among the 30 above, but it is
   what gives access to the device: **6 call sites** in `lib/` outside the
   modules, down from 24. Two are composition roots (`main.dart`'s `_initCore`
   and `app/bootstrap.dart`) and four are the singletons in 1 above, or
   fallbacks behind one. Everything else is handed a client by whoever built
   it. The count is enforced per area by
   `test/client_reach_budget_test.dart`.
3. **`InheritedNotifier`** — `DeviceScope`
   (`lib/pages/devices/device_scope.dart`) passes a `DeviceController` down the
   subtree; `lib/components/cardlist.dart` does the same for its list.

**Mixed:** the same object can be reachable both ways — `FirmwareCard` takes
controllers from `DeviceScope` and from singletons.

## 4. Navigation and routing

There is no routing package (`go_router` is absent) and no named routes
(0 matches for `pushNamed` / `onGenerateRoute` / `routes:`).

**Mixed**, two mechanisms:

1. **A hand-rolled registry** for cross-feature navigation.
   `lib/components/navigation.dart` declares `enum AppRoute` (13 values),
   `registerRoute()`, `openRoute()` and typed arguments (`PixelEditorArgs`,
   `PlotterArgs`). `lib/app/routes.dart:15` is the only place that knows about
   every feature page at once; `registerAppRoutes()` runs from `_initCore`
   before `runApp`. An unregistered route throws `StateError`
   (`navigation.dart:56`).
2. **Direct `Navigator`** inside a feature: 16 `Navigator.of(...).push`
   calls, 25 `MaterialPageRoute`.

## 5. Layers: UI / logic / data

There are no formal boundaries — no `domain`/`data` directory at the `lib/`
level, and no lint rule about imports.

Direct imports of `package:flipperlib` (the device transport), by directory:

| Directory | Files importing `package:flipperlib` |
|---|---|
| `lib/pages/` | 37 |
| `lib/services/` | 12 |
| `lib/components/` | 4 |

**5 of them sit in a `widgets/` directory** at some depth —
`devices/widgets/{firmware_card,firmware_changelog_page,firmware_update_button}.dart`,
`archive/browser/widgets/storage_card.dart` and
`tools/infrared/widgets/ir_file_viewer.dart` — so a widget reaches the device
client with nothing in between.

A `controllers/` directory exists only under `lib/pages/devices/` (2 files). In
every other feature the classes holding logic sit beside the pages (§2).

## 6. The BLE layer

Encapsulated in the local package `lib/modules/flipperlib`. The shape of
`lib/modules/flipperlib/lib/src/`:

```
client/    client.dart + api/{app,ble,desktop,gpio,gui,property,storage,system,usb}.dart
session/   protocol.dart, queue.dart, session.dart
transport/ ble/…, usb/…
model/     common/     dfu/     proto/generated/
```

**Two transports, not one.** USB/serial sits beside BLE:

- `transport/ble/` — `android`, `ios`, `linux`, `macos`, `windows`,
  `unsupported`, plus `gatt.dart`, `link.dart`, `ops.dart`, `platform.dart`.
- `transport/usb/` — the same platforms, plus `serial/` (port discovery for
  Linux/macOS/Windows, `flipper_filter.dart`), `hotplug/` for three operating
  systems, and `isolate.dart`.

Packages: `universal_ble` (BLE), `usb_serial` (USB on Android) and
`flutter_libserialport` (USB on desktop); the constraints are in flipperlib's
`pubspec.yaml`. The app builds `flutter_libserialport` from a DarkFlippers fork,
through `dependency_overrides` in its own `pubspec.yaml`, which says why: the
release flipperlib's constraint allows, 0.6.0, calls `jcenter()`, which Gradle 9
removed, and flipperlib, being published, cannot depend on git. `usb_serial` is
pub.dev's own 0.6.

**What `usb_serial` 0.6 leaves to `usb/android.dart`:** raising DTR after the
open and lowering it before the close, which starts and ends the Flipper's
shell, unless the Flipper is restarting or has let a control request time out;
ending the link when a write fails, as one does when the Flipper has not taken
all of it in about two seconds; and telling a fault from a cable that was
pulled out, by whether the call ran out of its time or the device stays listed
for a second. Until that is known the lines that say the link dropped are info,
the session's included (`Transport.logFault`); a step the drop cut short may
still log an error of its own.

**Connection and reconnect** (`client/client.dart`):

- `autoReconnect = true` (`:61`),
  `reconnectSettle = Duration(milliseconds: 600)` (`:31`).
- `connectionCtrl` is a
  `StreamController<FlipperConnectionState>.broadcast()` (`:39`), exposed as
  `connectionStream` (`:101`).
- Comments at `:861` and `:1110` distinguish a session that died terminally
  (reconnect exhausted) from errors an automatic reconnect can survive.

**Request queue** (`session/queue.dart`): `QueuedRequest` carries `priority`
(`FlipperRequestPriority`), `seq`, `interleavable`, `holdsTxUntilAnswer`, a
`_settled` flag and `onSent`/`onError` callbacks; it implements `Comparable`.

**Timeouts:** 35 sites using `Duration(...)` or `.timeout(` across `session/`
and `transport/`.

## 7. Working with device files

The protocol is protobuf: 30 `*.pb*.dart` files in
`lib/modules/flipperlib/lib/src/proto/generated/`, with `protobuf ^6.0.0` and
`fixnum ^1.1.1`.

The filesystem API is `client/api/storage.dart`, 14 operations:
`storageList`, `storageRead`, `storageReadChunked`, `storageWrite`,
`storageDelete`, `storageMkdir`, `storageMd5sum`, `storageStat`,
`storageInfo`, `storageRename`, `storageBackupCreate`,
`storageBackupRestore`, `storageDu`, `storageTimestamp`.

Return types are not uniform: some hand back `FlipperRpcBatch<XResponse>`
(`storageList`, `storageRead`, `storageMd5sum`, `storageStat`, `storageInfo`,
`storageTimestamp`), the mutations return `List<Main>`, `storageReadChunked`
returns `List<int>` and `storageDu` returns `int`.

What happens when the link drops mid-transfer is described in the docs of
`storageReadChunked` and `storageWriteChunked` in `storage.dart`, and the wait
they share at `_restoredForRestart`: once the automatic reconnect restores the
session, an upload restarts and a download goes on from the window it
lost - once each, within the reconnect's own deadline. A `persistent` upload,
which a firmware install's are, restarts after every drop until three restarts
in a row have got no further into the file.

## 8. Error handling

There are no result types: 0 matches for `class Result`,
`sealed class …Result` or `Either<`. Exceptions are used throughout.

| Pattern | Count |
|---|---|
| `} catch (` | 375 |
| `} on <Type> catch` | 23 |
| `catch (_) {}` (empty) | 50 — 43 in the app, 7 in `flipperlib` (4 of those inside an isolate) |
| `implements Exception` (own types) | 27 |

**Mixed:** 375 untyped `catch` against 23 typed ones.

`lib/services/guarded.dart` wraps a future nobody is waiting on: it returns a
future that **never rejects** (queues chain the next operation with
`previous.then(...)`, so one failure would otherwise strand everything behind
it) and logs at a fixed `error` level.

`lib/services/logging.dart` holds `LogService`: `error`, `warn` and `caught`
are forwarded to `keptSink`, `info`/`debug`/`trace` are not; it installs the
uncaught-error handlers in `initialize()`. There is no buffer behind the sink -
ADR 0013 §1's amendment removed it - so a build with no DSN, or with the
Diagnostics switch off, keeps no record of a failure at all beyond the
console.

`lib/services/telemetry/` is the only directory in `lib/` that may import
`package:sentry*`, which `test/sentry_import_guard_test.dart` holds at zero
everywhere else. `Telemetry.start` is awaited in `_initCore` on both entry
points and never throws; it sends nothing unless a DSN was compiled in and the
user has said yes, in the window `AppShell` raises or in Settings →
Diagnostics. `telemetry/scrub.dart` owns one level of redaction,
`Scrub.outbound`: home directories, filenames, coordinates, query strings and
the user's own address where a server quotes it, taken out of everything that
leaves. Hex runs and learned device names were
rules here too and were removed deliberately - ADR 0013 §6.2. It runs
in the sinks and not in `_emit`, so the console keeps the real path. ADR 0013.

Of the six hooks `Telemetry` installs, `connectFailureSink`
(`lib/services/connection/connect_report.dart`) takes failed connects: a connect
attempt that failed — but was not cancelled by the user — is classified by
flipperlib's `classifyConnectError`, the kinds it recognises become a
`device.connect.failed` counter and a breadcrumb, and an unrecognised string
over BLE becomes an issue grouped on that string. Over USB an unrecognised
string is counted rather than raised: the classifier's needles were written
against BLE stacks, so there is no USB vocabulary for such an issue to feed
back into.

`flipperUsbFaultSink` is flipperlib's (`model/usb_fault.dart`), and takes what
failed on a USB link on Android while the cable was in: which operation, how,
with which driver, how many bytes the write had and how long it took. Each one
is a `device.usb.failed` counter and an error line in the log, and the first of
its operation and kind in a run is an issue. Those two counters are the only
metrics the app emits.

## 9. Models and serialization

**There is no JSON code generation** — `pubspec.yaml` has no `build_runner`,
`freezed`, `json_serializable` or `json_annotation`.

- 135 `fromJson` mentions, all hand-written.
- 4 `toJson` mentions — serialization is almost entirely one-way (reading).
- Protobuf classes are generated and committed (`proto/generated/`).

## 10. Platform code

**Android** (`android/app/src/main/kotlin/com/darkflippers/qunleashed/`):
`MainActivity.kt`, `MediaRemoteChannel.kt`, and 7 home-screen widget files —
`widget/FlutterEngineHolder.kt`, `HomeWidgetChannel.kt`,
`KeyWidgetProvider.kt`, `KeyWidgetReceiver.kt`, `KeyWidgetRenderer.kt`,
`KeyWidgetStore.kt`, `WidgetSettings.kt`. "Open with" and "Share" from other
apps come in through `incoming/OpenFileActivity.kt`; `CopyFileService.kt` holds
the right to the file while `IncomingFileChannel.kt` copies it, and
`lib/services/incoming_file/` takes it from there (#737). The same channel
copies the documents picked for an upload (#354).

**iOS** (`ios/Runner/`): `AppDelegate.swift`, `SceneDelegate.swift`,
`FolderPicker.swift`, the folder picker behind
`lib/components/folder_pick.dart` (#707), and `IncomingFiles.swift`, which
copies what Files and the share sheet pass for `lib/services/incoming_file/`
(#778).

**Native C/C++**: `lib/modules/cpp/` — `CMakeLists.txt`,
`qunleashed_export.h`, `faaccrack/`, `hardnested/`, `mfkey32/`, `ulcbrute/`,
`nfc-tools/` (the last one is a submodule too, a DarkFlippers fork of the
flipperdevices repo). Reached through `ffi ^2.1.3`.

`faaccrack/` is the odd one: its engine is **generated, obfuscated C** whose
readable source is deliberately not in this repository, so it cannot be read or
patched here — a change to it is a regeneration from a kit that lives with its
author. Its `BUILD_NOTES.md` is the account of what that costs and what guards
it, and it is also the only library whose engine is compiled once per
instruction set with the winner picked at runtime on every x86 platform rather
than only on Windows.

Desktop: `linux/`, `macos/`, `windows/` and `web/` directories exist. A file
opened from outside the app is an `OriginalFile` on the first three
(`lib/services/incoming_file/`): the user's own file, which Save writes to and
nothing deletes (#774). Linux passes them (#777): the app is one process there,
a second start hands its files to the first (`linux/runner/my_application.cc`),
and `linux/runner/incoming_file.cc` holds them until Dart asks. Windows does too
(#775): a start with a file gives it to the open window
(`windows/runner/file_handover.cpp`), a start without one still opens a second,
and `incoming_files.cpp` holds them. On macOS
`macos/Runner/IncomingFiles.swift` holds them, and Finder gives a file to the
copy that is already running (#776).

## 11. Tests

- 51 `*_test.dart` files under `test/` (53 `.dart` files including fixtures).
- `flutter test` on `main`: **689 passed, 4 skipped**, no failures.
- CI (`.github/workflows/ci.yml`) runs format → analyze → test; Flutter is
  pinned to `3.47.1` in `.github/actions/setup-flutter/action.yml:19`.
- Two order dependencies are known and reproduce on `main` as well: one in
  `test/logging_kept_test.dart`'s uncaught-handler group and
  `test/flibler_project_test.dart:103` (issue #139). `flutter test` does not randomize order by default, so CI is
  green.
- There is no mutation testing in the repository; it has been run ad hoc from
  scripts kept outside it.
- **The submodules are covered differently.** Counting all the code owned by
  the same organisation:

  | Part | `.dart` files | Test files |
  |---|---|---|
  | app (`lib/` without `modules/`) | 328 | 51 |
  | `flipperlib` | 96 | **0** |
  | `dartufbt` | 31 | 1 |

  `flipperlib`'s own CI runs `dart format --set-exit-if-changed` and
  `flutter analyze`; it has no `flutter test` step. That is the code holding
  the transport, the session, the RPC queue, auto-reconnect and DFU.

## 12. Dependencies

**Local packages** are wired with `path:`, and all but one live in git
submodules — that is, separate repositories (`.gitmodules`) — in the same
organisation: `DarkFlippers/dart-flipperlib` and `DarkFlippers/dart-ufbt`, and
the forks under `lib/modules/extensions` (`super_clipboard`,
`super_drag_and_drop`, `super_native_extensions`) and `lib/modules/irondash`.
A change to any of them is a PR in its own repository and arrives here as a
submodule bump. A fifth
submodule, `lib/modules/cpp/nfc-tools`, is not a Dart package but a fork of
someone else's C (`flipperdevices/flipperzero-nfc-tools`), kept in the same
organisation as `DarkFlippers/flipperzero-nfc-tools`: its `qunleashed` branch
is the upstream commit this app pinned, plus the fixes the app needed (#578).

The one local package that is not a submodule is `third_party/xterm`:
xterm.dart 4.0.0, the last release, copied into this repository with the
changes the CLI needed to select and copy (#594). Upstream has not released since, so a
fix cannot arrive as a version bump, and a change there is an ordinary change
here. Its README lists every patch, and `test/xterm_patches_test.dart` tests
them. It keeps upstream's style, so `flutter analyze` excludes it, and
`check_format.sh` does not cover it either, because that script reads only
`lib/` and `test/`.

| Package | Path | Role |
|---|---|---|
| `flipperlib` | `lib/modules/flipperlib` | transport, session, device RPC client |
| `dartufbt` | `lib/modules/dartufbt` | Dart port of uFBT: SDK deploy, FAP builds |
| `xterm` | `third_party/xterm` | terminal emulator for the CLI, patched |

**The external ones that matter:**

| Package | Responsibility |
|---|---|
| `universal_ble`, `usb_serial`, `flutter_libserialport` | transports to the device |
| `protobuf`, `fixnum` | RPC frames |
| `ffi` | bridge to `lib/modules/cpp` |
| `shared_preferences` | every setting |
| `firebase_core`, `firebase_messaging` | push |
| `flutter_foreground_task` | holding the link in the background (Android) |
| `flutter_local_notifications` | local notifications |
| `http` | network (app catalog, firmware directories) |
| `archive`, `crypto` | unpacking and checksumming firmware |
| `re_editor`, `re_highlight`, `flutter_highlight`, `highlight` | code editor |
| `flutter_html`, `flutter_html_table`, `markdown` | rendering descriptions and changelogs |
| `flutter_map`, `geolocator` | the map |
| `window_manager` | desktop window |
| `file_picker`, `android_file_picker`, `path_provider`, `share_plus`, `pasteboard` | files and sharing |
| `flutter_svg`, `diffutil_dart`, `permission_handler`, `url_launcher`, `device_info_plus`, `package_info_plus` | the rest |
| `logger`, `logging` | both are imported by exactly one file, `lib/services/logging.dart`; the project's own `LogService` is built on top of them |
| `sentry_flutter` | pinned to 10.10.0, imported only under `lib/services/telemetry/`, and that is enforced by a ratchet; ADR 0013 §7 has what the move to 10 changed |

**Dev:** `flutter_test`, `flutter_lints ^6.0.0`, `analyzer ^14.4.0`,
`path_provider_platform_interface`, `shared_preferences_platform_interface`.

## 13. Analyzer state

- Dart MCP `analyze_files` over the project root: **No errors**.
- `flutter analyze`: **No issues found**.
- `dart format` through `.github/scripts/check_format.sh`: 373 files, no
  differences.
- `comment_references` is not enabled in `analysis_options.yaml`, so a doc
  comment pointing at a deleted symbol is not caught by the analyzer.
- CI treats infos and warnings as fatal.

## Data flow

```
┌─────────────────────────────────────────────────────────────┐
│ UI              lib/pages/<feature>/…  +  lib/components/   │
│                 setState · AnimatedBuilder · DeviceScope    │
└───────────────┬─────────────────────────────────────────────┘
                │ reads / listens
                ▼
┌─────────────────────────────────────────────────────────────┐
│ Logic           ChangeNotifier inside features (31 classes) │
│                 + singletons in lib/services/ (30 instance) │
└───────────────┬─────────────────────────────────────────────┘
                │  37 files under lib/pages/ import flipperlib
                │  directly, bypassing this layer
                ▼
┌─────────────────────────────────────────────────────────────┐
│ Client          flipperlib · client/api/*.dart              │
│                 storage · system · gui · gpio · app · ble   │
└───────────────┬─────────────────────────────────────────────┘
                ▼
┌─────────────────────────────────────────────────────────────┐
│ Session         session/{protocol,queue,session}.dart       │
│                 priority queue, seq, timeouts               │
└───────────────┬─────────────────────────────────────────────┘
                ▼
┌─────────────────────────────────────────────────────────────┐
│ Transport       transport/ble/<platform>.dart               │
│                 transport/usb/<platform>.dart + serial      │
│                 autoReconnect · reconnectSettle 600ms       │
└───────────────┬─────────────────────────────────────────────┘
                ▼
          ┌───────────────┐
          │  Flipper Zero │   protobuf RPC
          └───────────────┘

Back up: connectionStream (broadcast) ─► ChangeNotifier ─► UI
         StreamBuilder is not used anywhere (0 matches)
```
