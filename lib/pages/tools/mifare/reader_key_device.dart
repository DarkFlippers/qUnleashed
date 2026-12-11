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

  @override
  bool get isLive => _live != null;

  /// Inside the binding, so the emulation binds the same Flipper.
  @override
  Future<EmulateError?> startEmulation(
    String path, {
    void Function(String lines)? onLive,
  }) => _onFlipper(() async {
    await _endLive();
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
    );
    if (!result.isOk) {
      await _endLive();
      LogService.warn('[ReaderKeyWizard] emulation refused: ${result.error}');
    }
    return result.error;
  });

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
  /// answers only once it has saved.
  @override
  Future<bool> stopEmulation() async {
    final ranToDone = _emulate.isRunning;
    try {
      // The app sends its last auths as it closes, before it answers.
      await _emulate.stop();
    } finally {
      await _endLive();
    }
    return ranToDone && _emulate.exitConfirmed;
  }
}
