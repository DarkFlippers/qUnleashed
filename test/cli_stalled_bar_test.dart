import 'package:flipperlib/flipperlib.dart' hide DateTime, File;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/tools/remote/cli/page.dart';
import 'package:qunleashed/pages/tools/remote/logs/page.dart';
import 'package:qunleashed/services/connection/link_service.dart';
import 'package:qunleashed/theme/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'link_autoconnect_test.dart' show connected;
import 'link_cli_hold_test.dart' show FakeCliClient;
import 'link_fixture.dart';
import 'quiet_device_title.dart';

// The two pages that hold a CLI, once the app has stopped trying to take it
// back (#467). When that is so is `LinkService.cliStalled`, which
// `link_cli_hold_test.dart` covers; this is that both pages show it, and that
// their Retry is the service's.

class _FakeClient extends FakeCliClient with QuietDeviceTitle {
  @override
  FlipperDevice? get connectedDevice => usb('A');
}

void main() {
  final pages =
      <String, Widget Function(FlipperClient client, LinkService links)>{
        'the terminal': (client, links) =>
            CliPage(client: client, links: links),
        'the device logs': (client, links) =>
            DeviceLogsPage(client: client, links: links),
      };

  late _FakeClient client;
  late LinkService links;

  /// Puts up the page [build] makes, with its channel lost and the restore of
  /// it failed.
  Future<void> stalled(
    WidgetTester tester,
    Widget Function(FlipperClient client, LinkService links) build,
  ) async {
    SharedPreferences.setMockInitialValues({});
    client = _FakeClient();
    // A real clock for the service: see `settle`.
    await tester.runAsync(() async {
      await rewindDeviceSettings(usbAuto: true, bleAuto: false);
      links = linkServiceFor(client);
      client.present = [usb('A')];
      client.plugged();
      await settle();
      client.reportSessions([connected(usb('A'))]);
      await pumpEventQueue();
    });

    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.dark, const Color(0xFFCC241D)),
        home: build(client, links),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump();
    expect(client.opened, hasLength(1), reason: 'premise: the page opened');
    expect(find.text('Retry'), findsNothing);

    client.cliThrows = StateError('no transport');
    await tester.runAsync(() async {
      client.opened.single.die();
      client.reportSessions(const []);
      await settle();
    });
    await tester.pump();
    expect(find.text('Retry'), findsOneWidget);
    expect(find.textContaining('stopped trying'), findsOneWidget);
  }

  /// Takes the page down, and ends what it and the service were using.
  Future<void> leave(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 5));
    await tester.runAsync(() async {
      links.dispose();
      await Future.wait([for (final c in client.opened) c.end()]);
      await client.close();
    });
  }

  for (final MapEntry(key: name, value: page) in pages.entries) {
    testWidgets('$name offers Retry once a restore failed, and not after', (
      tester,
    ) async {
      await stalled(tester, page);

      client.cliThrows = null;
      await tester.runAsync(() async {
        await tester.tap(find.text('Retry'));
        await settle();
      });
      await tester.pump();
      expect(client.opened, hasLength(2), reason: 'the tap asked again');
      expect(client.opened.last.heard, isTrue, reason: 'and the page has it');
      expect(find.text('Retry'), findsNothing);

      await tester.pump(const Duration(milliseconds: 600));
      await leave(tester);
    });

    testWidgets('$name gives the cable back when it is left', (tester) async {
      await stalled(tester, page);
      expect(client.dialled, ['usb:A'], reason: 'premise: the launch dial');

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(LinkService.usbDebounce);
      await tester.pump();

      expect(client.dialled, ['usb:A', 'usb:A']);
      await leave(tester);
    });
  }
}
