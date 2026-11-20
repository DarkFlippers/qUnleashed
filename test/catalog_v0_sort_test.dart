import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/apps/catalog/controller.dart';
import 'package:qunleashed/pages/apps/data/apps_backend.dart';
import 'package:qunleashed/pages/apps/data/catalog_api.dart';
import 'package:qunleashed/pages/apps/data/catalog_server.dart';
import 'package:qunleashed/services/http/app_http.dart';

/// The official catalog (v0) orders by date, on the server, and by nothing
/// else. Name and popularity are v1's: v0 is never asked for them, and the
/// app does not sort what v0 sent into an order of its own. What the button
/// offers is `catalog_capabilities_test.dart`'s.
void main() {
  group('a controller on v0', () {
    TestWidgetsFlutterBinding.ensureInitialized();
    late HttpServer server;
    late Directory cache;
    final requests = <Uri>[];
    final api = AppsBackend.instance.api;
    // The binding answers every request with a 400 of its own; these go to
    // the loopback server below.
    HttpOverrides? bindingHttp;

    // Out of date order on purpose: the newest first, then the oldest.
    final served = [
      for (final (alias, updated, created) in [
        ('zeta', 300, 10),
        ('alpha', 100, 30),
        ('mid', 200, 20),
      ])
        {
          'id': alias.padRight(24, '0'),
          'alias': alias,
          'updated_at': updated,
          'created_at': created,
        },
    ];

    setUp(() async {
      requests.clear();
      bindingHttp = HttpOverrides.current;
      HttpOverrides.global = null;
      cache = Directory.systemTemp.createTempSync('catalog_v0_sort');
      AppHttp.jsonCacheDirectory = cache;
      CatalogServer.allowHttpForTesting = true;
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) async {
        requests.add(request.uri);
        request.response.headers.contentType = ContentType.json;
        if (request.uri.path == '/api/v0/0/application') {
          request.response.write(jsonEncode(served));
        } else {
          request.response.statusCode = 404;
        }
        await request.response.close();
      });
      api
        ..server = 'http://127.0.0.1:${server.port}'
        ..protocol = CatalogProtocol.v0;
    });

    tearDown(() async {
      api
        ..server = AppsCatalogApi.defaultServer
        ..protocol = CatalogProtocol.v1;
      CatalogServer.allowHttpForTesting = false;
      await server.close(force: true);
      HttpOverrides.global = bindingHttp;
      AppHttp.jsonCacheDirectory = null;
      cache.deleteSync(recursive: true);
    });

    Future<AppsCatalogController> loaded(AppsSort picked) async {
      final ctrl = AppsCatalogController();
      addTearDown(ctrl.dispose);
      ctrl.selectSort(picked);
      await ctrl.refresh();
      return ctrl;
    }

    for (final picked in [
      AppsSort.alphabetical,
      AppsSort.popular,
      AppsSort.popularWeek,
    ]) {
      test('asks by update date where ${picked.name} was picked', () async {
        final ctrl = await loaded(picked);
        expect(ctrl.sort, AppsSort.newUpdates);
        expect(ctrl.lastError, isNull);
        expect(requests, isNotEmpty);
        for (final uri in requests) {
          expect(uri.path, '/api/v0/0/application');
          expect(uri.queryParameters['sort_by'], 'updated_at');
          expect(uri.queryParameters['sort_order'], '-1');
        }
        expect(ctrl.apps, hasLength(served.length));
      });
    }

    for (final picked in [AppsSort.newUpdates, AppsSort.oldReleases]) {
      test('keeps the cards in the order the server sent for '
          '${picked.name}', () async {
        final ctrl = await loaded(picked);
        expect(ctrl.lastError, isNull);
        expect(requests.last.queryParameters['sort_by'], picked.field);
        expect(requests.last.queryParameters['sort_order'], '${picked.order}');
        expect(ctrl.apps.map((card) => card.alias), ['zeta', 'alpha', 'mid']);
      });
    }
  });
}
