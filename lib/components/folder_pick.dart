import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/guarded.dart';
import '../services/localization/l10n.dart';
import '../services/logging.dart';
import '../services/storage/picker_memory.dart';
import 'notification.dart';

export '../services/storage/picker_memory.dart' show PickerPlace;

/// The channel `file_picker` registers on Android and iOS.
///
/// Taken from the plugin, which since the 12.0.0 federated split declares it
/// in three places with the default [StandardMethodCodec]: `FilePickerAndroid`
/// (`android_file_picker`), `FilePickerDarwin` (`file_picker_darwin`), and
/// `MethodChannelFilePicker` in the platform interface, which
/// overrides nothing and is a dead default.
///
/// [pickFolder] sends `dir` with an empty argument map, and **the empty map is
/// load-bearing now where it used to be merely equal to the plugin's.** 13.x
/// sends arguments for `dir`: Darwin the title and the initial directory,
/// which its native side ignores for a directory panel, and Android
/// `androidSafOptions` - which flips a branch in `FileUtils.kt`, answering
/// `data.data.toString()`, a `content://…/tree/…` URI, instead of the
/// filesystem path `getFullPathFromTreeUri` resolves. Every caller here uses
/// the answer as a path. The app's own fall-back sends null for it too, since
/// `FilePicker.getDirectoryPath`'s default is `AndroidOptions` and not
/// `FilePickerAndroidOptions`, so both halves of this function agree only
/// while this map stays empty.
///
/// **Reaching past the plugin's Dart layer is the fix**, not a shortcut around
/// it. `android_file_picker`'s `getDirectoryPath` wraps its `dir` call in
/// `on PlatformException` and returns null for every code, printing it to the
/// console at most - never to anything the app reads. From Dart a refused
/// folder pick and a cancelled one are therefore the same value, and nothing
/// above it can tell them apart, which is #353. The call *we* make sees the
/// refusal.
///
/// That is what settled #353's "try upstream first", and it survived five
/// majors: a version bump would not fix this, and the 13.x bump did not.
///
/// At `^13.3.3` the method is still `dir` on both platforms; the argument map
/// is the thing that moved, which is the paragraph above. The two halves still
/// fail differently:
///
///  * **a renamed channel degrades.** `invokeMethod` throws
///    [MissingPluginException] before anything native runs, and [pickFolder]
///    falls back to the plugin's own call - the fix goes quiet, folder picks
///    keep working, and one line says so.
///  * **a renamed method used not to.** `FilePickerPlugin.java` called
///    `result.notImplemented()` for a type it could not resolve and then
///    carried on *without returning*, which latched the delegate for the life
///    of the process: the fall-back's call then got `already_active`, which
///    the plugin swallows, and every folder pick in the app answered null.
///    `FilePickerPlugin.kt`'s `else ->` branch now returns, so a renamed
///    method degrades like a renamed channel. `test/folder_pick_test.dart`
///    pins the method name against the plugin's own call anyway, rather than
///    against a copy of it - nothing in a compile can, and the latch is one
///    upstream change away from coming back.
///
/// **What would retire this file**: three upstream behaviours, not one.
/// `getDirectoryPath` rethrowing the way `pickFiles` already does, a folder
/// that stays open on iOS until the app gives it back ([_iosChannel]) - and
/// `dir` answering a path whatever `androidSafOptions` says, because while that
/// argument changes the kind of string that comes back, a copy of the call is
/// the only way to be sure which kind this app gets. Either in the plugin or
/// in a fork. Then the sites that use it could go back to the plugin's own
/// call - with their own `try` each, which is what
/// `picker_guard_test.dart`'s first rule is for. A fork was weighed and not
/// taken: it removes the two copied constants and costs a repository tracking
/// five platforms' native code, and it would not subsume this file anyway,
/// because the log tag, the sentence and the never-rejects contract still want
/// one place to live.
const String _pluginChannelName = 'miguelruivo.flutter.plugins.filepicker';

const MethodChannel _pluginChannel = MethodChannel(_pluginChannelName);

/// This app's own folder picker on iOS, `ios/Runner/FolderPicker.swift`, which
/// says why the plugin's is not enough (#707). `dir` answers the path, null for
/// a cancel or a second tap, or a failure, and the folder is open to the app
/// until `release`.
const MethodChannel _iosChannel = MethodChannel('qunleashed/folder_picker');

/// Its failure for a picked folder that does not open, which the user can do
/// something about: choose another.
const String _unreadable = 'folder_unreadable';

