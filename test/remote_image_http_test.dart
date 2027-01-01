import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/remote_image.dart';
import 'package:qunleashed/services/http/app_http.dart';
import 'package:qunleashed/services/servers.dart';

/// A 1x1 transparent PNG, enough for the image cache to decode.
final Uint8List _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
);

class _Host {
  _Host(this.host, HttpServer server) : _server = server {
    _server.listen((req) async {
      requests += 1;
      try {
        req.response
          ..statusCode = status
          ..headers.contentType = ContentType('image', 'png')
          ..add(body);
        await req.response.close();
      } on IOException {
        // The client gave up while this response was on its way.
      }
    });
  }

  static Future<_Host> start(String host, int port) async =>
      _Host(host, await HttpServer.bind(InternetAddress(host), port));

  final String host;
  final HttpServer _server;

  int requests = 0;
  int status = 200;
  Uint8List body = _png;

  int get port => _server.port;

  Future<void> stop() async {
    try {
      await _server.close(force: true);
    } catch (_) {
      return;
    }
  }
}

Future<ImageInfo> _load(ImageProvider provider) {
  final completer = Completer<ImageInfo>();
  final stream = provider.resolve(const ImageConfiguration());
  late final ImageStreamListener listener;
  listener = ImageStreamListener(
    (info, _) {
      stream.removeListener(listener);
      completer.complete(info);
    },
    onError: (error, stack) {
      stream.removeListener(listener);
      completer.completeError(error, stack);
    },
  );
  stream.addListener(listener);
  return completer.future;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // The binding installs HttpOverrides that answer every request with 400;
  // these cases talk to loopback servers.
  final previousOverrides = HttpOverrides.current;
  setUpAll(() => HttpOverrides.global = null);
  tearDownAll(() => HttpOverrides.global = previousOverrides);

  late _Host original;
  late _Host mirror;
  late ServerRouter router;

  setUp(() async {
    original = await _Host.start('127.0.0.1', 0);
    mirror = await _Host.start('::1', original.port);
    AppHttp.headersDeadline = const Duration(milliseconds: 500);
    AppHttp.failoverDeadline = const Duration(milliseconds: 150);
    AppHttp.idleDeadline = const Duration(milliseconds: 500);
    router = ServerRouter(
      settings: ServerSettings()..debugSetUseMirrors(true),
      entries: const <ServerEntry>[
        ServerEntry('test', <String>['127.0.0.1', '::1']),
      ],
    );
    AppHttp.serverRouter = router;
    addTearDown(() async {
      AppHttp.debugResetDeadlines();
      AppHttp.serverRouter = null;
      PaintingBinding.instance.imageCache
        ..clear()
        ..clearLiveImages();
      await original.stop();
      await mirror.stop();
    });
  });

  test(
    'a raster image falls over to the mirror when the original fails',
    () async {
      original.status = 503;
      final url = 'http://127.0.0.1:${original.port}/app/icon.png';

      final info = await _load(AppHttpImage(url));

      expect(info.image.width, 1);
      expect(info.image.height, 1);
      expect(original.requests, 1);
      expect(mirror.requests, 1);
      expect(router.prefersMirror('127.0.0.1'), isTrue);
      info.dispose();
    },
  );

  test(
    'a 404 from the original is an image error, not a mirror request',
    () async {
      original
        ..status = 404
        ..body = utf8.encode('missing');
      final url = 'http://127.0.0.1:${original.port}/app/missing.png';

      await expectLater(
        _load(AppHttpImage(url)),
        throwsA(
          isA<AppHttpException>().having((e) => e.statusCode, 'status', 404),
        ),
      );
      expect(original.requests, 1);
      expect(mirror.requests, 0);
    },
  );
}
