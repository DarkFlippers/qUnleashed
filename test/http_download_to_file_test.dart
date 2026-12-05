import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/services/http/app_http.dart';

/// What a download to disk does when the disk will not take the bytes.
///
/// It used to `add` every chunk to a `File.openWrite()` sink and `flush` at
/// the end. An `IOSink` reports a failed write through `done` and nowhere
/// else, so the error reached the zone as uncaught, and the `flush` then
/// waited for the failed write, forever. A firmware install on a full disk sat
/// on "Downloading" until the app was closed. QUNLEASHED-47.
class _Server {
  _Server(this._server)
    : uri = Uri.parse('http://127.0.0.1:${_server.port}/fw.tgz') {
    _server.listen((req) async {
      requests += 1;
      req.response.contentLength = body.length;
      // In pieces, so a write that fails has chunks after it still to come -
      // the shape of a real download rather than one buffer.
      for (var i = 0; i < body.length; i += 1024) {
        req.response.add(body.sublist(i, (i + 1024).clamp(0, body.length)));
        await req.response.flush();
      }
      await req.response.close();
    });
  }

  static Future<_Server> start() async =>
      _Server(await HttpServer.bind(InternetAddress.loopbackIPv4, 0));

  final HttpServer _server;
  final Uri uri;
  final body = List<int>.generate(8 * 1024, (i) => i % 251);
  int requests = 0;

  Future<void> stop() => _server.close(force: true);
}

void main() {
  late _Server server;
  late Directory dir;

  setUp(() async {
    server = await _Server.start();
    dir = Directory.systemTemp.createTempSync('download_to_file');
    addTearDown(() async {
      await server.stop();
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
  });

  String inDir(String name) => '${dir.path}${Platform.pathSeparator}$name';

  test('writes the whole body and reports it all as received', () async {
    final path = inDir('fw.tgz');
    final progress = <int>[];

    await AppHttp.downloadToFile(
      server.uri,
      path,
      onProgress: (received, total) {
        expect(total, server.body.length);
        progress.add(received);
      },
    );

    expect(File(path).readAsBytesSync(), server.body);
    expect(progress.first, 0);
    expect(progress.last, server.body.length);
  });

  // The same IOSink path as a full disk: the sink opens its file lazily, and
  // an open that fails is reported through `done` exactly as a write is.
  test(
    'a destination that cannot be opened fails the call, and fetches nothing',
    () async {
      final path = inDir('missing${Platform.pathSeparator}fw.tgz');

      await expectLater(
        AppHttp.downloadToFile(server.uri, path),
        throwsA(isA<FileSystemException>()),
      );
      expect(server.requests, 0);
    },
    timeout: const Timeout(Duration(seconds: 20)),
  );

  // /dev/full answers every write with ENOSPC, which is QUNLEASHED-47
  // exactly. Linux only: macOS and Windows have no such device.
  test(
    'a disk that fills mid-download fails the call instead of hanging it',
    () async {
      await expectLater(
        AppHttp.downloadToFile(server.uri, '/dev/full'),
        throwsA(
          isA<FileSystemException>().having(
            (e) => e.osError?.errorCode,
            'errno',
            28,
          ),
        ),
      );
    },
    timeout: const Timeout(Duration(seconds: 20)),
    skip: File('/dev/full').existsSync() ? false : 'needs /dev/full',
  );
}
