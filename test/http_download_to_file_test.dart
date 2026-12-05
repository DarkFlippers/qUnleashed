import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/services/http/app_http.dart';

// What a download to disk does when the disk will not take the bytes, and
// what it leaves behind when it fails. QUNLEASHED-47; `AppHttp.downloadToFile`
// says how the old sink hung.

class _Server {
  _Server(this._server)
    : uri = Uri.parse('http://127.0.0.1:${_server.port}/fw.tgz') {
    _server.listen((req) async {
      requests += 1;
      req.response.statusCode = status;
      req.response.contentLength = body.length;
      // In pieces, so the body is a stream of chunks as a real download is,
      // rather than a single buffer.
      try {
        for (var i = 0; i < body.length; i += 1024) {
          req.response.add(body.sublist(i, (i + 1024).clamp(0, body.length)));
          await req.response.flush();
        }
        await req.response.close();
      } on HttpException {
        // The client hung up mid-body. Several tests here make it do exactly
        // that; it is the case under test, not a fault of this server.
      }
    });
  }

  static Future<_Server> start() async =>
      _Server(await HttpServer.bind(InternetAddress.loopbackIPv4, 0));

  final HttpServer _server;
  final Uri uri;
  final body = List<int>.generate(8 * 1024, (i) => i % 251);
  int status = HttpStatus.ok;
  int requests = 0;

  Future<void> stop() => _server.close(force: true);
}

void main() {
  late _Server server;
  late Directory dir;

  String inDir(String name) => '${dir.path}${Platform.pathSeparator}$name';

  /// Where each test downloads to.
  late String path;

  setUp(() async {
    server = await _Server.start();
    dir = Directory.systemTemp.createTempSync('download_to_file');
    path = inDir('fw.tgz');
    addTearDown(() async {
      await server.stop();
      // Not best-effort, unlike `useTempRoot`: run on Windows, where a delete
      // fails while a handle is open, this notices a download that left its
      // file open. CI runs on Linux, where it cannot.
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
  });

  test('writes the whole body and reports it all as received', () async {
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

  // A longer file already at the path must not leave its tail behind the new
  // body - the app-pack zip can survive a cleanup that failed.
  test('replaces a longer file that is already there', () async {
    File(path).writeAsBytesSync(List<int>.filled(server.body.length * 2, 7));

    await AppHttp.downloadToFile(server.uri, path);

    expect(File(path).readAsBytesSync(), server.body);
  });

  test('a refused request fails the call and leaves no file', () async {
    server.status = HttpStatus.notFound;

    await expectLater(
      AppHttp.downloadToFile(server.uri, path),
      throwsA(
        isA<AppHttpException>().having((e) => e.statusCode, 'status', 404),
      ),
    );
    expect(File(path).existsSync(), isFalse);
  });

  // The old code reached this through the same IOSink as a full disk: the
  // sink's open is reported through `done`, as a write is, and the test hung
  // with an uncaught error. Now the open is awaited before the request.
  test(
    'a destination that cannot be opened fails the call, and fetches nothing',
    () async {
      final missing = inDir('missing${Platform.pathSeparator}fw.tgz');

      await expectLater(
        AppHttp.downloadToFile(server.uri, missing),
        throwsA(isA<FileSystemException>()),
      );
      expect(server.requests, 0);
    },
    timeout: const Timeout(Duration(seconds: 20)),
  );

  // /dev/full refuses every write with ENOSPC, errno 28 - QUNLEASHED-47's
  // error, though there the disk filled after some writes had gone through.
  // Linux only; CI runs it there, and a Linux runner without the device fails
  // rather than skipping.
  //
  // What a failed download leaves behind is not checked here, and cannot be:
  // `File.delete` follows the link, finds a device rather than a file, and
  // refuses with ENOENT, so the removal is logged as failed and the link is
  // left to the teardown. The refused-request test above covers the removal,
  // which runs the same way whatever the failure was.
  //
  // That refusal is useful all the same: it pins that a cleanup which fails
  // is swallowed. Were it to throw, the caller would get errno 2 from the
  // delete instead of the disk's errno 28.
  test(
    'a full disk fails the call instead of hanging it',
    () async {
      Link(path).createSync('/dev/full');

      await expectLater(
        AppHttp.downloadToFile(server.uri, path),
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
    skip: Platform.isLinux ? false : 'needs /dev/full, which only Linux has',
  );
}
