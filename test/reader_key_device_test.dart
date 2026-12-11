// The reader-key wizard's Flipper over RPC. What goes wrong quietly here: a
// file read short taken for one the firmware cut short, a stop nobody
// answered taken for files saved, and a round's files read from whichever
// Flipper is active now rather than the one that emulated.
import 'dart:convert';

import 'package:flipperlib/flipperlib.dart' hide DateTime, File;
import 'package:flipperlib/flipperlib.dart' as fl show File;
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/tools/mifare/reader_key_device.dart';

import 'emulate_device_switch_test.dart' show usb;
import 'fake_app_client.dart';

/// Answers a stat with [sizes], a path missing there as the firmware does,
/// and is bound to a Flipper unless [alive] is false.
class _Client extends FakeAppClient {
  _Client({this.alive = true});

  final bool alive;
  final sizes = <String, int>{};

  @override
  FlipperSessionBinding bindCurrentSession() => alive
      ? FlipperSessionBinding.to(usb('A'))
      : const FlipperSessionBinding.unbound();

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
    if (request.hasStorageDeleteRequest()) {
      calls.add('storageDelete(${request.storageDeleteRequest.path})');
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
  const path = '/ext/nfc/.mfkey32_auths.log';

  late _Client client;

  setUp(() {
    client = _Client();
    addTearDown(client.close);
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

  test('deletes only a file that is there', () async {
    final device = FlipperReaderKeyDevice(client);

    await device.delete(path);
    client.sizes[path] = 4;
    await device.delete(path);

    expect(client.calls.where((c) => c.startsWith('storageDelete')), [
      'storageDelete($path)',
    ]);
  });

  test('a refused start is a false, not a throw', () async {
    client.startThrows = rpcFailure(FlipperRpcBusyException.new);

    expect(
      await FlipperReaderKeyDevice(client).startEmulation('/ext/nfc/x.nfc'),
      isFalse,
    );
  });

  group('a stop', () {
    test('the Flipper answers returns', () async {
      final device = FlipperReaderKeyDevice(client);
      expect(await device.startEmulation('/ext/nfc/x.nfc'), isTrue);

      await device.stopEmulation();

      expect(client.calls, contains('appExit'));
    });

    // Waits out EmulateService's five seconds for an APP_CLOSED that never
    // comes.
    test('nobody answered throws', () async {
      final device = FlipperReaderKeyDevice(client);
      await device.startEmulation('/ext/nfc/x.nfc');
      client.exitThrows = StateError('no response');

      await expectLater(device.stopEmulation(), throwsStateError);
    });
  });

  test('once its Flipper is gone, reaches no other', () async {
    final gone = _Client(alive: false);
    addTearDown(gone.close);
    final device = FlipperReaderKeyDevice(gone);

    await expectLater(device.read(path), throwsStateError);
    await expectLater(device.size(path), throwsStateError);
    await expectLater(device.delete(path), throwsStateError);
    await expectLater(device.write(path, ''), throwsStateError);
    await expectLater(device.startEmulation(path), throwsStateError);
    expect(gone.calls, isEmpty);
  });
}
