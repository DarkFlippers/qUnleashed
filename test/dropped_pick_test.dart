// An upload of picked files when some of them, or all, cannot be read. #354.
//
// Android's side of it. The picker plugin used to copy the chosen files and
// leave out one it could not read, so five were chosen, four were uploaded, and
// the app said "Uploaded 4 file(s)". Now it hands each over as it is, the app
// makes the copies, and so it knows which failed.
//
// Through the plugin's own Dart code, against a stand-in for its Android side:
// what is asked of it and what it makes of the answer are half of the fix. A
// pick that fails altogether is `unguarded_pick_test.dart`'s.
import 'dart:async';
import 'dart:io';

import 'package:android_file_picker/android_file_picker.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flipperlib/flipperlib.dart' show FlipperRequestPriority;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/archive/browser/page.dart';
import 'package:qunleashed/pages/devices/controllers/device.dart';
import 'package:qunleashed/services/localization/l10n.dart';
import 'package:qunleashed/services/logging.dart';

import 'archive_fakes.dart';
import 'card_flipper.dart';
import 'documents_root_fakes.dart';
import 'firmware_fixture.dart';
import 'incoming_fakes.dart';
import 'kept_lines.dart';
import 'picker_fakes.dart';
import 'pump_until.dart';

/// Refuses its next task once [refusal] is set, which an upload throws on.
class _Flipper extends CardFlipper {
  _Flipper() : super({'/ext/notes.txt': ''});

  Object? refusal;

  @override
  Future<T> runTask<T>(
    FlipperRequestPriority priority,
    Future<T> Function() body,
  ) {
    final error = refusal;
    if (error == null) return super.runTask(priority, body);
    refusal = null;
    return Future.error(error);
  }
}

String _address(String name) => 'content://files/document/$name';

