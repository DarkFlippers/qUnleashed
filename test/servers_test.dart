import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/services/http/app_http.dart';
import 'package:qunleashed/services/servers.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// One loopback server standing in for one host of a service.
///
/// Two of them share a port the way two addresses do - `127.0.0.1` and `::1`
/// are both loopback, and `uri.replace(host:)` keeps the port, so the two
/// hosts of a service are two *addresses* on one port. Each counts the
/// requests it was asked, which is what the ordering assertions below read: a
/// host that was never asked has a count of zero.
class _Host {
  _Host(this.host, HttpServer server) : _server = server {
    _server.listen((req) async {
      requests += 1;
      if (stall) return;
      if (delay != Duration.zero) await Future<void>.delayed(delay);
      if (drop) {
        final socket = await req.response.detachSocket(writeHeaders: false);
        socket.destroy();
        return;
      }
      try {
        req.response
          ..headers.contentType = ContentType.json
          ..statusCode = status
          ..write('{"from":"$host"}');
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
  Duration delay = Duration.zero;
  bool stall = false;
  bool drop = false;
  int status = 200;

  int get port => _server.port;

  Future<void> stop() async {
    try {
      await _server.close(force: true);
    } catch (_) {
      return;
    }
  }
}

ServerSettings _settings({bool useMirrors = true}) =>
    ServerSettings()..debugSetUseMirrors(useMirrors);

List<ServerEntry> get _testEntries => <ServerEntry>[
  ServerEntry('test', <String>['127.0.0.1', '::1']),
];

void main() {
  group('the registry', () {
    test('lists every mirrored service with the original first', () {
      for (final entry in kServerEntries) {
        expect(entry.hosts.length, 2, reason: entry.service);
        expect(
          entry.hosts.first,
          isNot(entry.hosts.last),
          reason: entry.service,
        );
      }
      expect(kServerEntries.map((e) => e.service), <String>[
        'catalog',
        'ofw',
        'unleashed-index',
        'unleashed-files',
      ]);
    });
  });

  group('ServerRouter', () {
    test('an unlisted host has no mirror', () {
      final router = ServerRouter(settings: _settings());

      expect(router.mirrorFor('github.com'), isNull);
      expect(router.prefersMirror('github.com'), isFalse);
    });

    test('a listed host offers its mirror', () {
      final router = ServerRouter(settings: _settings());

      expect(
        router.mirrorFor('catalog.flipperzero.one'),
        'catalog.flipperzero.aperturefox.ru',
      );
    });

    test('turning mirrors off leaves every host without one', () {
      final router = ServerRouter(settings: _settings(useMirrors: false));

      expect(router.mirrorFor('catalog.flipperzero.one'), isNull);
      expect(router.prefersMirror('catalog.flipperzero.one'), isFalse);
    });

    test('a remembered mirror is preferred for ten minutes', () {
      var now = DateTime(2026);
      final router = ServerRouter(settings: _settings(), now: () => now);
      const host = 'catalog.flipperzero.one';

      expect(router.prefersMirror(host), isFalse);
      router.rememberMirror(host);
      expect(router.prefersMirror(host), isTrue);

      now = now.add(const Duration(minutes: 10));
      expect(router.prefersMirror(host), isFalse);
    });

    test('remembering an unlisted host is ignored', () {
      final router = ServerRouter(settings: _settings());

      router.rememberMirror('github.com');

      expect(router.prefersMirror('github.com'), isFalse);
    });
  });

  group('AppHttp routing', () {
    late _Host original;
    late _Host mirror;
    late ServerRouter router;
    late int port;

    ServerRouter testRouter({
      bool useMirrors = true,
      DateTime Function()? now,
    }) => ServerRouter(
      settings: _settings(useMirrors: useMirrors),
      entries: _testEntries,
      now: now,
    );

    setUp(() async {
      original = await _Host.start('127.0.0.1', 0);
      mirror = await _Host.start('::1', original.port);
      port = original.port;
      AppHttp.headersDeadline = const Duration(milliseconds: 500);
      AppHttp.failoverDeadline = const Duration(milliseconds: 150);
      AppHttp.idleDeadline = const Duration(milliseconds: 500);
      addTearDown(() async {
        AppHttp.debugResetDeadlines();
        AppHttp.serverRouter = null;
        AppHttp.exchangeSink = null;
        await original.stop();
        await mirror.stop();
      });
    });

    Uri uriFor(String host) => Uri.parse('http://$host:$port/thing');

    test('the original answers, and the mirror is never asked', () async {
      router = testRouter();
      AppHttp.serverRouter = router;

      final json = await AppHttp.getJson(uriFor('127.0.0.1'));

      expect(json, <String, String>{'from': '127.0.0.1'});
      expect(original.requests, 1);
      expect(mirror.requests, 0);
      expect(router.prefersMirror('127.0.0.1'), isFalse);
    });

    test('403, 451 and 5xx ask the mirror', () async {
      for (final status in <int>[403, 451, 500, 502, 503]) {
        original.requests = 0;
        mirror.requests = 0;
        original.status = status;
        router = testRouter();
        AppHttp.serverRouter = router;

        final json = await AppHttp.getJson(uriFor('127.0.0.1'));

        expect(json, <String, String>{'from': '::1'}, reason: '$status');
        expect(original.requests, 1, reason: '$status');
        expect(mirror.requests, 1, reason: '$status');
        expect(router.prefersMirror('127.0.0.1'), isTrue, reason: '$status');
      }
    });

    test('404 is an answer, not a reason to switch', () async {
      router = testRouter();
      AppHttp.serverRouter = router;
      original.status = 404;

      await expectLater(
        AppHttp.getJson(uriFor('127.0.0.1')),
        throwsA(
          isA<AppHttpException>()
              .having((e) => e.statusCode, 'status', 404)
              .having((e) => e.url, 'url', contains('127.0.0.1')),
        ),
      );
      expect(mirror.requests, 0);
      expect(router.prefersMirror('127.0.0.1'), isFalse);
    });

    test('the original dropping the connection asks the mirror', () async {
      router = testRouter();
      AppHttp.serverRouter = router;
      original.drop = true;

      final json = await AppHttp.getJson(uriFor('127.0.0.1'));

      expect(json, <String, String>{'from': '::1'});
      expect(original.requests, 1);
      expect(mirror.requests, 1);
      expect(router.prefersMirror('127.0.0.1'), isTrue);
    });

    test(
      'a stalled original gets the short deadline before the mirror',
      () async {
        router = testRouter();
        AppHttp.serverRouter = router;
        AppHttp.headersDeadline = const Duration(seconds: 5);
        original.stall = true;
        final watch = Stopwatch()..start();

        final json = await AppHttp.getJson(uriFor('127.0.0.1'));

        expect(json, <String, String>{'from': '::1'});
        expect(watch.elapsed, lessThan(const Duration(seconds: 1)));
      },
    );

    test('a remembered mirror is asked first for ten minutes', () async {
      var now = DateTime(2026);
      router = testRouter(now: () => now);
      AppHttp.serverRouter = router;
      original.status = 503;

      await AppHttp.getJson(uriFor('127.0.0.1'));
      expect(router.prefersMirror('127.0.0.1'), isTrue);

      original.status = 200;
      original.requests = 0;
      mirror.requests = 0;
      await AppHttp.getJson(uriFor('127.0.0.1'));
      expect(original.requests, 0);
      expect(mirror.requests, 1);

      now = now.add(const Duration(minutes: 10));
      original.requests = 0;
      mirror.requests = 0;
      final json = await AppHttp.getJson(uriFor('127.0.0.1'));
      expect(json, <String, String>{'from': '127.0.0.1'});
      expect(original.requests, 1);
      expect(mirror.requests, 0);
    });

    test('a remembered mirror that slows down still answers within the full deadline', () async {
      router = testRouter();
      AppHttp.serverRouter = router;
      original.status = 503;
      await AppHttp.getJson(uriFor('127.0.0.1'));
      expect(router.prefersMirror('127.0.0.1'), isTrue);

      original.status = 200;
      mirror.delay = const Duration(milliseconds: 300);
      original.requests = 0;
      mirror.requests = 0;
      final json = await AppHttp.getJson(uriFor('127.0.0.1'));

      expect(json, <String, String>{'from': '::1'});
      expect(original.requests, 0);
      expect(mirror.requests, 1);
      expect(router.prefersMirror('127.0.0.1'), isTrue);
    });

    test(
      'a remembered mirror that fails is forgotten and the original is asked',
      () async {
        router = testRouter();
        AppHttp.serverRouter = router;
        original.status = 503;
        await AppHttp.getJson(uriFor('127.0.0.1'));
        expect(router.prefersMirror('127.0.0.1'), isTrue);

        mirror.status = 503;
        original.status = 200;
        original.requests = 0;
        mirror.requests = 0;
        final json = await AppHttp.getJson(uriFor('127.0.0.1'));

        expect(json, <String, String>{'from': '127.0.0.1'});
        expect(original.requests, 1);
        expect(mirror.requests, 1);
        expect(router.prefersMirror('127.0.0.1'), isFalse);
      },
    );

    test(
      'the mirror gets the full deadline, and there is no third try',
      () async {
        router = testRouter();
        AppHttp.serverRouter = router;
        AppHttp.failoverDeadline = const Duration(milliseconds: 100);
        original.delay = const Duration(milliseconds: 250);
        mirror.delay = const Duration(milliseconds: 250);

        final json = await AppHttp.getJson(uriFor('127.0.0.1'));

        expect(json, <String, String>{'from': '::1'});
        expect(original.requests, 1);
        expect(mirror.requests, 1);
        expect(router.prefersMirror('127.0.0.1'), isTrue);
      },
    );

    test(
      'two stalled servers fail after the two deadlines, not three',
      () async {
        router = testRouter();
        AppHttp.serverRouter = router;
        AppHttp.failoverDeadline = const Duration(milliseconds: 100);
        AppHttp.headersDeadline = const Duration(milliseconds: 300);
        original.stall = true;
        mirror.stall = true;

        await expectLater(
          AppHttp.getJson(uriFor('127.0.0.1')),
          throwsA(isA<TimeoutException>()),
        );
        expect(original.requests, 1);
        expect(mirror.requests, 1);
      },
    );

    test('when both fail the error is the first attempt\'s', () async {
      router = testRouter();
      AppHttp.serverRouter = router;
      original.status = 503;
      mirror.status = 502;

      await expectLater(
        AppHttp.getJson(uriFor('127.0.0.1')),
        throwsA(
          isA<AppHttpException>()
              .having((e) => e.statusCode, 'status', 503)
              .having((e) => e.url, 'url', contains('127.0.0.1')),
        ),
      );
      expect(original.requests, 1);
      expect(mirror.requests, 1);
    });

    test('the answer\'s error and span carry the host that answered', () async {
      final seen = <HttpExchange>[];
      AppHttp.exchangeSink = seen.add;
      router = testRouter();
      AppHttp.serverRouter = router;
      original.status = 503;
      mirror.status = 404;

      await expectLater(
        AppHttp.getJson(uriFor('127.0.0.1')),
        throwsA(
          isA<AppHttpException>()
              .having((e) => e.statusCode, 'status', 404)
              .having((e) => e.url, 'url', contains('::1')),
        ),
      );
      expect(seen.single.uri.host, '::1');
    });

    test('mirrors off never asks the mirror', () async {
      router = testRouter(useMirrors: false);
      AppHttp.serverRouter = router;
      original.status = 503;

      await expectLater(
        AppHttp.getJson(uriFor('127.0.0.1')),
        throwsA(isA<AppHttpException>()),
      );
      expect(original.requests, 1);
      expect(mirror.requests, 0);
    });

    test('a POST asks the mirror when the original fails', () async {
      router = testRouter();
      AppHttp.serverRouter = router;
      original.drop = true;

      final json = await AppHttp.postJson(uriFor('127.0.0.1'), <String, int>{
        'a': 1,
      });

      expect(json, <String, String>{'from': '::1'});
      expect(original.requests, 1);
      expect(mirror.requests, 1);
    });

    test('an unlisted host passes through', () async {
      router = ServerRouter(
        settings: _settings(),
        entries: <ServerEntry>[
          ServerEntry('elsewhere', <String>['other.host', 'mirror.other.host']),
        ],
      );
      AppHttp.serverRouter = router;

      final json = await AppHttp.getJson(uriFor('127.0.0.1'));

      expect(json, <String, String>{'from': '127.0.0.1'});
      expect(mirror.requests, 0);
    });

    test(
      'with no router installed every request goes where it points',
      () async {
        await AppHttp.getJson(uriFor('127.0.0.1'));

        expect(original.requests, 1);
        expect(mirror.requests, 0);
      },
    );
  });

  group('ServerSettings store', () {
    setUp(() => SharedPreferences.setMockInitialValues(const {}));

    test('defaults to mirrors on with no stored answer', () async {
      final settings = ServerSettings();
      await settings.load();

      expect(settings.useMirrors, isTrue);
    });

    test('reads the stored answer back', () async {
      SharedPreferences.setMockInitialValues(const {'servers.mirrors': false});
      final settings = ServerSettings();
      await settings.load();

      expect(settings.useMirrors, isFalse);
    });

    test('an answer that beat the read keeps', () async {
      SharedPreferences.setMockInitialValues(const {'servers.mirrors': false});
      final settings = ServerSettings();
      settings.debugMarkChosen();
      await settings.load();

      expect(settings.useMirrors, isTrue);
    });

    test('setUseMirrors persists and notifies', () async {
      final settings = ServerSettings();
      await settings.load();
      var notified = 0;
      settings.addListener(() => notified++);

      await settings.setUseMirrors(false);

      expect(notified, 1);
      final stored = await SharedPreferences.getInstance();
      final reread = ServerSettings();
      await reread.load();
      expect(reread.useMirrors, isFalse);
      expect(stored.getBool('servers.mirrors'), isFalse);
    });
  });

  test(
    '_initCore sets up the router after logging, before either entry point',
    () {
      final whole = File('lib/main.dart').readAsStringSync();
      final start = whole.indexOf('Future<AppCore> _initCore()');
      final end = whole.indexOf('Future<void> _runApp(', start);
      expect(start, isNonNegative, reason: '_initCore has moved');
      expect(end, greaterThan(start));
      final source = whole.substring(start, end);

      final log = source.indexOf('await LogService.initialize()');
      final load = source.indexOf('await servers.load()');
      final install = source.indexOf(
        'AppHttp.serverRouter = ServerRouter(settings: servers)',
      );

      expect(log, isNonNegative, reason: 'logging is not initialized first');
      expect(
        load,
        greaterThan(log),
        reason: 'the setting is read after logging',
      );
      expect(
        install,
        greaterThan(log),
        reason: 'the router is not installed in _initCore',
      );
    },
  );
}
