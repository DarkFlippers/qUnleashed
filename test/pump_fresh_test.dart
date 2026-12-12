// That `pumpFresh` keeps its empty tree.
//
// Nothing in a fit test fails when that line goes: the cases assert that
// nothing overflowed, and without it a second overflow in the same case is
// simply never reported. So the line is held here, on an overflow made on
// purpose, rather than left to the cases it protects.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'pump_fresh.dart';

void main() {
  testWidgets('a second overflow in the same case is still reported', (
    tester,
  ) async {
    // 500 of fixed width in a narrower window, twice, at two widths - what a
    // width sweep does when two of its widths are too narrow. With a height:
    // a `RenderFlex` of zero size paints nothing, and reports nothing either.
    const tooWide = Scaffold(
      body: Row(children: [SizedBox(width: 500, height: 10)]),
    );

    await pumpFresh(tester, window: const Size(400, 200), home: tooWide);
    expect(
      tester.takeException(),
      isNotNull,
      reason: 'the premise: 500 does not fit in 400',
    );

    await pumpFresh(tester, window: const Size(300, 200), home: tooWide);
    expect(
      tester.takeException(),
      isNotNull,
      reason:
          'the same Row reused would have reported once and then gone quiet',
    );
  });
}