/// Whether the folder pick goes to the plugin's channel on this platform,
/// because the plugin's own call hides its failures there.
///
/// Android. Its implementation, `android_file_picker`, catches and answers
/// null. So does iOS's, `file_picker_darwin`, and the app does not use it.
///
/// The other targets need no workaround, for two different reasons. Linux and
/// Windows are Dart implementations that let a failure out: `file_picker_linux`
/// goes through the XDG desktop portal over D-Bus and lets its error through -
/// the `zenity` this used to name is gone from it - and Windows throws from its
/// COM call.
///
/// macOS is the one that changed shape. It is served by `file_picker_darwin`,
/// which answers `dir` on both Darwin platforms
/// (`case "dir", "getDirectoryPath":`), so the channel branch would reach real
/// native code there rather than earning a [MissingPluginException] and the
/// fall-back. It is left out all the same: its `getDirectoryPath` rethrows
/// nothing but `window_not_found`, which `registerWith` cannot produce, so the
/// swallow is the same - but the case below is native and no Dart call can see
/// past it, so taking the channel branch would buy a different null rather
/// than a cause.
///
/// **macOS keeps one case of #353 and nothing here can fix it.**
/// `handleDirectorySelection` in the Swift plugin answers
/// `result(url.path)` for an `OK` with a URL and `result(nil)` for everything
/// else - including an `OK` whose panel has no resolvable URL, under a comment
/// reading "User dismissed the dialog". That collapse is native, so no Dart
/// call can see past it.
///
/// Web is excluded outright: `defaultTargetPlatform` there reports the
/// *browser's* host platform, so a phone browser would take the channel
/// branch, get [MissingPluginException] and log the fall-back line on every
/// pick with nothing actually wrong - polluting the one line in this file that
/// is supposed to mean something.
///
/// It is a guard on a path that cannot run today and cannot be tested either:
/// the app does not build for web at all (`services/` imports `dart:io`,
/// flipperlib `dart:ffi`), and `kIsWeb` is a compile-time `false` under the
/// VM, so a mutation that removes this line survives the suite. Kept anyway,
/// because one word is cheaper than the failure it describes and the shipped
/// targets are Android, iOS and four desktops.
bool get _pluginHidesFolderFailures =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

bool get _iOS => !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;

/// The page whose folder pick is on screen or on its way there, so a second one
/// is not started. Once that page is gone its pick opens nothing, and nobody is
/// waiting for one it has open, so neither refuses the next page's.
///
/// The platform allows one picker at a time and says so badly: Android
/// answers `already_active` (`FilePickerDelegate.kt`). Surfacing that would
/// report a double tap as a failed pick, which is a wrong sentence rather than
/// a missing one.
///
/// Not on iOS, which can close a picker without telling anyone: its pick then
/// never answers. Only `FolderPicker` sees that, when the next pick reaches it,
/// so it is the one to refuse a second tap there. Refused here, folder picks
/// would do nothing until the user left the page.
///
/// Not an `_isPicking` on one page, because the platform's limit is
/// app-wide - `flibler/project/page.dart`'s button, for one, is enabled
/// between the tap and the system dialog appearing.
///
/// **It covers the folder half only.** File picks and saves do not come through
/// here, and each surface that opens one refuses a second tap itself where
/// [refusesSecondTap] says to (#489). Some also disable the control, which is
/// the better shape, because the user sees why nothing happened.
/// `test/picker_wait_test.dart` holds most of them. One seam owning both would
/// be the general answer and is bigger than #353.
BuildContext? _picking;

