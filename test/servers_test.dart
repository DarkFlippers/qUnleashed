import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/services/assembler/controller.dart';
import 'package:qunleashed/services/http/app_http.dart';
import 'package:qunleashed/services/servers.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// One loopback server standing in for one host of a service.
///
/// Two of them share a port the way two addresses do - `127.0.0.1` and `::1`
/// are both loopback, and `uri.replace(host:)` keeps the port, so the two
/// candidates of a service are two *addresses* on one port. Each counts the
/// requests it was asked, which is what the ordering assertions below read: a
/// host that was never asked has a count of zero.
class _Host {
  _Host(this.host, HttpServer server) : _server = server {
    _server.listen((req) async {
      requests += 1;
      if (stall) return; // Takes the connection and says nothing.
      if (delay != Duration.zero) await Future<void>.delayed(delay);
      req.response
        ..headers.contentType = ContentType.json
        ..statusCode = status
        ..write('{"from":"$host"}');
      await req.response.close();
    });
  }

  static Future<_Host> start(String host, int port) async =>
      _Host(host, await HttpServer.bind(InternetAddress(host), port));

  final String host;
  final HttpServer _server;

  int requests = 0;
  Duration delay = Duration.zero;
  bool stall = false;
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

/// The registry's own shape, checked without a server: the ordering rules
/// are what [ServerRouter] decides, and [AppHttp] only obeys them.
///
/// Settings over a chosen mode, with no preferences backend - the mode is
/// what the router reads per request, and a test wants the mode it says.
ServerSettings _settings(ServerMode mode) =>
    ServerSettings()..debugSetMode(mode);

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
    test('an unlisted host is its own only candidate', () {
      final router = ServerRouter(settings: _settings(ServerMode.auto));

      expect(router.candidatesFor('github.com'), <String>['github.com']);
      expect(router.hasWinner('github.com'), isFalse);
    });

    test('auto offers the original first, then its mirrors', () {
      final router = ServerRouter(settings: _settings(ServerMode.auto));

      expect(router.candidatesFor('catalog.flipperzero.one'), <String>[
        'catalog.flipperzero.one',
        'catalog.flipperzero.aperturefox.ru',
      ]);
      expect(router.hasWinner('catalog.flipperzero.one'), isFalse);
    });

    test('origin offers the original only', () {
      final router = ServerRouter(settings: _settings(ServerMode.origin));

      expect(router.candidatesFor('catalog.flipperzero.one'), <String>[
        'catalog.flipperzero.one',
      ]);
    });

    test('aperturefox offers the mirror only', () {
      final router = ServerRouter(settings: _settings(ServerMode.aperturefox));

      expect(router.candidatesFor('catalog.flipperzero.one'), <String>[
        'catalog.flipperzero.aperturefox.ru',
      ]);
    });

    test('custom offers what was typed, and the registry when nothing was', () {
      final typed = _settings(ServerMode.custom)
        ..debugSetCustomHosts({
          'catalog': <String>['typed.example'],
        });
      final router = ServerRouter(settings: typed);

      expect(router.candidatesFor('catalog.flipperzero.one'), <String>[
        'typed.example',
      ]);
      // A service with nothing typed falls back to the registry's hosts.
      expect(router.candidatesFor('update.flipperzero.one'), <String>[
        'update.flipperzero.one',
        'update.flipperzero.aperturefox.ru',
      ]);
    });

    test('a remembered winner is offered first and not re-litigated', () {
      final router = ServerRouter(settings: _settings(ServerMode.auto));
      router.remember(
        'catalog.flipperzero.one',
        'catalog.flipperzero.aperturefox.ru',
      );

      expect(router.hasWinner('catalog.flipperzero.one'), isTrue);
      expect(router.candidatesFor('catalog.flipperzero.one'), <String>[
        'catalog.flipperzero.aperturefox.ru',
        'catalog.flipperzero.one',
      ]);
    });

