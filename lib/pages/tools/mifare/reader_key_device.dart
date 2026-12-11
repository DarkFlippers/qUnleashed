// The reader-key wizard's Flipper: storage RPCs, and the emulation the archive
// already drives.
import 'dart:convert';

import 'package:flipperlib/flipperlib.dart';

import '../../../components/archive/category.dart';
import '../../../components/archive/models/key.dart';
import '../../../services/emulate/service.dart';
import '../../../services/logging.dart';
import 'reader_key_wizard.dart';

class FlipperReaderKeyDevice implements ReaderKeyDevice {
  /// Bound to the Flipper in front of the user now: a round's files and its
  /// emulation stay on it whatever is plugged in meanwhile. ADR 0002.
  FlipperReaderKeyDevice(this._client)
    : _binding = _client.bindCurrentSession(),
      _emulate = EmulateService(client: _client);

  final FlipperClient _client;
  final FlipperSessionBinding _binding;
  final EmulateService _emulate;

  Future<T> _onFlipper<T>(Future<T> Function() body) async {
    if (!_binding.isAlive) {
      throw StateError('the Flipper this run began on is not connected');
    }
    return _binding.run(body);
  }

  @override
  Future<List<int>?> read(String path) => _onFlipper(() async {
    final expected = await _size(path);
    if (expected == null) return null;
    final bytes = await _client.storageReadChunked(
      path,
      timeout: const Duration(minutes: 2),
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
    final folder = path.substring(0, path.lastIndexOf('/'));
    // A stat answers for a folder as for a file.
    if (await _size(folder) == null) {
      await _client.storageMkdir(MkdirRequest(path: folder));
    }
    await _client.storageWriteChunked(path, utf8.encode(text));
  });

  @override
  Future<void> delete(String path) => _onFlipper(() async {
    if (await _size(path) == null) return;
    await _client.storageDelete(DeleteRequest(path: path));
  });

  /// Inside the binding, so the emulation binds the same Flipper.
  @override
  Future<bool> startEmulation(String path) => _onFlipper(() async {
    final result = await _emulate.start(
      ArchiveKey(
        name: path.substring(path.lastIndexOf('/') + 1),
        category: ArchiveCategory.nfc,
        state: ArchiveKeyState.synced,
        remotePath: path,
      ),
    );
    if (!result.isOk) {
      LogService.warn('[ReaderKeyWizard] emulation refused: ${result.error}');
    }
    return result.isOk;
  });

  /// Throws unless the Flipper answered the exit: Unleashed answers once it
  /// has saved the files the round reads. A run [EmulateService] already
  /// closed, on a switch to another Flipper, counts by that stop's answer.
  @override
  Future<void> stopEmulation() async {
    await _emulate.stop();
    if (_emulate.exitConfirmed != true) {
      throw StateError('the Flipper did not confirm it stopped emulating');
    }
  }
}
