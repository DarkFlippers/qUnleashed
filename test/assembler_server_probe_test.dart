// A build server that does not answer is on record.
//
// The probe decides whether the catalog offers builds from source at all, and
// its failure went to `debugPrint`, which no log keeps: the catalog offered
// none for the next five minutes, and nothing anywhere said why. #357
import 'dart:io';

import 'package:dartufbt/dartufbt.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/services/assembler/controller.dart';
import 'package:qunleashed/services/assembler/remote_build_service.dart';
import 'package:qunleashed/services/logging.dart';

import 'kept_lines.dart';

void main() {
  final controller = AssemblerController.instance;
  late HttpServer server;
  late int answer;

  setUp(() async {
    recordKeptLines();
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      request.response.statusCode = answer;
      request.response.write('{}');
      await request.response.close();
    });
    addTearDown(() => server.close(force: true));
    controller.remote = RemoteBuildService.test(
      serverUrl: 'http://127.0.0.1:${server.port}',
      sharedKey: 'key',
    );
    // Nothing deployed, so the server is what is asked - and this computer's
    // own ~/.ufbt is left alone.
    controller.readStatus = () => const UfbtStatus(
      stateDir: '',
      downloadDir: '',
      toolchainDir: '',
      sdkDir: '',
      previousTask: null,
      toolchain: UfbtToolchainInfo(
        archDir: '',
        version: '',
        url: '',
        installedVersion: null,
        isDeployed: false,
      ),
    );
  });

  test('a server that fails is kept, with why', () async {
    answer = 503;

    expect(await controller.builderAvailable(force: true), isFalse);

    final kept = keptAbout('build server unreachable');
    expect(kept, hasLength(1));
    expect(kept.single, contains('503'));
    expect(keptLevelOf(kept.single), KeptLevel.caught, reason: 'no alert');
  });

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
