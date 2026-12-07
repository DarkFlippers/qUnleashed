// The device page's red header, on a page wider than the cards' column.
//
// The cards sit in a centred column of at most 1120, and the header's content
// used to run the page's whole width: on a wide page the hero started at the
// page's left edge and the Full Info button sat in its far corner, while the
// cards were centred. The band stays the page's width; what is in it keeps
// the place over the cards that it has on a narrow page.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/devices/page.dart';
import 'package:qunleashed/pages/devices/widgets/flipper_mockup.dart';
import 'package:qunleashed/pages/devices/widgets/page_card.dart';
import 'package:qunleashed/pages/devices/widgets/page_header.dart';

import 'archive_fakes.dart';
import 'firmware_fixture.dart';
import 'view_size.dart';

void main() {
  setUp(resetFirmwareState);

  /// The cards' column: the box capping the list's content at the column's
  /// width, the first one under the list.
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

  /// The first card's visible surface, inside its margin: the edge the eye
  /// lines the button up with.
  Rect cardSurface(WidgetTester tester) => tester.getRect(
    find
        .descendant(
          of: find.byType(FlipperPageCard).first,
          matching: find.byType(Material),
        )
        .first,
  );

  Rect hero(WidgetTester tester) =>
      tester.getRect(find.byType(FlipperMockupHero));
  Rect button(WidgetTester tester) => tester.getRect(
    find.descendant(
      of: find.byType(DevicePageHeader),
      matching: find.byType(TextButton),
    ),
  );

  testWidgets('on a page wider than the column the header keeps the place '
      'over the cards that it has on a narrow one, and the band its whole '
      'width', (tester) async {
    // A Flipper connected, so the header draws the hero with the Full Info
    // button beside it.
    sizeView(tester, const Size(1000, 900));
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

    final narrow = cardsColumn(tester);
    expect(narrow.width, 1000, reason: 'the page is narrower than the column');
    final heroIn = hero(tester).left - narrow.left;
    final buttonIn = cardSurface(tester).right - button(tester).right;

    sizeView(tester, const Size(1600, 900));
    await settle(tester);

    final wide = cardsColumn(tester);
    expect(wide.width, lessThan(1600), reason: 'the page is wider than it');
    expect(hero(tester).left - wide.left, heroIn);
    expect(cardSurface(tester).right - button(tester).right, buttonIn);
    expect(tester.getRect(find.byType(DevicePageHeader)).width, 1600);

    await closeDevice(tester, device);
  });
}
