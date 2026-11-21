import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/apps/data/animation_files.dart';
import 'package:qunleashed/pages/apps/data/catalog_api.dart';
import 'package:qunleashed/services/http/app_http.dart';
import 'package:qunleashed/services/logging.dart';

import 'kept_lines.dart';

/// A frame that will not load: given up after a few rate limits rather than
/// retried for ever, and on the record either way.
///
/// Every failure here used to end in `_finish(job, null)` with nothing said,
/// and a 429 went back to the front of the queue with no limit - so a catalog
/// that kept answering 429 kept a preview fetching it for as long as it was on
/// screen, and a frame refused for its signature left no trace at all.

/// A catalog whose every frame answers with [answer].
class _Api extends AppsCatalogApi {
  _Api(this.answer);

  final Future<Uint8List> Function(int call) answer;
  int calls = 0;

  @override
  Future<Uint8List> fetchAnimationFile(String versionId, String name) =>
      answer(++calls);
}

AppHttpException _tooMany() =>
    AppHttpException(429, 'https://catalog.test/frame_0.bm', null);

void main() {
  setUp(recordKeptLines);

  /// What the read for one frame settles to. The timeout turns a retry that
  /// never ends into a failure rather than a hung suite - which needs the
  /// pause to be more than zero: with none, the next try starts in a
  /// microtask, and an endless run of those never lets the timeout fire.
  Future<Uint8List?> read(_Api api) =>
      AnimationFiles(api: api, rateLimitPause: const Duration(milliseconds: 50))
          .read('v1', 'frame_0.bm', wanted: () => true)
          .timeout(const Duration(seconds: 5));

  Iterable<String> caught() sync* {
    for (var i = 0; i < keptLines.length; i++) {
      if (keptLevels[i] == KeptLevel.caught) yield keptLines[i];
    }
  }

  test('a frame that is always rate limited is given up', () async {
    final api = _Api((_) async => throw _tooMany());

    expect(await read(api), isNull);

    expect(api.calls, 4, reason: 'the first try and three retries');
    expect(
      caught(),
      contains(
        allOf(
          contains('[Animations]'),
          contains('frame_0.bm'),
          contains('429'),
        ),
      ),
    );
  });

  test('a rate limit that lifts still loads the frame', () async {
    final frame = Uint8List.fromList([1, 2, 3]);
    final api = _Api((call) async => call < 3 ? throw _tooMany() : frame);

    expect(await read(api), frame);
    expect(caught(), isEmpty);
  });

  test(
    'a frame whose fetch throws is given up, and the cause is kept',
    () async {
      final api = _Api((_) async => throw StateError('signature refused'));

      expect(await read(api), isNull);

      expect(api.calls, 1);
      expect(
        caught(),
        contains(allOf(contains('frame_0.bm'), contains('signature refused'))),
      );
    },
  );

  test('a server switched away from keeps none of its frames', () async {
    final api = _Api((call) async => Uint8List.fromList([call]));
    final files = AnimationFiles(api: api);
    Future<Uint8List?> frame() =>
        files.read('v1', 'frame_0.bm', wanted: () => true);

    expect(await frame(), [1]);
    expect(await frame(), [1], reason: 'a second read is the cached one');

    api.server = 'https://other.test';
    expect(await frame(), [2]);

    api.server = AppsCatalogApi.defaultServer;
    expect(await frame(), [3], reason: 'the first server is asked again');
  });
}
