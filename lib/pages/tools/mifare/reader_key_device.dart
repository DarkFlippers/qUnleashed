// The reader-key wizard's Flipper: storage RPCs, and the emulation the archive
// already drives.
import 'dart:async';
import 'dart:convert';

import 'package:flipperlib/flipperlib.dart';

import '../../../components/archive/category.dart';
import '../../../components/archive/models/key.dart';
import '../../../components/path.dart';
import '../../../services/emulate/service.dart';
import '../../../services/logging.dart';
import '../../../services/same_flipper.dart';
import 'live_capture.dart';
import 'reader_auth_log.dart';
import 'reader_key_wizard.dart';

class FlipperReaderKeyDevice implements ReaderKeyDevice {
  /// Bound to the Flipper in front of the user now, and to it again after a
  /// reconnect: a round's files never come from another one. ADR 0002.
  FlipperReaderKeyDevice(this._client)
    : _flipper = SameFlipper(_client),
      _emulate = EmulateService(client: _client);

  final FlipperClient _client;
  final SameFlipper _flipper;
  final EmulateService _emulate;

  /// The user waits on these at a spinner: ahead of background transfers,
  /// where the chunked calls queue by default.
  static const _priority = FlipperRequestPriority.unattended;

  Future<T> _onFlipper<T>(Future<T> Function() body) =>
      _flipper.binding.run(body);

  @override
  Future<List<int>?> read(String path) => _onFlipper(() async {
    final expected = await _size(path);
    if (expected == null) return null;
    final bytes = await _client.storageReadChunked(
      path,
      timeout: const Duration(minutes: 2),
      priority: _priority,
    );
    // Short, it would read as a file cut short on the Flipper's side.
    if (bytes.length < expected) {
      throw StateError('read ${bytes.length} of $path\'s $expected bytes');
    }
    return bytes;
  });

  @override
  Future<int?> size(String path) => _onFlipper(() => _size(path));

  Future<int?> _size(String path) async {
    try {
      final batch = await _client.storageStat(StatRequest(path: path));
      final response = batch.firstOrNull;
      return response != null && response.hasFile() ? response.file.size : null;
    } on FlipperRpcStorageNotExistException {
      return null;
    }
  }

  @override
  Future<void> write(String path, String text) => _onFlipper(() async {
    final folder = dirname(path);
    // A stat answers for a folder as for a file.
    if (await _size(folder) == null) {
      await _client.storageMkdir(MkdirRequest(path: folder));
    }
    await _client.storageWriteChunked(
      path,
      utf8.encode(text),
      priority: _priority,
    );
  });

  @override
  Future<void> rename(String from, String to) => _onFlipper(() async {
    await _client.storageRename(
      RenameRequest(oldPath: from, newPath: to),
      priority: _priority,
    );
  });

  @override
  Future<void> delete(String path) => _onFlipper(() async {
    try {
      await _client.storageDelete(DeleteRequest(path: path));
    } on FlipperRpcStorageNotExistException {
      return;
    }
  });

  StreamSubscription<Main>? _live;

  /// While emulating: the link going, and the app with it.
  StreamSubscription<FlipperConnectionState>? _link;

  /// The app closed on the Flipper of itself. The NFC app says so only once
  /// it has saved the round's files: as good as a stop it answered.
  bool _closedThere = false;

  @override
  bool get isLive => _live != null;

  /// Inside the binding, so the emulation binds the same Flipper.
  @override
  Future<EmulateError?> startEmulation(
    String path, {
    void Function(String lines)? onLive,
    void Function(EmulationEnd how)? onEnded,
  }) => _onFlipper(() async {
    await _endLive();
    await _endWatch();
    _closedThere = false;
    var ended = false;
    void end(EmulationEnd how) {
      if (ended) return;
      ended = true;
      onEnded?.call(how);
    }

    if (onLive != null) {
      // From before the request: the first auths come as the dump loads.
      _live = _client.notificationStream.listen((frame) {
        if (!frame.hasAppDataExchangeRequest()) return;
        onLive(
          utf8.decode(frame.appDataExchangeRequest.data, allowMalformed: true),
        );
      });
    }
    final result = await _emulate.start(
      ArchiveKey(
        name: basename(path),
        category: ArchiveCategory.nfc,
        state: ArchiveKeyState.synced,
        remotePath: path,
      ),
      beforeLoad: onLive == null ? null : _askLive,
      onClosed: () {
        _closedThere = true;
        end(EmulationEnd.closed);
      },
    );
    if (!result.isOk) {
      await _endLive();
      LogService.warn('[ReaderKeyWizard] emulation refused: ${result.error}');
      return result.error;
    }
    _link = _client.connectionStream.listen((state) {
      // Losing RPC comes as a disconnect too.
      if (state.event == FlipperConnectionEvent.disconnected ||
          state.event == FlipperConnectionEvent.deviceChanged) {
        end(EmulationEnd.linkLost);
      }
    });
    return null;
  });

  Future<void> _endWatch() async {
    final link = _link;
    _link = null;
    await link?.cancel();
  }

  /// The NFC app takes it only before the file loads.
  Future<void> _askLive() async {
    if (await _ask(emulationLiveRequest)) return;
    LogService.info('[ReaderKeyWizard] live auths refused: ended by hand');
    await _endLive();
  }

  /// Whether the NFC app took [request]: firmware without it refuses it.
  Future<bool> _ask(String request) async {
    try {
      await _client.appDataExchange(
        DataExchangeRequest(data: utf8.encode(request)),
        priority: _priority,
      );
      return true;
    } on FlipperRpcAppCmdErrorException {
      return false;
    }
  }

  Future<void> _endLive() async {
    final live = _live;
    _live = null;
    await live?.cancel();
  }

  @override
  Future<bool> requestEmulationLog() =>
      _onFlipper(() => _ask(emulationLogRequest));

  /// False when the files cannot be trusted: [EmulateService] closed the run
  /// before the wizard stopped it, on a switch to another Flipper, or the
  /// Flipper did not answer the exit. Firmware that writes the emulation log
  /// answers only once it has saved, and an app closed there by Back vouches
  /// the same way.
  @override
  Future<bool> stopEmulation() async {
    final ranToDone = _emulate.isRunning;
    // This round's: a start waiting on this stop has set its own by the end.
    final live = _live;
    final link = _link;
    try {
      // The app sends its last auths as it closes, before it answers.
      await _emulate.stop();
    } finally {
      if (identical(_live, live)) _live = null;
      if (identical(_link, link)) _link = null;
      await live?.cancel();
      await link?.cancel();
    }
    return _closedThere || (ranToDone && _emulate.exitConfirmed);
  }
}
