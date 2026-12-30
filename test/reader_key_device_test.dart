// The reader-key wizard's Flipper over RPC. What goes wrong quietly here: a
// file read short taken for one the firmware cut short, a stop nobody
// answered taken for files saved, and a round's files read from whichever
// Flipper is active now rather than the one that emulated.
import 'dart:async';
import 'dart:convert';

import 'package:flipperlib/flipperlib.dart' hide DateTime, File;
import 'package:flipperlib/flipperlib.dart' as fl show File;
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/tools/mifare/reader_key_device.dart';
import 'package:qunleashed/pages/tools/mifare/reader_key_wizard.dart'
    show EmulationEnd;
import 'package:qunleashed/services/emulate/service.dart' show EmulateError;

import 'fake_app_client.dart';
import 'fake_device.dart' show usb;

/// Answers a stat or a delete by [sizes], a path missing there as the
/// firmware does, bound to Flipper A, and reports connection events.
class _Client extends FakeAppClient {
  _Client({this.connecting = false});

  final bool connecting;
  final sizes = <String, int>{};
  final _events = StreamController<FlipperConnectionState>.broadcast();

  @override
  FlipperSessionBinding bindCurrentSession() =>
      FlipperSessionBinding.to(usb('A'), connecting: connecting);

  @override
  Stream<FlipperConnectionState> get connectionStream => _events.stream;

  /// Something still listens to the link.
  bool get watched => _events.hasListener;

  void report(FlipperConnectionEvent event) => _events.add(
    FlipperConnectionState(
      mode: FlipperMode.rpc,
      device: usb('B'),
      connected: true,
      event: event,
    ),
  );

  @override
  Future<List<Main>> callRpcFrames(
    Main request, {
    Duration timeout = const Duration(seconds: 8),
    FlipperRequestPriority priority = FlipperRequestPriority.unattended,
    void Function(Main frame)? onFrame,
    void Function()? onSent,
    bool retainFrames = true,
    bool interleavable = false,
    bool pipelined = true,
  }) async {
    if (request.hasStorageStatRequest()) {
      final path = request.storageStatRequest.path;
      calls.add('storageStat($path)');
      final size = sizes[path];
      if (size == null) {
        throw rpcFailure(FlipperRpcStorageNotExistException.new);
      }
      return [
        Main(
          storageStatResponse: StatResponse(file: fl.File(size: size)),
        ),
      ];
    }
    if (request.hasStorageMkdirRequest()) {
      calls.add('storageMkdir(${request.storageMkdirRequest.path})');
      return const [];
    }
    if (request.hasStorageRenameRequest()) {
      final RenameRequest(:oldPath, :newPath) = request.storageRenameRequest;
      calls.add('storageRename($oldPath, $newPath)');
      final size = sizes.remove(oldPath);
      if (size == null) {
        throw rpcFailure(FlipperRpcStorageNotExistException.new);
      }
      sizes[newPath] = size;
      return const [];
    }
    if (request.hasStorageDeleteRequest()) {
      final path = request.storageDeleteRequest.path;
      calls.add('storageDelete($path)');
      if (sizes.remove(path) == null) {
        throw rpcFailure(FlipperRpcStorageNotExistException.new);
      }
      return const [];
    }
    return super.callRpcFrames(
      request,
      timeout: timeout,
      priority: priority,
      onFrame: onFrame,
    );
  }
}

