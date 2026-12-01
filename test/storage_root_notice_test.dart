// The user-facing half of #514: being told where the app's folder went.
//
// `appDocumentsDirectory` now falls back to the application support folder
// when no Documents folder on the machine will hold a directory, which keeps
// the app working on the three installs in QUNLEASHED-5. That trade is silent,
// and silence is the failure CLAUDE.md puts first: the user's keys, dumps and
// IR library are somewhere they did not put them, every other sentence in the
// app says `Documents/qUnleashed`, and nothing would otherwise connect the
// two.
//
// So this notice has to appear for exactly one of the three outcomes, and the
// two it must stay out of the way of are the point of most of the cases here.
// `documents_root_test.dart` covers the chain itself.
//
// ## The two clocks
//
// Every case that taps the button is a mixed-zone case, and `settleUntil`'s
// doc has the rules. The short version: `_pick` awaits two method channels,
// whose mock replies arrive on the *fake* zone's microtask queue and are only
// drained by `pump`, and `Directory.create`, which only the real event loop
// completes and only `runAsync` runs. Neither tool alone moves both, and
// blocking in one of them deadlocks past the per-test timeout - which is
// itself a fake timer.
//
// Each of those cases also settles on a post-condition of `_pick` having
// **finished**, never on one of it having started. A review found the cancel
// case settling on the picker being *entered*, which left its three
// assertions running against a `_pick` still sitting on the microtask queue -
// non-vacuous only because `FakeAsync.elapse` opens with a flush and that one
// continuation happened to be microtask-only. One timer anywhere in the chain
// and `expect(told, 0)` would have degraded into "it had not got there yet",
// which a mutant treating a cancel as a choice passes.
import 'dart:async';
import 'dart:io' as io;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:qunleashed/components/storage_notice.dart';
import 'package:qunleashed/services/storage/documents_root.dart';
import 'package:qunleashed/theme/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

import 'picker_fakes.dart';

const String _title = 'Your files are not in Documents';
const String _action = 'Choose a folder';

/// Answers [support] for the application support folder and nothing else.
///
/// The last candidate in the chain, except on an install that has already
/// settled outside Documents, where `_candidates` offers it first. The base
/// `PathProviderPlatform` **throws** `UnimplementedError` for it and the
/// default instance throws from an unhandled channel, so "there is no
/// fallback" is a state a case has to ask for with `_Support(null)` - the
/// chain catches whichever it is either way.
class _Support extends PathProviderPlatform {
  _Support(this.support);

  final String? support;

  @override
  Future<String?> getApplicationSupportPath() async => support;
}

/// A store that reads back but refuses every write.
///
/// `persistSetting`'s own doc: "a write can fail without throwing" - on
/// Android the legacy backend returns `Editor.commit()` straight through, and
/// Windows and Linux answer the same way when the preferences file cannot be
/// written. There is no other way to reach that branch, and the branch is the
/// difference between telling the user their choice will outlive the session
/// and telling them it will not.
class _RefusingStore extends InMemorySharedPreferencesStore {
  _RefusingStore() : super.empty();

  @override
  Future<bool> setValue(String valueType, String key, Object value) async =>
      false;
}

