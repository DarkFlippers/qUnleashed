// The reader-key wizard's Flipper: storage RPCs, and the emulation the archive
// already drives.
import 'dart:convert';

import 'package:flipperlib/flipperlib.dart';

import '../../../components/archive/category.dart';
import '../../../components/archive/models/key.dart';
import '../../../services/emulate/service.dart';
import 'reader_key_wizard.dart';

class FlipperReaderKeyDevice implements ReaderKeyDevice {
  FlipperReaderKeyDevice(this._client)
    : _emulate = EmulateService(client: _client);

  final FlipperClient _client;
  final EmulateService _emulate;

  @override
  Future<List<int>?> read(String path) async {
    if (await size(path) == null) return null;
    return _client.storageReadChunked(
      path,
      timeout: const Duration(minutes: 2),
    );
  }

  @override
  Future<int?> size(String path) async {
    try {
      final batch = await _client.storageStat(StatRequest(path: path));
      final response = batch.firstOrNull;
      return response != null && response.hasFile() ? response.file.size : null;
    } on FlipperRpcStorageNotExistException {
      return null;
    }
  }

  @override
  Future<void> write(String path, String text) async {
    final folder = path.substring(0, path.lastIndexOf('/'));
    // A stat answers for a folder as for a file.
    if (await size(folder) == null) {
      await _client.storageMkdir(MkdirRequest(path: folder));
    }
    await _client.storageWriteChunked(path, utf8.encode(text));
  }

  @override
  Future<void> delete(String path) async {
    if (await size(path) == null) return;
    await _client.storageDelete(DeleteRequest(path: path));
  }

  @override
  Future<bool> startEmulation(String path) async {
    final result = await _emulate.start(
      ArchiveKey(
        name: path.substring(path.lastIndexOf('/') + 1),
        category: ArchiveCategory.nfc,
        state: ArchiveKeyState.synced,
        remotePath: path,
      ),
    );
    return result.isOk;
  }

  @override
  Future<void> stopEmulation() => _emulate.stop();
}
