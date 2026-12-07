// The device page's red header, on a window wider than the page's column.
//
// The cards sit in a centred column of at most 1120, and the header's content
// used to run the window's whole width: on a wide desktop window the mockup
// sat at the far left and the cards a hundred and more pixels in from it. The
// band stays the window's width; what is in it lines up with the cards.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/devices/controllers/device.dart';
import 'package:qunleashed/pages/devices/page.dart';
import 'package:qunleashed/pages/devices/widgets/page_header.dart';

import 'archive_fakes.dart';
import 'firmware_fixture.dart';
import 'view_size.dart';

void main() {
  setUp(resetFirmwareState);

  /// The column [of] lays its content out in: the box capping it at the
  /// page's width.
  Rect columnIn(WidgetTester tester, Finder of) => tester.getRect(
    find
        .descendant(
          of: of,
          matching: find.byWidgetPredicate(
            (w) => w is ConstrainedBox && w.constraints.maxWidth.isFinite,
          ),
        )
        .first,
  );

  Future<DeviceController> pumpPage(WidgetTester tester, Size size) async {
    sizeView(tester, size);
    final (device, _) = mountedDevice();
    await tester.pumpWidget(wrapWithDevice(const DeviceTab(), device));
    await settle(tester);
    return device;
  }

  testWidgets('a window wider than the column lines the header up with the '
      'cards, and keeps the band its whole width', (tester) async {
    final device = await pumpPage(tester, const Size(1600, 900));

    final cards = columnIn(tester, find.byType(ListView));
    final header = columnIn(tester, find.byType(DevicePageHeader));
    expect(cards.width, lessThan(1600), reason: 'the window is wider');
    expect(header.left, cards.left);
    expect(header.right, cards.right);
    expect(tester.getRect(find.byType(DevicePageHeader)).width, 1600);

    await closeDevice(tester, device);
  });

  testWidgets('and a narrower one gives both the whole of it', (tester) async {
    final device = await pumpPage(tester, const Size(1000, 900));

    final cards = columnIn(tester, find.byType(ListView));
    final header = columnIn(tester, find.byType(DevicePageHeader));
    expect(cards.width, 1000);
    expect(header.left, 0);
    expect(header.width, 1000);

    await closeDevice(tester, device);
  });
}
