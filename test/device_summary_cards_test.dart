import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/devices/widgets/cards/battery_card.dart';
import 'package:qunleashed/pages/devices/widgets/cards/storage_card.dart';

import 'pump_fresh.dart';

/// The battery and storage cards of the Device page, before the Flipper has
/// answered and after. They filled in zeros for what was not there, which read
/// as its answer.
void main() {
  Future<List<String>> texts(WidgetTester tester, Widget card) async {
    await pumpFresh(tester, home: Scaffold(body: card));
    await tester.pump();
    return [
      for (final text in tester.widgetList<Text>(find.byType(Text))) text.data!,
    ];
  }

  for (final (name, card) in [
    ('battery', const BatterySummaryCard(deviceInfo: {})),
    ('storage', const StorageSummaryCard(deviceInfo: {})),
  ]) {
    testWidgets('the $name card shows a dash for each figure it has not got', (
      tester,
    ) async {
      final shown = await texts(tester, card);

      expect(shown.where((text) => text == '—'), hasLength(4));
      expect(shown.where((text) => text.contains(RegExp('[0-9%]'))), isEmpty);
    });
  }

  testWidgets('a screen reader hears no progress until there is a charge', (
    tester,
  ) async {
    await texts(tester, const BatterySummaryCard(deviceInfo: {}));
    expect(find.semantics.byValue('0'), findsNothing);

    await texts(
      tester,
      const BatterySummaryCard(deviceInfo: {'power.charge_level': '0'}),
    );
    expect(find.semantics.byValue('0'), findsOne);
  });

  testWidgets('a battery figure of zero is shown as zero', (tester) async {
    final shown = await texts(
      tester,
      const BatterySummaryCard(
        deviceInfo: {
          'power.charge_level': '0',
          'power.battery_voltage': '3300',
          'power.battery_current': '0',
          'power.battery_temp': '0',
        },
      ),
    );

    expect(shown, containsAll(['0', '%', '3.300 V', '0 mA', '0.0 C']));
    expect(shown, isNot(contains('—')));
  });

  testWidgets('only what is missing is a dash', (tester) async {
    final shown = await texts(
      tester,
      const StorageSummaryCard(
        deviceInfo: {
          'storage.sdcard.used': '0 B',
          'storage.sdcard.free': '29.7 GB',
          'storage.sdcard.used_percent': '0%',
        },
      ),
    );

    expect(shown, containsAll(['0', '%', '0 B', '29.7 GB']));
    expect(shown.where((text) => text == '—'), hasLength(1), reason: '/int');
  });
}
