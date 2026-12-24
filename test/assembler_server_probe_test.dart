// A build server that does not answer is on record.
//
// The probe decides whether the catalog offers builds from source at all, and
// its failure went to `debugPrint`, which no log keeps: the catalog offered
// none for at least the next five minutes, and nothing anywhere said why. #357
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/services/assembler/controller.dart';
import 'package:qunleashed/services/assembler/remote_build_service.dart';
import 'package:qunleashed/services/logging.dart';

import 'kept_lines.dart';
import 'ufbt_status_fixture.dart';

void main() {
  final controller = AssemblerController.instance;
  late HttpServer server;
  late int answer;
  late String page;

  setUp(() async {
    recordKeptLines();
    page = '{}';
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      request.response.statusCode = answer;
      request.response.write(page);
      await request.response.close();
    });
    addTearDown(() => server.close(force: true));
    controller.remote = RemoteBuildService.test(
      serverUrl: 'http://127.0.0.1:${server.port}',
      sharedKey: 'key',
    );
    // Nothing deployed, so the server is what is asked - and this computer's
    // own ~/.ufbt is left alone.
    controller.readStatus = ufbtStatus;
  });

  test('a server that fails is kept, with why', () async {
    answer = 503;

    expect(await controller.builderAvailable(force: true), isFalse);

    final kept = keptAbout('build server unreachable');
    expect(kept, hasLength(1));
    expect(kept.single, contains('503'));
    expect(keptLevelOf(kept.single), KeptLevel.caught, reason: 'no alert');
  });

  // Its proxy answers for it. The sentences for a failed build name the host of
  // the app's bundle here, or the signature, and this call has neither.
  for (final code in [401, 404, 502, 504]) {
    test('and one that is down behind a proxy, by its code: $code', () async {
      answer = code;
      page = '<html>Bad gateway</html>';

      expect(await controller.builderAvailable(force: true), isFalse);

      expect(keptLines, hasLength(1));
      expect(keptLines.single, contains('HTTP $code'));
    });
  }

  test('and is asked once while that answer is kept', () async {
    answer = 503;
    await controller.builderAvailable(force: true);
    answer = 200;

    expect(await controller.builderAvailable(), isFalse);
    expect(keptAbout('build server unreachable'), hasLength(1));
  });

  test('one that answers leaves nothing', () async {
    answer = 200;

    expect(await controller.builderAvailable(force: true), isTrue);
    expect(keptAbout('build server unreachable'), isEmpty);
  });
}
