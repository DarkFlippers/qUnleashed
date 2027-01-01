// What Cut and Copy do when the system refuses the text.
//
// Android carries a clipboard write over a Binder transaction capped near a
// megabyte, and Windows refuses one while another program holds the clipboard.
// `re_editor`'s own cut deletes without waiting for the copy, so a refused text
// was gone from the file and was nowhere else. #224
import 'dart:async';

import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/archive/editor/clipboard.dart';
import 'package:qunleashed/pages/archive/editor/hex/document.dart';
import 'package:qunleashed/pages/archive/editor/hex/tools.dart';
import 'package:qunleashed/services/localization/l10n.dart';
import 'package:qunleashed/services/logging.dart';
import 'package:qunleashed/theme/theme.dart';
import 'package:re_editor/re_editor.dart';

import 'clipboard_fakes.dart';
import 'kept_lines.dart';

late BuildContext _context;
late CodeLineEditingController _editing;
late FocusNode _focus;

/// Pumps a page with an editor that holds [text], for the keys and for the
/// message a refused copy shows.
Future<void> _pump(WidgetTester tester, String text) async {
  _editing = CodeLineEditingController.fromText(text);
  addTearDown(_editing.dispose);
  _focus = FocusNode();
  addTearDown(_focus.dispose);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(Brightness.dark, Colors.orange),
      home: Scaffold(
        body: Builder(
          builder: (context) {
            _context = context;
            return CodeEditor(
              controller: _editing,
              focusNode: _focus,
              shortcutOverrideActions: editorClipboardActions(
                context,
                _editing,
              ),
            );
          },
        ),
      ),
    ),
  );
  await tester.pump();
}

final _busy = PlatformException(code: 'error', message: 'busy');

Never _refuse() => throw PlatformException(code: 'error', message: 'too large');

/// Presses Ctrl and [key] with the editor focused.
Future<void> _control(WidgetTester tester, LogicalKeyboardKey key) async {
  _focus.requestFocus();
  await tester.pump();
  await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  await tester.sendKeyEvent(key);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await tester.pump();
}

/// Ends a case: the message and the editor both leave timers behind.
Future<void> _end(WidgetTester tester) async {
  await tester.pump(const Duration(seconds: 5));
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 1));
}