void main() {
  late DeviceController device;
  late _Flipper flipper;
  late FakePhone phone;

  setUp(() {
    recordKeptLines();
    (device, _) = mountedDevice();
    holdDragAndDropPlugin();
    flipper = _Flipper();
    phone = FakePhone();
    FilePickerPlatform.instance = FilePickerAndroid();
  });

  Future<void> open(WidgetTester tester) async {
    await tester.pumpWidget(
      wrapWithDevice(FileManagerPage(client: flipper), device),
    );
    await tester.pumpAndSettle();
  }

  /// Opens the browser, then the sheet behind its button, then taps Upload
  /// files.
  Future<void> tapUpload(WidgetTester tester) async {
    if (find.byType(FileManagerPage).evaluate().isEmpty) await open(tester);
    await tester.tap(find.byIcon(Icons.add));
    await tester.pumpAndSettle();
    // No settling: the row of a transfer has a bar that moves until it is over.
    await tester.tap(find.text(l10nGlobal.fmUploadFiles));
    await tester.pump();
  }

  /// Picks a file of each name, one that cannot be read unless it is in
  /// [FakePhone.documents].
  void pick(List<String> names, {List<MethodCall>? calls}) => answerFilePick([
    for (final name in names) (_address(name), name),
  ], calls: calls);

  Future<void> noCopies(WidgetTester tester) => runUntil(
    tester,
    () => phone.copies.listSync().isEmpty,
    reason: 'the copies are deleted',
  );

  testWidgets('what could be read is uploaded, and the rest is named', (
    tester,
  ) async {
    final calls = <MethodCall>[];
    phone.documents.addAll({_address('a.sub'): 'a', _address('c.sub'): 'c'});
    pick(['a.sub', 'b.sub', 'c.sub'], calls: calls);
    await tapUpload(tester);

    await shows(
      tester,
      find.text(
        '${l10nGlobal.fmUploaded(2)}\n'
        '${l10nGlobal.fmPickUnreadable(1, 'b.sub')}',
      ),
    );
    expect(find.byIcon(Icons.warning_amber_rounded), findsOneWidget);
    expect(
      calls.single.arguments,
      containsPair('androidSafOptions', containsPair('copyToCache', false)),
    );
    expect(held(flipper, '/ext'), {
      'notes.txt': '',
      'a.sub': 'a',
      'c.sub': 'c',
    });
    await noCopies(tester);
  });

  testWidgets('when none could be read, that is all it says', (tester) async {
    pick(['a.sub', 'b.sub', 'c.sub']);
    await tapUpload(tester);

    await shows(
      tester,
      find.text(l10nGlobal.fmPickUnreadable(3, 'a.sub, b.sub, c.sub')),
    );
    expect(find.byIcon(Icons.error_outline_rounded), findsOneWidget);
    expect(flipper.writes, 0);
  });

  testWidgets('three of many are named', (tester) async {
    pick([for (var i = 1; i <= 5; i++) '$i.sub']);
    await tapUpload(tester);

    await shows(
      tester,
      find.text(l10nGlobal.fmPickUnreadable(5, '1.sub, 2.sub, 3.sub…')),
    );
  });

  // Kept, not alerted: nobody can be paged for a file that another app will not
  // open, while how often that happens is worth reading.
  testWidgets('the log has the causes, and no names', (tester) async {
    phone.documents[_address('a.sub')] = 'a';
    pick(['a.sub', 'My garage.sub', 'My gate.sub']);
    await tapUpload(tester);
    await runUntil(
      tester,
      () => keptLines.isNotEmpty,
      reason: 'a line about the two',
    );

    expect(keptLines.single, contains('2 of 3: FileNotFoundException'));
    expect(keptLines.single, isNot(contains('My')));
    expect(keptLevels, [KeptLevel.caught]);
  });

  // With `%7E` as well as capitals, because a Dart `Uri` rewrites both.
  testWidgets('an address reaches Android as Android spelled it', (
    tester,
  ) async {
    const address =
        'content://com.microsoft.skydrive.content.StorageAccessProvider'
        '/document/a%7Eb';
    phone.documents[address] = 'a';
    answerFilePick([(address, 'a.sub')]);
    await tapUpload(tester);

    await shows(tester, find.text(l10nGlobal.fmUploaded(1)));
  });

  // A cloud drive with no internet.
  testWidgets('a document that never comes is named too', (tester) async {
    phone.download = Completer<void>().future;
    pick(['a.sub']);
    await tapUpload(tester);
    await tester.pump(const Duration(minutes: 1));

    await shows(tester, find.text(l10nGlobal.fmPickUnreadable(1, 'a.sub')));
    expect(keptLines.single, contains('1 of 1: TimeoutException'));
  });

  testWidgets('a page closed while they are copied changes nothing', (
    tester,
  ) async {
    final download = Completer<void>();
    phone
      ..download = download.future
      ..documents[_address('a.sub')] = 'a';
    pick(['a.sub', 'b.sub']);
    await tapUpload(tester);
    await runTurns(tester);
    await tester.pumpWidget(wrapWithDevice(const SizedBox(), device));
    expect(find.byType(FileManagerPage), findsNothing);
    download.complete();

    await shows(
      tester,
      find.text(
        '${l10nGlobal.fmUploaded(1)}\n'
        '${l10nGlobal.fmPickUnreadable(1, 'b.sub')}',
      ),
    );
    expect(held(flipper, '/ext'), containsPair('a.sub', 'a'));
  });

  testWidgets('and one the Flipper has already is not called uploaded', (
    tester,
  ) async {
    final download = Completer<void>();
    phone
      ..download = download.future
      ..documents[_address('notes.txt')] = 'new';
    pick(['notes.txt']);
    await tapUpload(tester);
    await runTurns(tester);
    await tester.pumpWidget(wrapWithDevice(const SizedBox(), device));
    download.complete();

    await shows(
      tester,
      find.text(
        l10nGlobal.fmUploadFailedCount(1, l10nGlobal.fmConflictRenameTaken),
      ),
    );
    expect(held(flipper, '/ext'), {'notes.txt': ''});
  });

  testWidgets('an upload that throws leaves no copies', (tester) async {
    phone.documents[_address('a.sub')] = 'a';
    pick(['a.sub']);
    await open(tester);
    final refusal = StateError('task refused');
    flipper.refusal = refusal;
    await tapUpload(tester);

    await shows(
      tester,
      find.text(l10nGlobal.fmUploadFailedCount(1, '$refusal')),
    );
    await noCopies(tester);
  });

  testWidgets('a cancelled pick is silent', (tester) async {
    answerFilePick(null);
    await tapUpload(tester);
    await runTurns(tester);

    expect(find.text(l10nGlobal.commonPickFailed), findsNothing);
    expect(find.text(l10nGlobal.fmUploaded(0)), findsNothing);
    expect(keptLines, isEmpty);
    // The page is still there, which is what makes the two above mean
    // something rather than passing on a tree that never built.
    expect(find.text('notes.txt'), findsOneWidget);
  });

  // Not Android: nothing is copied, and what is not a copy is not deleted.
  testWidgets('a file that has a path is uploaded from there', (tester) async {
    final file = File('${useTempRoot().path}${Platform.pathSeparator}d.sub')
      ..writeAsStringSync('d');
    FilePickerPlatform.instance = StubFilePicker(
      files: [StubPickedFile(path: file.path, name: 'd.sub')],
    );
    await tapUpload(tester);

    await shows(tester, find.text(l10nGlobal.fmUploaded(1)));
    // Long enough for a file that is deleted to be gone.
    await runTurns(tester);
    expect(file.existsSync(), isTrue);
  });
}
