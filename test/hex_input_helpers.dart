// Drives the shared hex input - lib/components/hex_input - the way a user
// does: the pad's keys, the cells, and the clipboard a paste reads.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/hex_input/hex_cells_view.dart';
import 'package:qunleashed/components/hex_input/hex_pad_key.dart';

/// The hex pad's key for [value], 0 to 15.
Finder hexPadKey(int value) => find.byWidgetPredicate(
  (widget) => widget is HexPadKey && widget.value == value,
);

/// The cell for digit [index].
Finder hexCell(int index) => find
    .descendant(
      of: find.byType(HexCellsView),
      matching: find.byType(GestureDetector),
    )
    .at(index);

/// Types [digits] on the hex pad, a press for each; spaces and colons
/// between them are skipped.
Future<void> typeOnHexPad(WidgetTester tester, String digits) async {
  for (final digit in digits.replaceAll(RegExp(r'[\s:]'), '').split('')) {
    await tester.tap(hexPadKey(int.parse(digit, radix: 16)));
  }
  await tester.pump();
}

/// Has the clipboard hold [text], or no text for null, and returns how many
/// times it was read.
///
/// [refused] is a paste the user did not allow, the way iOS answers it: no
/// text, though the clipboard holds some. [fails] has the platform throw.
ValueNotifier<int> fakeClipboard(
  WidgetTester tester,
  String? text, {
  bool refused = false,
  bool fails = false,
}) {
  final reads = ValueNotifier(0);
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    if (fails && call.method.startsWith('Clipboard.')) {
      throw PlatformException(code: 'clipboard', message: 'no access');
    }
    switch (call.method) {
      case 'Clipboard.getData':
        reads.value++;
        return refused || text == null ? null : {'text': text};
      case 'Clipboard.hasStrings':
        return {'value': refused || text != null};
    }
    return null;
  });
  addTearDown(
    () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
  );
  return reads;
}
