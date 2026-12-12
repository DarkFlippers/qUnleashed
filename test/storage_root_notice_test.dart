// The user-facing half of #514: being told where the app's folder went.
//
// `appDocumentsDirectory` now falls back to the application support folder
// when no Documents folder on the machine will hold a directory, which keeps
// the app working on the three installs in QUNLEASHED-5. That trade is silent,
// and silence is the failure CLAUDE.md puts first: the user's keys, dumps and
// IR library are somewhere they did not put them, every other sentence in the
// app says `Documents/qUnleashed`, and nothing would otherwise connect the
// two. `StorageRootNotice`'s own doc has the rest of that argument.
//
// So the notice has to appear for exactly one state and stay out of the way of
// the others, which is what most of these cases are about.
// `documents_root_test.dart` covers the chain itself, and
// `documents_root_fakes.dart` the fixture both files share.
//
// Every case that taps the button is a mixed-zone case: `runUntil`'s doc in
// `pump_until.dart` has the three rules, including the two that hung this file
// past its own per-test timeout while it was being written. Each of them also
// settles on a post-condition of `_pick` having **finished**, never on one of
// it having started - a review found the cancel case settling on the picker
// being *entered*, which left its assertions running against a continuation
// still on the queue, non-vacuous only because that chain happened to be
// microtask-only.
import 'dart:async';
import 'dart:io' as io;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/storage_notice.dart';
import 'package:qunleashed/services/storage/documents_root.dart';
import 'package:qunleashed/theme/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'documents_root_fakes.dart';
import 'picker_fakes.dart';
import 'pump_until.dart';
import 'refusing_prefs.dart';

const String _title = 'Your files are not in Documents';
const String _action = 'Choose a folder';

/// Hoisted, because `buildAppTheme` runs an HSL loop per call and every case
/// here mounts the same one — `folder_pick_test.dart` and `pump_fresh.dart`'s
/// `fitTheme` do the same for the same reason.
final ThemeData _theme = buildAppTheme(
  Brightness.dark,
  const Color(0xFFCC241D),
);

/// What a mounted notice hands back to a case that taps its button.
typedef _Mounted = ({Completer<void> changed, int Function() told});