void main() {
  const path = '/ext/nfc/.mfc_emulation.log';

  late _Client client;

  setUp(() {
    client = _Client();
    addTearDown(client.close);
  });

  group('the emulation log', () {
    test('is asked for by name', () async {
      expect(
        await FlipperReaderKeyDevice(client).requestEmulationLog(),
        isTrue,
      );
      expect(client.calls, ['appDataExchange(mfc_emulation_log)']);
    });

    test(
      'failing otherwise throws, not taken for firmware without it',
      () async {
        client.exchangeThrows = rpcFailure(
          FlipperRpcAppNotRunningException.new,
        );

        await expectLater(
          FlipperReaderKeyDevice(client).requestEmulationLog(),
          throwsA(isA<FlipperRpcAppNotRunningException>()),
        );
      },
    );

    test('refused is firmware without it, not a throw', () async {
      client.exchangeThrows = rpcFailure(FlipperRpcAppCmdErrorException.new);

      expect(
        await FlipperReaderKeyDevice(client).requestEmulationLog(),
        isFalse,
      );
    });
  });

  group('a read', () {
    test('answers the whole file', () async {
      client
        ..sizes[path] = 4
        ..fileBody = 'End\n';

      expect(
        await FlipperReaderKeyDevice(client).read(path),
        utf8.encode('End\n'),
      );
    });

    test('short of the size the Flipper gave throws', () async {
      client
        ..sizes[path] = 40
        ..fileBody = 'End\n';

      await expectLater(
        FlipperReaderKeyDevice(client).read(path),
        throwsStateError,
      );
    });

    test('of a file that is not there answers null, unread', () async {
      expect(await FlipperReaderKeyDevice(client).read(path), isNull);
      expect(client.calls, ['storageStat($path)']);
    });
  });

  // The firmware refuses a mkdir of a folder that is there, which would end
  // the save.
  test('a write makes its folder only when there is none', () async {
    const folder = '/ext/nfc/.reader_keys';
    client.writeFailure = null;
    final device = FlipperReaderKeyDevice(client);

    await device.write('$folder/11111111.nfc', 'x');
    client.sizes[folder] = 0;
    await device.write('$folder/22222222.nfc', 'x');

    expect(client.calls, [
      'storageStat($folder)',
      'storageMkdir($folder)',
      'storageStat($folder)',
    ]);
  });

  test('a delete of a file already gone is not an error', () async {
    final device = FlipperReaderKeyDevice(client);
    client.sizes[path] = 4;

    await device.delete(path);
    await device.delete(path);

    expect(client.calls, ['storageDelete($path)', 'storageDelete($path)']);
  });

  test('a rename is the Flipper\'s, and one it refuses throws', () async {
    final device = FlipperReaderKeyDevice(client);
    client.sizes['/ext/nfc/door.nfc'] = 4;

    await device.rename('/ext/nfc/door.nfc', '/ext/nfc/Gate.nfc');

    expect(client.calls, [
      'storageRename(/ext/nfc/door.nfc, /ext/nfc/Gate.nfc)',
    ]);
    expect(client.sizes, {'/ext/nfc/Gate.nfc': 4});
    await expectLater(
      device.rename('/ext/nfc/door.nfc', '/ext/nfc/porch.nfc'),
      throwsA(isA<FlipperRpcStorageNotExistException>()),
    );
  });

  group('an emulation ended on the Flipper', () {
    const card = '/ext/nfc/.reader_keys/11111111.nfc';

    test('by Back there vouches for the files without an exit', () async {
      final device = FlipperReaderKeyDevice(client);
      final ends = <EmulationEnd>[];
      await device.startEmulation(card, onEnded: ends.add);

      client.closeApp();
      await pumpEventQueue();
      client.report(FlipperConnectionEvent.disconnected);
      await pumpEventQueue();

      expect(ends, [EmulationEnd.closed], reason: 'once, the first way');
      client.calls.clear();
      expect(await device.stopEmulation(), isTrue);
      expect(client.calls, isNot(contains('appExit')));
    });

    test('with the link is said, once', () async {
      final device = FlipperReaderKeyDevice(client);
      final ends = <EmulationEnd>[];
      await device.startEmulation(card, onEnded: ends.add);

      client.report(FlipperConnectionEvent.disconnected);
      await pumpEventQueue();
      client.closeApp();
      await pumpEventQueue();

      expect(ends, [EmulationEnd.linkLost]);
    });

    test("a second start forgets the first one's", () async {
      final device = FlipperReaderKeyDevice(client);
      final first = <EmulationEnd>[];
      await device.startEmulation(card, onEnded: first.add);
      await device.startEmulation(card);

      client.report(FlipperConnectionEvent.disconnected);
      await pumpEventQueue();

      expect(first, isEmpty);
    });

    test('to another Flipper is the link going', () async {
      final device = FlipperReaderKeyDevice(client);
      final ends = <EmulationEnd>[];
      await device.startEmulation(card, onEnded: ends.add);

      client.report(FlipperConnectionEvent.deviceChanged);
      await pumpEventQueue();

      expect(ends, [EmulationEnd.linkLost]);
    });

    test('after the stop is not said', () async {
      final device = FlipperReaderKeyDevice(client);
      final ends = <EmulationEnd>[];
      await device.startEmulation(card, onEnded: ends.add);
      await device.stopEmulation();

      client
        ..closeApp()
        ..report(FlipperConnectionEvent.disconnected);
      await pumpEventQueue();

      expect(ends, isEmpty);
      expect(client.watched, isFalse);
    });

    test('vouches for the next round only if it closes again', () async {
      final device = FlipperReaderKeyDevice(client);
      await device.startEmulation(card);
      client.closeApp();
      await pumpEventQueue();
      await device.stopEmulation();

      await device.startEmulation(card);
      // Closed by the switch, not by this stop.
      client.report(FlipperConnectionEvent.deviceChanged);
      await pumpEventQueue();

      expect(await device.stopEmulation(), isFalse);
    });
  });

  test('a refused start says why, not a throw', () async {
    client.startThrows = rpcFailure(FlipperRpcBusyException.new);

    expect(
      await FlipperReaderKeyDevice(client).startEmulation('/ext/nfc/x.nfc'),
      EmulateError.busy,
    );
  });

  group('a live emulation', () {
    test('is asked for after the app opens and before the dump loads, and '
        'hands on its lines until the stop', () async {
      final device = FlipperReaderKeyDevice(client);
      final lines = <String>[];

      expect(
        await device.startEmulation('/ext/nfc/x.nfc', onLive: lines.add),
        isNull,
      );
      expect(device.isLive, isTrue);
      expect(client.calls, [
        'appStart(NFC, RPC)',
        'appDataExchange(mfc_emulation_live)',
        'appLoadFile(/ext/nfc/x.nfc)',
      ]);

      client.push('Sec 0 key A ok\n');
      await pumpEventQueue();
      expect(lines, ['Sec 0 key A ok\n'], reason: 'app state frames are not');

      await device.stopEmulation();
      client.push('Sec 1 key A ok\n');
      await pumpEventQueue();
      expect(lines, hasLength(1));
      expect(device.isLive, isFalse);
    });

    test('of a start waiting on the last stop is its own once that stop '
        'ends', () async {
      final device = FlipperReaderKeyDevice(client);
      await device.startEmulation('/ext/nfc/x.nfc', onLive: (_) {});
      client.exitGate = Completer();
      // As after the link went: nobody waits for this stop.
      final stopping = device.stopEmulation();
      await pumpEventQueue();
      final lines = <String>[];
      final starting = device.startEmulation(
        '/ext/nfc/x.nfc',
        onLive: lines.add,
      );
      await pumpEventQueue();

      client.exitGate!.complete();
      await stopping;
      await starting;
      client.push('Sec 0 key A ok\n');
      await pumpEventQueue();

      expect(device.isLive, isTrue);
      expect(lines, ['Sec 0 key A ok\n']);
    });

    test('hands on the auths that come as the dump loads', () async {
      client.onExchange = (_) => client.push('Sec 0 key A ok\n');
      final lines = <String>[];

      await FlipperReaderKeyDevice(client)
          .startEmulation('/ext/nfc/x.nfc', onLive: lines.add);
      await pumpEventQueue();

      expect(lines, ['Sec 0 key A ok\n']);
    });

    test(
      'refused is firmware before it: the dump loads all the same',
      () async {
        client.exchangeThrows = rpcFailure(FlipperRpcAppCmdErrorException.new);
        final device = FlipperReaderKeyDevice(client);

        expect(
          await device.startEmulation('/ext/nfc/x.nfc', onLive: (_) {}),
          isNull,
        );
        expect(device.isLive, isFalse);
        expect(client.calls.last, 'appLoadFile(/ext/nfc/x.nfc)');
      },
    );

    test('is not asked for without a listener', () async {
      final device = FlipperReaderKeyDevice(client);

      await device.startEmulation('/ext/nfc/x.nfc');

      expect(client.calls, [
        'appStart(NFC, RPC)',
        'appLoadFile(/ext/nfc/x.nfc)',
      ]);
      expect(device.isLive, isFalse);
    });

    test('refused to start, hands on nothing', () async {
      final device = FlipperReaderKeyDevice(client);
      final lines = <String>[];
      client.loadThrows = StateError('no file');

      expect(
        await device.startEmulation('/ext/nfc/x.nfc', onLive: lines.add),
        EmulateError.loadFileFailed,
      );
      client.push('Sec 0 key A ok\n');
      await pumpEventQueue();
      expect(lines, isEmpty);
      expect(device.isLive, isFalse);
    });
  });

  group('a stop', () {
    test('the Flipper answers vouches for the files', () async {
      final device = FlipperReaderKeyDevice(client);
      expect(await device.startEmulation('/ext/nfc/x.nfc'), isNull);

      expect(await device.stopEmulation(), isTrue);
      expect(client.calls, contains('appExit'));
    });

    test('after a switch to another Flipper does not', () async {
      final device = FlipperReaderKeyDevice(client);
      await device.startEmulation('/ext/nfc/x.nfc');

      client.report(FlipperConnectionEvent.deviceChanged);
      await pumpEventQueue();

      expect(await device.stopEmulation(), isFalse);
      expect(client.calls.where((c) => c == 'appExit'), hasLength(1));
    });

    // Waits out EmulateService's five seconds for an APP_CLOSED that never
    // comes.
    test('nobody answered does not', () async {
      final device = FlipperReaderKeyDevice(client);
      await device.startEmulation('/ext/nfc/x.nfc');
      client.exitThrows = StateError('no response');

      expect(await device.stopEmulation(), isFalse);
    });
  });

  // flipperlib holds a request for a link being brought back; refusing it
  // here would fail every round across an automatic reconnect. #615.
  test('a link being brought back is waited for, not refused', () async {
    final reconnecting = _Client(connecting: true);
    addTearDown(reconnecting.close);

    expect(await FlipperReaderKeyDevice(reconnecting).size(path), isNull);
    expect(reconnecting.calls, ['storageStat($path)']);
  });
}
