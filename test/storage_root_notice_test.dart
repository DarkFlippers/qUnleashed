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
import 'dart:async';
import 'dart:io' as io;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:qunleashed/components/storage_notice.dart';
import 'package:qunleashed/services/storage/documents_root.dart';
import 'package:qunleashed/theme/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

const String _title = 'Your files are not in Documents';
const String _action = 'Choose a folder';

/// The channel `pickFolder` reaches past the plugin's Dart layer with, on the
/// two platforms whose implementations swallow a refusal. Copied from
/// `folder_pick.dart` deliberately, the same way `folder_pick_test.dart` does:
/// a test that imported the constant could not notice it being renamed.
const MethodChannel _pickerChannel = MethodChannel(
  'miguelruivo.flutter.plugins.filepicker',
);

class _Support extends PathProviderPlatform {
  _Support(this.support);

  final String? support;

  @override
  Future<String?> getApplicationSupportPath() async => support;
}

void main() {
  late io.Directory tmp;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    tmp = await io.Directory.systemTemp.createTemp('qnotice');
  });

  final original = PathProviderPlatform.instance;
  tearDown(() async {
    PathProviderPlatform.instance = original;
    debugUseDocumentsCandidates(null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_pickerChannel, null);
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
  /// refusal is real and why it is not the production errno.
  io.Directory blocked(String name) {
    final file = io.File('${tmp.path}${io.Platform.pathSeparator}$name');
    file.writeAsStringSync('not a folder');
    return io.Directory('${file.path}${io.Platform.pathSeparator}Documents');
  }

  /// Runs [body] as if on Android, so `pickFolder` takes its method-channel
  /// branch and the handler the case installed is what answers. The desktop
  /// branch would reach `FilePicker.getDirectoryPath` and a real system
  /// dialog.
  ///
  /// Applied around the body and cleared in a `finally` rather than in a
  /// `setUp` and a teardown, for the reason `folder_pick_test.dart` writes
  /// down: `flutter_test` asserts every foundation debug variable is unset
  /// when the *body* ends, and a teardown runs after that check.
  Future<void> onAndroid(Future<void> Function() body) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      await body();
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  }

  /// Mounts the notice over a resolution that has already finished.
  ///
  /// [root] is handed to the widget when a case needs a resolution it cannot
  /// pre-warm - see `StorageRootNotice.root`. Otherwise the real one is run
  /// inside [WidgetTester.runAsync] first, because `Directory.create` is real
  /// file I/O and real I/O does not progress inside `testWidgets`' fake-async
  /// zone: left to the widget it would stay pending, nothing would be drawn,
  /// and every "nothing is drawn" case here would pass without resolving
  /// anything. `resolveDocumentsRoot` memoises a success, so by the time the
  /// widget asks, the future is already complete and a plain `pump` draws it.
  Future<void> pump(
    WidgetTester tester, {
    VoidCallback? onChanged,
    Future<DocumentsRoot>? root,
  }) async {
    if (root == null) {
      await tester.runAsync(resolveDocumentsRoot);
    }
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.dark, const Color(0xFFCC241D)),
        home: Scaffold(
          body: StorageRootNotice(root: root, onChanged: onChanged),
        ),
      ),
    );
    // One pump mounts and starts the `FutureBuilder`; the second draws what it
    // answered.
    await tester.pump();
    await tester.pump();
  }

  /// Advances both clocks until [done] holds, or fails saying it never did.
  ///
  /// `_pick` alternates between the two zones and neither tool moves both. It
  /// awaits two method channels - the folder picker's and
  /// `SharedPreferences`' - whose mock replies arrive on the *fake* zone's
  /// microtask queue, which only `pump` drains; and `Directory.create`, real
  /// file I/O that only the real event loop completes, which only `runAsync`
  /// runs.
  ///
  /// So the two rules this exists to keep, both of which hung this file past
  /// its own per-test timeout before they were understood:
  ///
  ///  * **no `WidgetTester` call inside `runAsync`.** A `tap` in there does
  ///    not come back.
  ///  * **never await a fake-zone future inside `runAsync`.** It suspends the
  ///    clock whose queue that future is waiting on, which is a deadlock the
  ///    per-test timeout cannot break either, because that timeout is itself a
  ///    fake timer.
  ///
  /// Bounded, and it asserts [done] rather than assuming the loop was long
  /// enough, so a wiring change that stops calling `onChanged` fails here
  /// instead of passing on a loop that ran out.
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
    debugUseDocumentsCandidates([blocked('Documents')]);
    PathProviderPlatform.instance = _Support(usable('Support').path);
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
    // Resolved here, where real I/O runs, so the future handed to the widget
    // is a *rejected* one and not a pending one. The distinction is the case:
    // nothing is drawn either way, and only this ordering proves the branch
    // being claimed is the one that ran.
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
    await pump(tester, root: pending.future);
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
    final support = usable('Support');
    PathProviderPlatform.instance = _Support(support.path);
    debugUseDocumentsCandidates([blocked('Documents')]);

    await pump(tester);

    expect(find.text(_title), findsOneWidget);
    expect(find.text(_action), findsOneWidget);
    expect(
      find.textContaining(
        '${support.path}${io.Platform.pathSeparator}$kAppDocumentsFolderName',
      ),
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

  testWidgets('choosing a folder takes the notice away and tells the host', (
    tester,
  ) async {
    final support = usable('Support');
    PathProviderPlatform.instance = _Support(support.path);
    debugUseDocumentsCandidates([blocked('Documents')]);
    final chosen = usable('Chosen');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_pickerChannel, (call) async {
          expect(call.method, 'dir');
          return chosen.path;
        });

    var told = 0;
    // `onChanged` is the synchronisation point, not a delay: the widget calls
    // it immediately after `chooseDocumentsRoot` has returned, so awaiting it
    // proves the choice was stored rather than guessing how long that takes.
    final changed = Completer<void>();
    await onAndroid(() async {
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
        'the notice stayed up over a folder the user had just chosen',
        () => find.text(_title).evaluate().isEmpty,
      );
    });

    expect(find.text(_title), findsNothing);
    expect(
      (await resolveDocumentsRoot()).directory.path,
      '${chosen.path}${io.Platform.pathSeparator}$kAppDocumentsFolderName',
    );
    expect(
      told,
      1,
      reason:
          'Settings -> Storage sized every area against the old root, so each '
          'figure on the page is about a folder the app no longer writes to',
    );
  });

  testWidgets('a cancelled pick changes nothing and leaves the notice up', (
    tester,
  ) async {
    // Null from `pickFolder` is a cancel, a refusal or a second pick, and it
    // is deliberately not distinguishable - with the cause already in the log.
    // Treated as a choice it would store an empty root.
    final support = usable('Support');
    PathProviderPlatform.instance = _Support(support.path);
    debugUseDocumentsCandidates([blocked('Documents')]);
    // Completed from inside the handler, so the assertions below run after the
    // pick actually happened. Without it they would all hold vacuously on a
    // button that had done nothing at all.
    final asked = Completer<void>();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_pickerChannel, (call) async {
          if (!asked.isCompleted) asked.complete();
          return null;
        });

    var told = 0;
    await onAndroid(() async {
      await pump(tester, onChanged: () => told++);

      await tester.tap(find.text(_action));
      await settleUntil(
        tester,
        'the button never reached the picker at all, so everything below '
        'would hold vacuously',
        () => asked.isCompleted,
      );
    });

    expect(find.text(_title), findsOneWidget);
    expect(told, 0);
    expect((await resolveDocumentsRoot()).kind, DocumentsRootKind.fallback);
  });
}