void main() {
  // The editor has these keys on a computer only, and reads which system it is
  // on once, the first time it asks.
  setUpAll(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    expect(kIsAndroid || kIsIOS || kIsMacOS, isFalse);
    debugDefaultTargetPlatformOverride = null;
  });

  setUp(recordKeptLines);

  group('Cut in the text editor', () {
    testWidgets('leaves the text when it was not copied, and says so', (
      tester,
    ) async {
      mockClipboard(tester, answer: _refuse);
      await _pump(tester, 'one\ntwo');
      _editing.selectAll();

      await editorCut(_context, _editing);
      await tester.pump();

      expect(_editing.text, 'one\ntwo');
      expect(
        find.text(l10nGlobal.commonCopyFailed('too large')),
        findsOneWidget,
      );
      expect(keptLevels, [KeptLevel.caught]);
      expect(keptLines.single, contains('from the editor'));
      await _end(tester);
    });

    testWidgets('takes the selection once it is copied', (tester) async {
      final copied = mockClipboard(tester);
      await _pump(tester, 'one two');
      _editing.selection = const CodeLineSelection(
        baseIndex: 0,
        baseOffset: 0,
        extentIndex: 0,
        extentOffset: 4,
      );

      await editorCut(_context, _editing);

      expect(copied, ['one ']);
      expect(_editing.text, 'two');
      expect(keptLines, isEmpty);
      await _end(tester);
    });

    testWidgets('takes the whole line when nothing is selected', (
      tester,
    ) async {
      final copied = mockClipboard(tester);
      await _pump(tester, 'one\ntwo');
      _editing.selection = const CodeLineSelection.collapsed(
        index: 0,
        offset: 1,
      );

      await editorCut(_context, _editing);

      expect(copied, ['one\n']);
      expect(_editing.text, 'two');
      await _end(tester);
    });

    testWidgets('leaves what was typed while the system took the text', (
      tester,
    ) async {
      final taken = Completer<void>();
      mockClipboard(tester, answer: () => taken.future);
      await _pump(tester, 'one');
      _editing.selectAll();

      final cut = editorCut(_context, _editing);
      _editing.text = 'something else';
      _editing.selectAll();
      taken.complete();
      await cut;

      expect(_editing.text, 'something else');
      await _end(tester);
    });

    testWidgets('leaves the text when Ctrl+X was refused', (tester) async {
      mockClipboard(tester, answer: _refuse);
      await _pump(tester, 'one');
      _editing.selectAll();

      await _control(tester, LogicalKeyboardKey.keyX);

      expect(_editing.text, 'one');
      expect(keptLines.single, contains('3 characters from the editor'));
      await _end(tester);
    });

    testWidgets('leaves Ctrl+X to a character being composed', (tester) async {
      final copied = mockClipboard(tester);
      await _pump(tester, 'one');
      _editing.value = _editing.value.copyWith(
        composing: const TextRange(start: 0, end: 1),
      );

      await _control(tester, LogicalKeyboardKey.keyX);

      expect(copied, isEmpty);
      expect(_editing.text, 'one');
      await _end(tester);
    });
  });

  testWidgets('Copy by its keys says why when it was refused', (tester) async {
    mockClipboard(tester, answer: _refuse);
    await _pump(tester, 'one');
    _editing.selectAll();

    await _control(tester, LogicalKeyboardKey.keyC);

    expect(find.text(l10nGlobal.commonCopyFailed('too large')), findsOneWidget);
    await _end(tester);
  });

  group('Paste in the text editor', () {
    testWidgets('takes the place of what is selected', (tester) async {
      mockClipboard(tester, text: 'two');
      await _pump(tester, 'one');
      _editing.selectAll();

      await _control(tester, LogicalKeyboardKey.keyV);

      expect(_editing.text, 'two');
      await _end(tester);
    });

    testWidgets('says why when the clipboard cannot be read', (tester) async {
      mockClipboard(tester, refuse: _busy);
      await _pump(tester, 'one');
      _editing.selectAll();

      await _control(tester, LogicalKeyboardKey.keyV);

      expect(_editing.text, 'one');
      expect(find.text(l10nGlobal.cliPasteFailed('busy')), findsOneWidget);
      expect(keptLines.single, contains('[TextEditor] reading the clipboard'));
      await _end(tester);
    });

    testWidgets('leaves the selection when there is nothing to paste', (
      tester,
    ) async {
      mockClipboard(tester);
      await _pump(tester, 'one');
      _editing.selectAll();

      await _control(tester, LogicalKeyboardKey.keyV);

      expect(_editing.text, 'one');
      expect(keptLines, isEmpty);
      await _end(tester);
    });
  });

  testWidgets('Paste in the hex editor says why when it was refused', (
    tester,
  ) async {
    mockClipboard(tester, refuse: _busy);
    await _pump(tester, '');
    final document = HexDocument(Uint8List.fromList([1, 2]));
    addTearDown(document.dispose);

    await hexPaste(_context, document);
    await tester.pump();

    expect(document.length, 2);
    expect(find.text(l10nGlobal.cliPasteFailed('busy')), findsOneWidget);
    await _end(tester);
  });

  testWidgets('Paste in the hex editor says when there is nothing', (
    tester,
  ) async {
    mockClipboard(tester);
    await _pump(tester, '');
    final document = HexDocument(Uint8List.fromList([1, 2]))..select(0, 2);
    addTearDown(document.dispose);

    await hexPaste(_context, document);
    await tester.pump();

    expect(document.length, 2);
    expect(find.text(l10nGlobal.hexClipboardEmpty), findsOneWidget);
    await _end(tester);
  });

  group('Cut in the hex editor', () {
    HexDocument selected() =>
        HexDocument(Uint8List.fromList([1, 2, 3, 4]))..select(0, 2);

    testWidgets('leaves the bytes when they were not copied', (tester) async {
      mockClipboard(tester, answer: _refuse);
      await _pump(tester, '');
      final document = selected();

      await hexCut(_context, document);
      await tester.pump();

      expect(document.length, 4);
      await _end(tester);
    });

    testWidgets('takes them once for two cuts in a row', (tester) async {
      mockClipboard(tester);
      await _pump(tester, '');
      final document = selected();

      await Future.wait([
        hexCut(_context, document),
        hexCut(_context, document),
      ]);
      await tester.pump();

      expect(document.length, 2);
      await _end(tester);
    });

    testWidgets('takes them once they are', (tester) async {
      final copied = mockClipboard(tester);
      await _pump(tester, '');
      final document = selected();

      await hexCut(_context, document);
      await tester.pump();

      expect(copied, hasLength(1));
      expect(document.length, 2);
      await _end(tester);
    });
  });
}
