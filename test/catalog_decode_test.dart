import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/apps/data/catalog_api.dart';
import 'package:qunleashed/pages/apps/data/models/card.dart';
import 'package:qunleashed/pages/apps/data/models/category.dart';
import 'package:qunleashed/services/http/app_http.dart';

import 'kept_lines.dart';

/// Decoding a page of the apps catalogue.
///
/// Four list decodes in `catalog_api.dart` had the same shape:
/// `whereType<Map>().map(X.fromJson).toList()`. `whereType` filters out what
/// is not an object and does nothing about what is inside one, and `.toList()`
/// forces the lazy `.map`, so a throw arrives anyway — costing a page of 48
/// apps, up to 500 by uid, or the whole SDK list, which the catalogue context
/// turns into a disabled screen. #138.
///
/// They read entry by entry now, through one shared reader, and say once what
/// would not read.
void main() {
  setUp(recordKeptLines);

  setUp(() {
    clearKeptLines();
  });

  bool said(String fragment) => keptLines.any((l) => l.contains(fragment));

  Map<String, dynamic> card(String id) => {
    'id': id,
    'alias': id,
    'category_id': 'c',
    'author': 'someone',
    'created_at': 0,
    'updated_at': 0,
    'current_version': <String, dynamic>{
      'name': '1.0',
      'short_description': '',
    },
  };

  group('a list that reads cleanly', () {
    test('keeps every entry, in order', () {
      final out = readEach(
        [card('a'), card('b'), card('c')],
        AppCard.fromJson,
        'apps',
      );

      expect(out.items.map((c) => c.id), ['a', 'b', 'c']);
    });

    test('says nothing about it', () {
      readEach([card('a')], AppCard.fromJson, 'apps');

      expect(said('dropped'), isFalse);
    });

    test('reads an empty list as an empty list', () {
      expect(readEach([], AppCard.fromJson, 'apps').items, isEmpty);
      expect(said('dropped'), isFalse);
    });
  });

  group('one entry that will not read', () {
    // The defect: a page of 48 apps where one has a renamed field used to
    // arrive as no apps at all.
    test('costs itself and nothing else', () {
      final out = readEach(
        [
          card('a'),
          {'id': 7},
          card('c'),
        ],
        AppCard.fromJson,
        'apps',
      );

      expect(out.items.map((c) => c.id), ['a', 'c']);
    });

    test('is counted once, against the whole list', () {
      readEach(
        [
          card('a'),
          {'id': 7},
          card('c'),
        ],
        AppCard.fromJson,
        'apps',
      );

      expect(said('dropped 1 of 3 apps'), isTrue);
    });

    // `whereType` used to drop these in silence, which is the same loss with
    // less evidence.
    test('includes an entry that is not an object at all', () {
      final out = readEach(
        [card('a'), 'not an object', 7, null],
        AppCard.fromJson,
        'apps',
      );

      expect(out.items, hasLength(1));
      expect(out.skipped, 3);
      expect(out.seen, 4);
      expect(said('dropped 3 of 4 apps'), isTrue);
    });

    test('is named for the list it was in', () {
      readEach(
        [
          {'id': 7},
        ],
        AppCategory.fromJson,
        'categories',
      );

      expect(said('categories'), isTrue);
    });

    // A count says something went; which app, and why, is what a report
    // can act on.
    test('is named by index, id and error', () {
      readEach(
        [
          card('a'),
          card('b')..['current_version'] = {'name': 3},
        ],
        AppCard.fromJson,
        'apps',
      );

      expect(
        keptLines.any((l) => l.contains('#1 (b): ') && l.contains('String')),
        isTrue,
      );
    });

    test('names the first five and no more', () {
      readEach([for (var i = 0; i < 7; i++) 'x$i'], AppCard.fromJson, 'apps');

      final line = keptLines.singleWhere((l) => l.contains('dropped 7 of 7'));
      expect(line, contains('#4'));
      expect(line, isNot(contains('#5')));
      expect(line, endsWith('…'));
    });
  });

  // A card with no id used to read as `id: ''` and pass, and every screen
  // after it guarded against the blank. It is dropped where it is read.
  group('a card without an id or an alias', () {
    test('is dropped and counted', () {
      final out = readEach(
        [card('a'), card('b')..remove('id'), card('c')..['alias'] = '  '],
        AppCard.fromJson,
        'apps',
      );

      expect(out.items.map((c) => c.id), ['a']);
      expect(out.skipped, 2);
      expect(said('card without id'), isTrue);
      expect(said('card c without alias'), isTrue);
    });

    test('reads by `_id` as well', () {
      final out = readEach(
        [
          card('b')
            ..remove('id')
            ..['_id'] = 'b',
        ],
        AppCard.fromJson,
        'apps',
      );

      expect(out.items.single.id, 'b');
    });
  });

  group('a list that reads as nothing', () {
    // Every entry bad is a feed whose shape has changed, and the screen it
    // fills goes empty. That is worth one line, not fifty.
    test('says so once rather than per entry', () {
      readEach(
        [
          {'id': 1},
          {'id': 2},
          {'id': 3},
        ],
        AppCard.fromJson,
        'apps',
      );

      expect(said('dropped 3 of 3 apps'), isTrue);
      expect(keptLines.where((l) => l.contains('dropped')), hasLength(1));
    });
  });

  // The caller stores it and the screen reads it; nothing downstream should be
  // able to add to a decoded page.
  test('hands back a list the caller cannot change', () {
    final out = readEach([card('a')], AppCard.fromJson, 'apps').items;

    expect(() => out.add(out.first), throwsUnsupportedError);
  });

  // A page of the catalogue is full by what the server sent. Counting what
  // read made one bad app the end of the list: a page of 48 came back as 47,
  // `hasMore` said no, the controller stopped asking, and the short page sat
  // in the five-minute cache.
  group('a full page with one entry that will not read', () {
    late HttpServer server;
    late Directory cache;
    const limit = 4;
    const offset = 8;

    setUp(() async {
      cache = Directory.systemTemp.createTempSync('catalog_decode');
      AppHttp.jsonCacheDirectory = cache;
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) async {
        request.response.headers.contentType = ContentType.json;
        request.response.write(
          jsonEncode([
            card('a'),
            // `version` as a number: the model casts it to a String.
            card('b')..['current_version'] = {'name': 3},
            card('c'),
            card('d'),
          ]),
        );
        await request.response.close();
      });
    });

    tearDown(() async {
      await server.close(force: true);
      AppHttp.jsonCacheDirectory = null;
      cache.deleteSync(recursive: true);
    });

    String host() => 'http://127.0.0.1:${server.port}';

    void expectFull(AppsPage page) {
      expect(page.items.map((c) => c.id), ['a', 'c', 'd']);
      expect(page.hasMore, isTrue);
      expect(page.nextOffset, offset + limit);
    }

    test('still has more, on v1', () async {
      final api = CatalogV1Api(server: host(), userAgent: 'test');
      expectFull(
        await api.fetchApps(
          offset: offset,
          limit: limit,
          family: CatalogFamily.apps,
        ),
      );
    });

    test('still has more, on v0', () async {
      final api = CatalogV0Api(server: host(), userAgent: 'test');
      expectFull(await api.fetchApps(offset: offset, limit: limit));
    });
  });
}
