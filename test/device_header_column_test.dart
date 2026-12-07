// The device page's red header, on a page wider than the page's column.
//
// The cards sit in a centred column of at most 1120, and the header's content
// used to run the page's whole width: on a wide desktop window the mockup sat
// at the page's left edge and the button in its far corner, both off the
// cards' edges by half of what the page has over the column. The band stays
// the page's width; what is in it lines up with the cards.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/devices/controllers/device.dart';
import 'package:qunleashed/pages/devices/page.dart';
import 'package:qunleashed/pages/devices/widgets/flipper_mockup.dart';
import 'package:qunleashed/pages/devices/widgets/page_header.dart';

import 'archive_fakes.dart';
import 'firmware_fixture.dart';
import 'view_size.dart';

void main() {
  setUp(resetFirmwareState);

  /// The cards' column: the box capping the list's content at the page's
  /// width, which is the first one under the list.
  Rect cardsColumn(WidgetTester tester) => tester.getRect(
    find
        .descendant(
          of: find.byType(ListView),
          matching: find.byWidgetPredicate(
            (w) => w is ConstrainedBox && w.constraints.maxWidth.isFinite,
          ),
        )
        .first,
  );

  /// The page at [size], with a Flipper connected so the header's hero has
  /// its button.
  Future<DeviceController> pumpPage(WidgetTester tester, Size size) async {
    sizeView(tester, size);
    final (device, client) = mountedDevice();
    await tester.pumpWidget(wrapWithDevice(const DeviceTab(), device));
    client.arriveWithDevice(
      info: const {
        'hardware_name': archiveTestDevice,
        'firmware_version': '1.3.4',
        'hardware_uid': 'A1B2C3D4',
      },
    );
    await settle(tester);
    return device;
  }

  // What the user sees, measured against the cards' column: the hero sits
  // its own 18 in from the column's left edge, and the button 14 in from its
  // right - where a card's 14 of margin puts the cards' right edge too.
  Rect hero(WidgetTester tester) =>
      tester.getRect(find.byType(FlipperMockupHero));
  Rect button(WidgetTester tester) => tester.getRect(
    find.descendant(
      of: find.byType(DevicePageHeader),
      matching: find.byType(TextButton),
    ),
  );

  testWidgets('a page wider than the column lines the header up with the '
      'cards, and keeps the band its whole width', (tester) async {
    final device = await pumpPage(tester, const Size(1600, 900));

    final cards = cardsColumn(tester);
    expect(cards.width, 1120, reason: 'the page is wider than the column');
    expect(hero(tester).left, cards.left + 18);
    expect(button(tester).right, cards.right - 14);
    expect(tester.getRect(find.byType(DevicePageHeader)).width, 1600);

    await closeDevice(tester, device);
  });

  testWidgets('and a narrower one is laid out as it always was', (
    tester,
  ) async {
    final device = await pumpPage(tester, const Size(1000, 900));

    final cards = cardsColumn(tester);
    expect(cards.width, 1000);
    expect(hero(tester).left, 18);
    expect(button(tester).right, 1000 - 14);

    await closeDevice(tester, device);
  });
}