    test('remembering an unlisted host is ignored', () {
      final router = ServerRouter(settings: _settings(ServerMode.auto));
      router.remember('github.com', 'github.com');

      expect(router.hasWinner('github.com'), isFalse);
      expect(router.candidatesFor('github.com'), <String>['github.com']);
    });

    test('only auto races, and only until a winner exists', () {
      final host = 'catalog.flipperzero.one';
      final racing = ServerRouter(settings: _settings(ServerMode.auto));
      expect(racing.races(host), isTrue);
      racing.remember(host, 'catalog.flipperzero.aperturefox.ru');
      expect(racing.races(host), isFalse);

      for (final mode in [
        ServerMode.origin,
        ServerMode.aperturefox,
        ServerMode.custom,
      ]) {
        final router = ServerRouter(settings: _settings(mode));
        expect(router.races(host), isFalse, reason: mode.name);
      }
    });
  });

  group('AppHttp routing', () {
    late _Host original;
    late _Host mirror;
    late ServerRouter router;
    late int port;

    setUp(() async {
      original = await _Host.start('127.0.0.1', 0);
      // The mirror is a second address on the same port: `uri.replace(host:)`
      // keeps the port, so a service's candidates are addresses, not ports.
      mirror = await _Host.start('::1', original.port);
      // Held here, because two tests stop the original mid-test and a closed
      // server's `port` is no longer readable.
      port = original.port;
      AppHttp.headersDeadline = const Duration(milliseconds: 400);
      AppHttp.idleDeadline = const Duration(milliseconds: 400);
      addTearDown(() async {
        AppHttp.debugResetDeadlines();
        AppHttp.serverRouter = null;
        await original.stop();
        await mirror.stop();
      });
    });

    Uri uriFor(String host) => Uri.parse('http://$host:$port/thing');

    test('a host that does not answer gives way to its mirror', () async {
      // Custom mode with nothing typed: the registry's hosts, in order, and
      // no race - the failover path, which is what this tests.
      router = ServerRouter(
        settings: _settings(ServerMode.custom),
        entries: <ServerEntry>[
          ServerEntry('test', <String>['127.0.0.1', '::1']),
        ],
      );
      AppHttp.serverRouter = router;
      await original.stop(); // Refused, not answered.

      final json = await AppHttp.getJson(uriFor('127.0.0.1'));

      expect(json, <String, String>{'from': '::1'});
      expect(mirror.requests, 1);
      expect(router.hasWinner('127.0.0.1'), isTrue);
    });

    test('a status is the server talking, not a reason to switch', () async {
      router = ServerRouter(
        settings: _settings(ServerMode.custom),
        entries: <ServerEntry>[
          ServerEntry('test', <String>['127.0.0.1', '::1']),
        ],
      );
      AppHttp.serverRouter = router;
      original.status = 500;

      // A 500 is an answer: it is accepted as-is and remembered, and the
      // mirror is never asked - the servers are the same content by a
      // different path, so a status says nothing about which is nearer.
      await expectLater(
        AppHttp.getJson(uriFor('127.0.0.1')),
        throwsA(
          isA<AppHttpException>().having((e) => e.statusCode, 'status', 500),
        ),
      );
      expect(mirror.requests, 0);
      expect(router.hasWinner('127.0.0.1'), isTrue);
      expect(router.candidatesFor('127.0.0.1').first, '127.0.0.1');
    });

    test('a timeout is a failure, so the mirror is tried', () async {
      router = ServerRouter(
        settings: _settings(ServerMode.custom),
        entries: <ServerEntry>[
          ServerEntry('test', <String>['127.0.0.1', '::1']),
        ],
      );
      AppHttp.serverRouter = router;
      original.stall = true;

      final json = await AppHttp.getJson(uriFor('127.0.0.1'));

      expect(json, <String, String>{'from': '::1'});
      expect(original.requests, 1);
      expect(mirror.requests, 1);
    });

    test('auto races, and the faster host wins', () async {
      router = ServerRouter(
        settings: _settings(ServerMode.auto),
        entries: <ServerEntry>[
          ServerEntry('test', <String>['127.0.0.1', '::1']),
        ],
      );
      AppHttp.serverRouter = router;
      original.delay = const Duration(milliseconds: 200); // The mirror is home.

      final json = await AppHttp.getJson(uriFor('127.0.0.1'));

      expect(json, <String, String>{'from': '::1'});
      // The loser was opened and then aborted; whether its handler had run
      // by the time the abort landed is a timing game, so it is bounded,
      // not counted.
      expect(original.requests, lessThanOrEqualTo(1));
      expect(mirror.requests, 1);
      expect(router.hasWinner('127.0.0.1'), isTrue);
      expect(router.candidatesFor('127.0.0.1').first, '::1');
    });

    test('the race is the first request only', () async {
      router = ServerRouter(
        settings: _settings(ServerMode.auto),
        entries: <ServerEntry>[
          ServerEntry('test', <String>['127.0.0.1', '::1']),
        ],
      );
      AppHttp.serverRouter = router;
      original.delay = const Duration(milliseconds: 200); // The mirror is home.

      await AppHttp.getJson(uriFor('127.0.0.1')); // Races; the mirror wins.
      await AppHttp.getJson(uriFor('127.0.0.1'));
      await AppHttp.getJson(uriFor('127.0.0.1'));

      // The winner took all three. The loser was raced once and never asked
      // again - a re-race would have asked it two more times.
      expect(mirror.requests, 3);
      expect(original.requests, lessThanOrEqualTo(1));
    });

    test('origin mode asks the original only', () async {
      router = ServerRouter(
        settings: _settings(ServerMode.origin),
        entries: <ServerEntry>[
          ServerEntry('test', <String>['127.0.0.1', '::1']),
        ],
      );
      AppHttp.serverRouter = router;

      await AppHttp.getJson(uriFor('127.0.0.1'));

      expect(mirror.requests, 0);
      expect(original.requests, 1);
    });

    test('custom mode asks the typed host, not the registry\'s', () async {
      router = ServerRouter(
        settings: _settings(ServerMode.custom)
          ..debugSetCustomHosts({
            'test': <String>['::1'],
          }),
        entries: <ServerEntry>[
          ServerEntry('test', <String>['127.0.0.1', '::1']),
        ],
      );
      AppHttp.serverRouter = router;

      final json = await AppHttp.getJson(uriFor('127.0.0.1'));

      expect(json, <String, String>{'from': '::1'});
      expect(original.requests, 0);
      expect(mirror.requests, 1);
    });

    test('two servers that both hang still error', () async {
      router = ServerRouter(
        settings: _settings(ServerMode.auto),
        entries: <ServerEntry>[
          ServerEntry('test', <String>['127.0.0.1', '::1']),
        ],
      );
      AppHttp.serverRouter = router;
      original.stall = true;
      mirror.stall = true;

      await expectLater(
        AppHttp.getJson(uriFor('127.0.0.1')),
        throwsA(isA<TimeoutException>()),
      );
    });

    test('a POST fails over like a GET does', () async {
      router = ServerRouter(
        settings: _settings(ServerMode.custom),
        entries: <ServerEntry>[
          ServerEntry('test', <String>['127.0.0.1', '::1']),
        ],
      );
      AppHttp.serverRouter = router;
      await original.stop();

      final json = await AppHttp.postJson(uriFor('127.0.0.1'), <String, int>{
        'a': 1,
      });

      expect(json, <String, String>{'from': '::1'});
    });

    test('an unlisted host passes through even when racing is on', () async {
      router = ServerRouter(
        settings: _settings(ServerMode.auto),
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
        // The default: nothing installed, so this is what every existing test
        // exercises.
        await AppHttp.getJson(uriFor('127.0.0.1'));

        expect(original.requests, 1);
        expect(mirror.requests, 0);
      },
    );
  });

  /// The assembler's downloads run through dartufbt's own `HttpClient`, so
  /// `AppHttp`'s routing never sees them: [AssemblerController] passes the
  /// router's answer to the fetcher's `url` argument instead. These pin that
  /// answer - the host this session has already heard from, the original
  /// until something has, and the fetcher's own default when nothing is
  /// installed at all.
  group('the assembler\'s ufbt fetcher', () {
    tearDown(() => AppHttp.serverRouter = null);

    test('with no router installed it reads as the fetcher\'s default', () {
      AppHttp.serverRouter = null;

      expect(AssemblerController.instance.routedUpdateServerUrl, '');
    });

    test('a service with no winner yet goes to its original', () {
      AppHttp.serverRouter = ServerRouter(settings: _settings(ServerMode.auto));

      expect(AssemblerController.instance.routedUpdateServerUrl, '');
    });

    test('it goes to the host the router already heard from', () {
      final router = ServerRouter(settings: _settings(ServerMode.auto));
      router.remember(
        'update.flipperzero.one',
        'update.flipperzero.aperturefox.ru',
      );
      AppHttp.serverRouter = router;

      expect(
        AssemblerController.instance.routedUpdateServerUrl,
        'https://update.flipperzero.aperturefox.ru',
      );
    });
  });

  group('ServerSettings store', () {
    setUp(() => SharedPreferences.setMockInitialValues(const {}));

    test('defaults to auto with no stored answer', () async {
      final settings = ServerSettings();
      await settings.load();

      expect(settings.mode, ServerMode.auto);
      expect(settings.customHostsFor('catalog'), isNull);
    });

    test('reads the stored mode back', () async {
      SharedPreferences.setMockInitialValues(const {
        'servers.mode': 'aperturefox',
      });
      final settings = ServerSettings();
      await settings.load();

      expect(settings.mode, ServerMode.aperturefox);
    });

    test('an unknown stored mode falls back to auto', () async {
      SharedPreferences.setMockInitialValues(const {
        'servers.mode': 'carrier-pigeon',
      });
      final settings = ServerSettings();
      await settings.load();

      expect(settings.mode, ServerMode.auto);
    });

    test('a stored custom host map is decoded tolerantly', () async {
      // ADR 0005: one bad service is skipped, not the whole setting lost.
      SharedPreferences.setMockInitialValues(const {
        'servers.custom':
            '{"catalog": ["a.example", "", 42], "ofw": "not a list"}',
      });
      final settings = ServerSettings();
      await settings.load();

      expect(settings.customHostsFor('catalog'), <String>['a.example']);
      expect(settings.customHostsFor('ofw'), isNull);
    });

    test('an answer that beat the read keeps', () async {
      // The screen can be reached before the read lands: `markChosen` is
      // what a setter calls first, and the read that arrives afterwards
      // must not overwrite it.
      SharedPreferences.setMockInitialValues(const {'servers.mode': 'origin'});
      final settings = ServerSettings();
      settings.debugMarkChosen();
      await settings.load();

      expect(settings.mode, ServerMode.auto);
    });

    test('setMode and setCustomHosts persist what they move', () async {
      final settings = ServerSettings();
      await settings.load();

      await settings.setMode(ServerMode.aperturefox);
      await settings.setCustomHosts('catalog', <String>['typed.example']);

      final stored = await SharedPreferences.getInstance();
      expect(stored.getString('servers.mode'), 'aperturefox');
      expect(stored.getString('servers.custom'), contains('typed.example'));
      // And a fresh read of the same store agrees with the screen.
      final reread = ServerSettings();
      await reread.load();
      expect(reread.mode, ServerMode.aperturefox);
      expect(reread.customHostsFor('catalog'), <String>['typed.example']);
    });
  });
}
