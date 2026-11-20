import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/apps/catalog/widgets/sort_button.dart';
import 'package:qunleashed/pages/apps/data/catalog_api.dart';
import 'package:qunleashed/pages/apps/data/catalog_server.dart';
import 'package:qunleashed/services/http/app_http.dart';
import 'package:qunleashed/services/localization/l10n.dart';
import 'package:qunleashed/theme/theme.dart';

/// What a catalog protocol can do is said once, on the api, and everything
/// that offers or asks for it reads it there: the request guard, the sort
/// button, the section tabs.
void main() {
  const dates = {
    AppsSort.newUpdates,
    AppsSort.oldUpdates,
    AppsSort.newReleases,
    AppsSort.oldReleases,
  };

  test('each protocol declares its orders and sections', () {
    final table = {
      CatalogProtocol.v0: (sorts: dates, hasSections: false),
      CatalogProtocol.v1: (sorts: AppsSort.values.toSet(), hasSections: true),
    };
    for (final MapEntry(key: protocol, value: expected) in table.entries) {
      final api = AppsCatalogApi()..protocol = protocol;
      expect(api.sorts, expected.sorts, reason: protocol.name);
      expect(api.hasSections, expected.hasSections, reason: protocol.name);
    }
  });

  group('the request guard', () {
    late HttpServer server;
    late Directory cache;
    late AppsCatalogApi api;
    // The binding answers every request with a 400 of its own; these go to
    // the loopback server below.
    HttpOverrides? bindingHttp;

    setUp(() async {
      bindingHttp = HttpOverrides.current;
      HttpOverrides.global = null;
      cache = Directory.systemTemp.createTempSync('catalog_capabilities');
      AppHttp.jsonCacheDirectory = cache;
      CatalogServer.allowHttpForTesting = true;
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) async {
        request.response
          ..headers.contentType = ContentType.json
          ..write(jsonEncode(const []));
        await request.response.close();
      });
      api = AppsCatalogApi(server: 'http://127.0.0.1:${server.port}')
        ..protocol = CatalogProtocol.v0;
    });

    tearDown(() async {
      CatalogServer.allowHttpForTesting = false;
      await server.close(force: true);
      HttpOverrides.global = bindingHttp;
      AppHttp.jsonCacheDirectory = null;
      cache.deleteSync(recursive: true);
    });

    test('refuses on v0 exactly the orders outside its sorts', () async {
      final refused = <AppsSort>{};
      for (final sort in AppsSort.values) {
        try {
          await api.fetchApps(sortBy: sort);
        } on CatalogNeedsV1Exception catch (e) {
          expect(e.sort, sort);
          refused.add(sort);
        }
      }
      expect(refused, AppsSort.values.toSet().difference(api.sorts));
      expect(refused, isNotEmpty);
    });
  });

  group('the sort button', () {
    /// The fields the open menu offers, by label, the directions left out.
    Future<List<String>> offered(
      WidgetTester tester,
      Set<AppsSort> allowed,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.dark, const Color(0xFFCC241D)),
          home: Scaffold(
            body: CatalogSortButton(
              value: AppsSort.newUpdates,
              onChanged: (_) {},
              allowed: allowed,
            ),
          ),
        ),
      );
      await tester.tap(find.byType(CatalogSortButton));
      await tester.pumpAndSettle();
      return [
        for (final item in tester.widgetList<MenuItemButton>(
          find.byType(MenuItemButton),
        ))
          (item.child! as Text).data!,
      ]..removeWhere(
        (label) =>
            label == l10n.sortNewestFirst ||
            label == l10n.catalogSortOldestFirst,
      );
    }

    final cases = <String, (Set<AppsSort>, List<String> Function())>{
      'v0': (
        (AppsCatalogApi()..protocol = CatalogProtocol.v0).sorts,
        () => [l10n.sortFieldUpdated, l10n.sortFieldReleased],
      ),
      'v1': (
        (AppsCatalogApi()..protocol = CatalogProtocol.v1).sorts,
        () => [
          l10n.sortPopularWeek,
          l10n.sortPopular,
          l10n.sortFieldUpdated,
          l10n.sortFieldReleased,
          l10n.sortFieldName,
        ],
      ),
      // One direction of a date is enough to offer the date.
      'one direction and one popularity': (
        {AppsSort.oldReleases, AppsSort.popular},
        () => [l10n.sortPopular, l10n.sortFieldReleased],
      ),
    };
    for (final MapEntry(key: name, value: (allowed, labels)) in cases.entries) {
      testWidgets('offers exactly the fields $name covers', (tester) async {
        expect(await offered(tester, allowed), labels());
      });
    }
  });
}