void main() {
  late io.Directory tmp;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    tmp = await io.Directory.systemTemp.createTemp('qnotice');
  });

  final original = PathProviderPlatform.instance;
  final originalPicker = FilePickerPlatform.instance;
  tearDown(() async {
    PathProviderPlatform.instance = original;
    FilePickerPlatform.instance = originalPicker;
    debugUseDocumentsCandidates(null);
    try {
      await tmp.delete(recursive: true);
    } catch (_) {
      // Under the system temp directory either way.
    }
  });

  io.Directory usable(String name) {
    final dir = io.Directory('${tmp.path}${io.Platform.pathSeparator}$name');
    dir.createSync(recursive: true);
    return dir;
  }

  /// A directory `create(recursive: true)` genuinely refuses, because its
  /// parent is a file. See `documents_root_test.dart`'s header for why the
  /// refusal is real and why its errno is not the production one.
  io.Directory blocked(String name) {
    final file = io.File('${tmp.path}${io.Platform.pathSeparator}$name');
    file.writeAsStringSync('not a folder');
    return io.Directory('${file.path}${io.Platform.pathSeparator}Documents');
  }

  String appFolderIn(io.Directory parent) =>
      '${parent.path}${io.Platform.pathSeparator}$kAppDocumentsFolderName';

  /// Puts the app in the fallback, which is the only state that draws.
  io.Directory inFallback() {
    final support = usable('Support');
    PathProviderPlatform.instance = _Support(support.path);
    debugUseDocumentsCandidates([blocked('Documents')]);
    return support;
  }

  /// Runs [body] as if on [platform].
  ///
  /// Applied around the body and cleared in a `finally` rather than in a
  /// `setUp` and a teardown, for the reason `folder_pick_test.dart` writes
  /// down: `flutter_test` asserts every foundation debug variable is unset
  /// when the *body* ends, and a teardown runs after that check.
  Future<void> onPlatform(
    TargetPlatform platform,
    Future<void> Function() body,
  ) async {
    debugDefaultTargetPlatformOverride = platform;
    try {
      await body();
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  }

  /// The notice's one button, or null while a pick is open.
  VoidCallback? buttonAction(WidgetTester tester) =>
      tester.widget<OutlinedButton>(find.byType(OutlinedButton)).onPressed;

  /// Advances both clocks until [done] holds, or fails saying it did not.
  ///
  /// Bounded, and it asserts [done] rather than assuming the loop was long
  /// enough, so a wiring change that stops the thing being waited for fails
  /// here instead of passing on a loop that ran out.
  Future<void> settleUntil(
    WidgetTester tester,
    String what,
    bool Function() done,
  ) async {
    const tick = Duration(milliseconds: 5);
    for (var i = 0; i < 100 && !done(); i++) {
      await tester.pump(tick);
      await tester.runAsync(() => Future<void>.delayed(tick));
    }
    expect(done(), isTrue, reason: what);
  }

  /// Mounts the notice over a resolution that has already finished.
  ///
  /// [resolve] is handed to the widget when a case needs a resolution it
  /// cannot pre-warm - see `StorageRootNotice.resolve`. Otherwise the real one
  /// is run inside [WidgetTester.runAsync] first, because `Directory.create`
  /// is real file I/O and real I/O does not progress inside `testWidgets`'
  /// fake-async zone: left to the widget it would stay pending, nothing would
  /// be drawn, and every "nothing is drawn" case here would pass without
  /// resolving anything. `resolveDocumentsRoot` memoises a success, so by the
  /// time the widget asks, the future is already complete and a plain `pump`
  /// draws it.
  Future<void> pump(
    WidgetTester tester, {
    VoidCallback? onChanged,
    Future<DocumentsRoot> Function()? resolve,
  }) async {
    if (resolve == null) {
      await tester.runAsync(resolveDocumentsRoot);
    }
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.dark, const Color(0xFFCC241D)),
        home: Scaffold(
          body: StorageRootNotice(resolve: resolve, onChanged: onChanged),
        ),
      ),
    );
    // One pump mounts and starts the `FutureBuilder`; the second draws what it
    // answered.
    await tester.pump();
    await tester.pump();
  }

  testWidgets('nothing is drawn for the ordinary Documents folder', (
    tester,
  ) async {
    debugUseDocumentsCandidates([usable('Documents')]);

    await pump(tester);

    expect(find.text(_title), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('nothing is drawn for a folder the user chose', (tester) async {
    // A choice is not news. Without this the notice would stay up for the
    // life of the install after the user had already fixed the problem, which
    // makes the one route out of the fallback look like it did nothing.
    inFallback();
    await chooseDocumentsRoot(usable('Chosen'));

    await pump(tester);

    expect(find.text(_title), findsNothing);
  });

  testWidgets('nothing is drawn when the folder could not be resolved at all', (
    tester,
  ) async {
    // The Android case: a refused `MANAGE_EXTERNAL_STORAGE`, where
    // `PermissionNotice` is already on this screen with the right sentence and
    // a button that grants it. Two notices about one folder, one of them
    // naming a cause that does not exist, is worse than one.
    debugUseDocumentsCandidates([blocked('Documents')]);
    PathProviderPlatform.instance = _Support(null);
    // Resolved here, where real I/O runs, so the case proves the real chain
    // refuses before standing in for it. Nothing is drawn for a *pending*
    // future either, and only this ordering tells the two apart.
    final failed = await tester.runAsync(
      () => resolveDocumentsRoot().then<DocumentsRoot?>(
        (r) => r,
        onError: (_, _) => null,
      ),
    );
    expect(failed, isNull, reason: 'the chain has to have refused');

    // A `Completer` and not `Future.error`, which would reject in the
    // microtask after it was built - before the `FutureBuilder` had
    // subscribed - and arrive at the test framework as an unhandled error
    // rather than at the widget.
    final pending = Completer<DocumentsRoot>();
    await pump(tester, resolve: () => pending.future);
    pending.completeError(
      const io.FileSystemException('nowhere to put it'),
      StackTrace.empty,
    );
    await tester.pump();

    expect(find.text(_title), findsNothing);
    expect(
      tester.takeException(),
      isNull,
      reason:
          'the rejection is the FutureBuilder\'s to hold - reaching the zone '
          'it would be an unlabelled [uncaught] raised by drawing a screen',
    );
  });

  testWidgets('the fallback is drawn, naming the folder the files are in', (
    tester,
  ) async {
    final support = inFallback();

    await pump(tester);

    expect(find.text(_title), findsOneWidget);
    expect(find.text(_action), findsOneWidget);
    expect(
      find.textContaining(appFolderIn(support)),
      findsOneWidget,
      reason:
          'the path is the whole content of the notice - "somewhere else" '
          'leaves the user no better off than the silence it replaces',
    );
    expect(
      find.textContaining('permission'),
      findsNothing,
      reason:
          'there is no permission to grant on a desktop, and sending the user '
          'to look for one would strand them',
    );
  });

  testWidgets('choosing a folder takes the notice away and says so', (
    tester,
  ) async {
    inFallback();
    final chosen = usable('Chosen');
    answerFolderPick(path: chosen.path);

    var told = 0;
    // `onChanged` is a synchronisation point, not a delay: the widget calls it
    // immediately after `chooseDocumentsRoot` has returned, so awaiting it
    // proves the choice was stored rather than guessing how long that takes.
    final changed = Completer<void>();
    await onPlatform(TargetPlatform.android, () async {
      await pump(
        tester,
        onChanged: () {
          told++;
          if (!changed.isCompleted) changed.complete();
        },
      );
      expect(find.text(_title), findsOneWidget);

      await tester.tap(find.text(_action));
      await settleUntil(
        tester,
        'the pick never got as far as telling the host',
        () => changed.isCompleted,
      );
      await settleUntil(
        tester,
        'the confirmation never appeared, so the tail of _pick - the mounted '
        'check and the sentence the user reads - never ran',
        () => find.textContaining('restart the app').evaluate().isNotEmpty,
      );
    });

    expect(find.text(_title), findsNothing);
    expect((await resolveDocumentsRoot()).directory.path, appFolderIn(chosen));
    expect(
      told,
      1,
      reason:
          'Settings -> Storage sized every area against the old root, so each '
          'figure on the page is about a folder the app no longer writes to',
    );
  });

  testWidgets('a folder the chain refuses is not announced as the new one', (
    tester,
  ) async {
    // The pick is *stored*, not proven. A read-only drive, an ACL the picker
    // was happy with, or a share that dropped in between leaves the chain
    // falling through to the folder it was already using - and announcing the
    // resolution read "qUnleashed will keep its files in ...\AppData\..." in
    // green, naming a folder the user had not chosen, with the notice they had
    // just tried to clear still underneath it.
    final support = inFallback();
    final refused = blocked('Refused');
    answerFolderPick(path: refused.path);

    final changed = Completer<void>();
    await onPlatform(TargetPlatform.android, () async {
      await pump(
        tester,
        onChanged: () {
          if (!changed.isCompleted) changed.complete();
        },
      );
      await tester.tap(find.text(_action));
      await settleUntil(
        tester,
        'the pick never got as far as telling the host',
        () => changed.isCompleted,
      );
      await settleUntil(
        tester,
        'nothing was said about the folder the chain would not use',
        () => find
            .textContaining('could not create its folder')
            .evaluate()
            .isNotEmpty,
      );
    });

    expect(
      find.textContaining('restart the app'),
      findsNothing,
      reason: 'and certainly not the success sentence',
    );
    expect(
      find.text(_title),
      findsOneWidget,
      reason: 'the app is still in the fallback, so the notice still applies',
    );
    expect((await resolveDocumentsRoot()).directory.path, appFolderIn(support));
  });

  testWidgets('a choice that will not persist is not promised for ever', (
    tester,
  ) async {
    // The confirmation says "restart the app to use the new folder
    // everywhere", which is false when the write did not stick: the next
    // launch resolves somewhere else and the keys written after the pick are
    // left in a folder the app no longer looks at. `persistSetting` already
    // says so at `warn`; what this is about is the sentence the user reads.
    inFallback();
    final chosen = usable('Chosen');
    answerFolderPick(path: chosen.path);

    final changed = Completer<void>();
    await onPlatform(TargetPlatform.android, () async {
      await pump(
        tester,
        onChanged: () {
          if (!changed.isCompleted) changed.complete();
        },
      );
      // Swapped in after the notice has resolved, so the reads above still
      // work and only the write refuses.
      SharedPreferencesStorePlatform.instance = _RefusingStore();

      await tester.tap(find.text(_action));
      await settleUntil(
        tester,
        'the pick never got as far as telling the host',
        () => changed.isCompleted,
      );
      await settleUntil(
        tester,
        'nothing was said about the choice not being saved',
        () => find
            .textContaining('until you close the app')
            .evaluate()
            .isNotEmpty,
      );
    });

    expect(
      find.textContaining('restart the app'),
      findsNothing,
      reason: 'which is the sentence that would have been untrue',
    );
  });

  testWidgets('a cancelled pick changes nothing and leaves the notice up', (
    tester,
  ) async {
    // Null from `pickFolder` is a cancel, a refusal or a second pick, and it
    // is deliberately not distinguishable - with the cause already in the log.
    // Treated as a choice it would store an empty root.
    inFallback();
    final calls = <MethodCall>[];
    answerFolderPick(calls: calls);

    var told = 0;
    await onPlatform(TargetPlatform.android, () async {
      await pump(tester, onChanged: () => told++);

      await tester.tap(find.text(_action));
      // Both halves, and both are post-conditions of `_pick` having finished:
      // the picker was reached at all, and the `finally` has re-enabled the
      // button. Settling on the picker being *entered* is what made this case
      // accidentally non-vacuous before.
      await settleUntil(
        tester,
        'the pick never ran, or never finished, so everything below would '
        'hold vacuously',
        () => calls.isNotEmpty && buttonAction(tester) != null,
      );
    });

    expect(find.text(_title), findsOneWidget);
    expect(told, 0);
    expect((await resolveDocumentsRoot()).kind, DocumentsRootKind.fallback);
  });

  testWidgets('the button is disabled while the dialog is open', (
    tester,
  ) async {
    // The platform allows one picker at a time and `pickFolder` answers null
    // for a second call, which here would read as a cancel and leave the
    // button looking dead.
    inFallback();
    final chosen = usable('Chosen');
    final gate = Completer<void>();
    answerFolderPick(path: chosen.path, gate: gate);

    await onPlatform(TargetPlatform.android, () async {
      await pump(tester);
      expect(buttonAction(tester), isNotNull);

      await tester.tap(find.text(_action));
      await tester.pump();

      expect(buttonAction(tester), isNull);

      gate.complete();
      await settleUntil(
        tester,
        'the pick never finished, so a stuck dialog leaves the button dead',
        () => find.text(_action).evaluate().isEmpty,
      );
    });
  });

  testWidgets('the desktop pick opens in its own place, with its own title', (
    tester,
  ) async {
    // The cases above run on Android, whose channel branch returns before
    // `pickerStart` and `rememberPickerFolder` - so without this one both
    // `PickerPlace.storageRoot` and `storageRootPickTitle` are passed and
    // never consumed, and mutating the place to `PickerPlace.disk` survives
    // the suite. The consequence is the one the enum's own doc names: the
    // next *file* pick opens in the parent of the app's data folder.
    inFallback();
    final chosen = usable('Chosen');
    final stub = StubFilePicker(folder: chosen.path);
    FilePickerPlatform.instance = stub;

    await onPlatform(TargetPlatform.windows, () async {
      await pump(tester);
      await tester.tap(find.text(_action));
      await settleUntil(
        tester,
        'the desktop picker was never reached',
        () => stub.calls > 0,
      );
    });

    expect(stub.title, 'Choose where qUnleashed keeps its files');
    final prefs = await SharedPreferences.getInstance();
    expect(
      prefs.getString('picker_last_storage_root'),
      chosen.path,
      reason:
          'remembered against this pick\'s own place, so it cannot move where '
          'a file pick opens',
    );
  });
}
