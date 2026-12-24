import 'dart:async';
import 'dart:typed_data';

import 'package:flipperlib/flipperlib.dart' hide DateTime, File;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/tools/remote/cli/page.dart';
import 'package:qunleashed/pages/tools/remote/logs/page.dart';
import 'package:qunleashed/services/connection/link_service.dart';
import 'package:qunleashed/theme/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'link_autoconnect_test.dart' show FakeDialClient, connected;
import 'link_fixture.dart';
import 'quiet_device_title.dart';

// The two pages that hold a CLI, once the app has stopped trying to take it
// back (#467). When that is so is `LinkService.cliStalled`, which
// `link_cli_hold_test.dart` covers; this is that both pages show it, and that
// their Retry is the service's.

class _FakeClient extends FakeDialClient with QuietDeviceTitle {
  final List<_FakeChannel> opened = [];
  Object? cliThrows;

  @override
  FlipperDevice? get connectedDevice => usb('A');

  @override
  Future<FlipperCliChannel> openCli(FlipperDevice device) async {
    final failure = cliThrows;
    if (failure != null) throw failure;
    final channel = _FakeChannel(device);
    opened.add(channel);
    return channel;
  }

  Future<void> closeChannels() =>
      Future.wait([for (final channel in opened) channel.end()]);
}

class _FakeChannel implements FlipperCliChannel {
  _FakeChannel(this.device);

  @override
  final FlipperDevice device;

  final _text = StreamController<String>.broadcast();
  final _connection = StreamController<FlipperConnectionState>.broadcast();

  @override
  bool isOpen = true;

  /// The session faulted with the cable still in: flipperlib closes
  /// [connection], and the page then closes the channel, which closes [text].
  void die() {
    isOpen = false;
    unawaited(end());
  }

  Future<void> end() => Future.wait([_text.close(), _connection.close()]);

  @override
  Stream<String> get text => _text.stream;

  @override
  Stream<FlipperConnectionState> get connection => _connection.stream;

  @override
  Future<void> write(Uint8List bytes) async {}

  @override
  Future<void> close({bool backToRpc = true}) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  final pages =
      <String, Widget Function(FlipperClient client, LinkService links)>{
        'the terminal': (client, links) =>
            CliPage(client: client, links: links),
        'the device logs': (client, links) =>
            DeviceLogsPage(client: client, links: links),
      };

  for (final MapEntry(key: name, value: page) in pages.entries) {
    testWidgets('$name offers Retry once a restore failed, and not after', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final client = _FakeClient();
      late final LinkService links;
      // A real clock for the service: see `settle`.
      await tester.runAsync(() async {
        await rewindDeviceSettings(usbAuto: true, bleAuto: false);
        links = linkServiceFor(client);
        client.present = [usb('A')];
        client.plugged();
        await settle();
        client.reportSessions([connected(usb('A'))]);
        await settle();
      });

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.dark, const Color(0xFFCC241D)),
          home: page(client, links),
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

      client.cliThrows = null;
      await tester.runAsync(() async {
        await tester.tap(find.text('Retry'));
        await settle();
      });
      await tester.pump();
      expect(client.opened, hasLength(2), reason: 'the tap asked again');
      expect(find.text('Retry'), findsNothing);

      await tester.pump(const Duration(milliseconds: 600));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 5));
      await tester.runAsync(() async {
        links.dispose();
        await client.closeChannels();
        await client.close();
      });
    });
  }
}