void main() {
  late io.Directory tmp;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    tmp = useTempRoot();
  });

  final originalPicker = FilePickerPlatform.instance;
  tearDown(() {
    FilePickerPlatform.instance = originalPicker;
    debugUseDocumentsCandidates(null);
  });

  io.Directory usable(String name) => usableUnder(tmp, name);

  /// Puts the app in the fallback, which is the only state that draws.
  io.Directory inFallback() {
    final support = usable('Support');
    useStubPathProvider(StubPathProvider(support: support.path));
    debugUseDocumentsCandidates([blockedUnder(tmp, 'Documents')]);
    return support;
  }

  /// The notice's one button, or null while a pick is open.
  VoidCallback? buttonAction(WidgetTester tester) =>
      tester.widget<OutlinedButton>(find.byType(OutlinedButton)).onPressed;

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
  ///
  /// The returned signal is what a tapping case waits on, and it is the
  /// widget's own `onChanged` rather than a delay: the notice calls it
  /// immediately after `chooseDocumentsRoot` returns, so waiting for it proves
  /// the choice was stored instead of guessing how long that takes.
  Future<_Mounted> pump(
    WidgetTester tester, {
    Future<DocumentsRoot> Function()? resolve,
  }) async {
    if (resolve == null) {
      await tester.runAsync(resolveDocumentsRoot);
    }
    var told = 0;
    final changed = Completer<void>();
    await tester.pumpWidget(
      MaterialApp(
        theme: _theme,
        home: Scaffold(
          body: StorageRootNotice(
            resolve: resolve,
            onChanged: () {
              told++;
              if (!changed.isCompleted) changed.complete();
            },
          ),
        ),
      ),
    );
    // One pump mounts and starts the `FutureBuilder`; the second draws what it
    // answered.
    await tester.pump();
    await tester.pump();
    return (changed: changed, told: () => told);
  }

  /// Waits for `_pick` to get as far as telling the host.
  Future<void> waitForChange(WidgetTester tester, _Mounted mounted) => runUntil(
    tester,
    () => mounted.changed.isCompleted,
    reason: 'the pick never got as far as telling the host',
  );

  /// Waits for [fragment] to appear on screen.
  Future<void> waitForText(
    WidgetTester tester,
    String fragment, {
    required String reason,
  }) => runUntil(
    tester,
    () => find.textContaining(fragment).evaluate().isNotEmpty,
    reason: reason,
  );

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
    debugUseDocumentsCandidates([blockedUnder(tmp, 'Documents')]);
    useStubPathProvider(StubPathProvider());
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

    late _Mounted mounted;
    await onPlatform(TargetPlatform.android, () async {
      mounted = await pump(tester);
      expect(find.text(_title), findsOneWidget);

      await tester.tap(find.text(_action));
      await waitForChange(tester, mounted);
      await waitForText(
        tester,
        'restart the app',
        reason:
            'the confirmation never appeared, so the tail of _pick - the '
            'mounted check and the sentence the user reads - never ran',
      );
    });

    expect(find.text(_title), findsNothing);
    expect((await resolveDocumentsRoot()).directory.path, appFolderIn(chosen));
    expect(
      mounted.told(),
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
    // falling through - and announcing the resolution read "qUnleashed will
    // keep its files in ...\AppData\..." in green, naming a folder the user
    // had not chosen, with the notice they had just tried to clear still
    // underneath it.
    final support = inFallback();
    answerFolderPick(path: blockedUnder(tmp, 'Refused').path);

    await onPlatform(TargetPlatform.android, () async {
      final mounted = await pump(tester);
      await tester.tap(find.text(_action));
      await waitForChange(tester, mounted);
      await waitForText(
        tester,
        'could not create its folder',
        reason: 'nothing was said about the folder the chain would not use',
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
    //
    // `useRefusingPrefs` and not a local store of its own: a hand-rolled one
    // refused only `setValue`, so `remove` still succeeded through it and
    // `forgetFallback` behaved like no real backend does.
    useRefusingPrefs();
    inFallback();
    answerFolderPick(path: usable('Chosen').path);

    await onPlatform(TargetPlatform.android, () async {
      final mounted = await pump(tester);
      await tester.tap(find.text(_action));
      await waitForChange(tester, mounted);
      await waitForText(
        tester,
        'until you close the app',
        reason: 'nothing was said about the choice not being saved',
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

    late _Mounted mounted;
    await onPlatform(TargetPlatform.android, () async {
      mounted = await pump(tester);

      await tester.tap(find.text(_action));
      // Both halves, and both are post-conditions of `_pick` having finished:
      // the picker was reached at all, and the `finally` has re-enabled the
      // button.
      await runUntil(
        tester,
        () => calls.isNotEmpty && buttonAction(tester) != null,
        reason:
            'the pick never ran, or never finished, so everything below '
            'would hold vacuously',
      );
    });

    expect(find.text(_title), findsOneWidget);
    expect(mounted.told(), 0);
    expect((await resolveDocumentsRoot()).kind, DocumentsRootKind.fallback);
  });

  testWidgets('the button is disabled while the dialog is open', (
    tester,
  ) async {
    // The platform allows one picker at a time and `pickFolder` answers null
    // for a second call, which here would read as a cancel and leave the
    // button looking dead.
    inFallback();
    final gate = Completer<void>();
    answerFolderPick(path: usable('Chosen').path, gate: gate);

    await onPlatform(TargetPlatform.android, () async {
      await pump(tester);
      expect(buttonAction(tester), isNotNull);

      await tester.tap(find.text(_action));
      await tester.pump();

      expect(buttonAction(tester), isNull);

      gate.complete();
      await runUntil(
        tester,
        () => find.text(_action).evaluate().isEmpty,
        reason:
            'the pick never finished, so a stuck dialog leaves the button '
            'dead',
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
      await runUntil(
        tester,
        () => stub.calls > 0,
        reason: 'the desktop picker was never reached',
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