/// Opens the system folder picker and answers the chosen directory, or null.
///
/// **Never rejects.** Null means the user cancelled, the pick failed, a pick
/// was already open or on its way, or the page was gone before the picker could
/// open, and those are deliberately not distinguishable to
/// the caller: a cancellation is by far the common case and a sentence on
/// every cancel is worse than silence, so a failure is reported from in
/// here - one line at [LogService.caught] under [what], and a sentence on
/// screen - before null goes back. A caller that returns silently on null is
/// therefore right, and there is no shape of caller that is wrong: this is
/// reached from `VoidCallback` taps and sheet entries whose rejection would
/// have no listener at all and would reach the zone as a fatal error, which is
/// QUNLEASHED-K's mechanism and why `test/picker_guard_test.dart` exists.
///
/// [what] is the log line's subject, in `[Area] what it was doing` form, as
/// `guarded()` takes it. The sentence on screen says little about the cause -
/// the folder picks share three between them - so the line is the only thing
/// that can tell a refused tree URI from a dead portal, and one tag per surface
/// is what makes a report readable. `test/picker_guard_test.dart` holds that
/// the tags are distinct.
///
/// [place] is where the picker opens and what it remembers the chosen folder
/// as - see [PickerPlace]. Required, so a new surface cannot open at the root
/// by leaving it out.
///
/// [dialogTitle] and [place] reach the desktop pickers only. On Android and
/// iOS the plugin drops a title and a starting folder both, and so does the
/// channel call here; [pickerStart] answers null there and nothing is
/// remembered.
///
/// **For a page that iOS does not have.** There the folder has to be given
/// back, which [withPickedFolder] does. `test/picker_guard_test.dart` names the
/// two pages that call this one: both keep the path for later.
Future<String?> pickFolder(
  BuildContext context, {
  required String what,
  required String dialogTitle,
  required PickerPlace place,
}) async {
  if (!_iOS && (_picking?.mounted ?? false)) return null;
  final Object page = _picking = context;
  try {
    if (_iOS) return await _iosChannel.invokeMethod<String>('dir');
    if (_pluginHidesFolderFailures) {
      try {
        return await _pluginChannel.invokeMethod<String>(
          'dir',
          const <String, dynamic>{},
        );
      } on MissingPluginException {
        // The channel moved, or the plugin is not registered on this build.
        // Fall through to its own call rather than reporting every pick as
        // failed: that answers null the way it always did, which is the
        // behaviour this function improves on, not one it can break.
        //
        // Recorded because the fall-through is a silent loss of the fix - a
        // major bump that renames the channel leaves folder picks working and
        // refusals invisible again, which is the state #353 describes and
        // nothing else would say. Nobody is paged for it: this is the one line
        // that tells a reader of a report which half of this function ran, and
        // `LogService`'s fold keeps a run of them at one line per surface.
        LogService.caught(
          '$what fell back to the plugin: no handler on $_pluginChannelName',
        );
      }
    }
    final start = await pickerStart(place);
    if (!context.mounted) return null;
    // Deprecated for `pickDirectory()`, which on Android always answers a
    // `content://` tree URI, and every caller uses the answer as a path
    // (`_pluginChannelName`'s doc). #523.
    // ignore: deprecated_member_use
    final picked = await FilePicker.getDirectoryPath(
      dialogTitle: dialogTitle,
      initialDirectory: start,
    );
    await rememberPickerFolder(place, picked);
    return picked;
  } catch (e, st) {
    LogService.caught('$what failed: ${LogService.describe(e, st)}');
    try {
      if (context.mounted) {
        context.showNotification(
          // `fmFolderPickUnsupported` is "Choosing a folder is not supported
          // on this platform", and a missing implementation is the one failure
          // it describes correctly - the `fm` in the name is where it was
          // first needed, not what it means. Everything else but a folder that
          // does not open gets `commonPickFailed`, including a Linux desktop
          // whose portal will not answer: saying which piece is missing would
          // be a new string, which is the translation branch's call (ADR 0016).
          switch (e) {
            MissingPluginException() => context.l10n.fmFolderPickUnsupported,
            PlatformException(code: _unreadable) =>
              context.l10n.commonFolderUnreadable,
            _ => context.l10n.commonPickFailed,
          },
          type: QNotificationType.error,
        );
      }
    } catch (e2, st2) {
      // The line above is the record, so this cannot be the thing that
      // rejects: `showNotification` reads the root [Overlay] and the theme's
      // `appColors` off the context it was handed, and callers with no
      // `try` between them rely on the promise in this function's first
      // sentence. `guarded.dart`'s innermost fallback is the same shape, and
      // for the same reason.
      LogService.caught(
        '$what could not be shown: ${LogService.describe(e2, st2)}',
      );
    }
    return null;
  } finally {
    if (identical(_picking, page)) _picking = null;
  }
}

/// [pickFolder], and [use] with the folder it answered: what [use] answers, or
/// null when there is no folder. Rejects only with what [use] throws.
///
/// iOS lets the app into the folder until [use] is done and not after, so all
/// reading and writing there has to have ended by then. A folder never given
/// back leaks, and enough of them stop the app from opening more until it is
/// restarted.
Future<T?> withPickedFolder<T>(
  BuildContext context, {
  required String what,
  required String dialogTitle,
  required PickerPlace place,
  required Future<T> Function(String folder) use,
}) async {
  final folder = await pickFolder(
    context,
    what: what,
    dialogTitle: dialogTitle,
    place: place,
  );
  if (folder == null) return null;
  try {
    return await use(folder);
  } finally {
    if (_iOS) {
      unawaited(
        guarded(
          '[Paths] giving back a picked folder',
          () => _iosChannel.invokeMethod<void>('release', folder),
        ),
      );
    }
  }
}
