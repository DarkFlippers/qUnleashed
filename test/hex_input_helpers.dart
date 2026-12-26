// Drives the shared hex input - lib/components/hex_input - the way a user
// does: the pad's keys, the cells, and the clipboard a paste reads.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/hex_input/hex_cells_view.dart';
import 'package:qunleashed/components/hex_input/hex_pad_key.dart';

import 'fake_system_clipboard.dart';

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

/// Has the clipboard hold [text], or no text for null, and returns a fake
/// that counts reads.
///
/// [fails] has the platform throw - a read it could not finish. An iOS
/// refusal is no longer a separate answer: it arrives as no text, the same
/// as an empty clipboard, which is what null [text] is.
FakeSystemClipboard fakeClipboard(String? text, {bool fails = false}) {
  return FakeSystemClipboard(
    text: text,
    readFailure: fails
        ? PlatformException(code: 'clipboard', message: 'no access')
        : null,
  );
}
