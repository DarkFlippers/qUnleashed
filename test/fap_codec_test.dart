import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/codec/fap/info.dart';
import 'package:qunleashed/components/codec/fap/details.dart';
import 'package:qunleashed/pages/apps/data/models/installed_app.dart';
import 'package:qunleashed/components/fap_facts.dart';
import 'package:qunleashed/theme/theme.dart';

import 'fap_fixture.dart';

void main() {
  group('FapInfo.parse', () {
    test('reads the manifest of a well-formed fap', () {
      final info = FapInfo.parse(buildFap());
      final manifest = info!.manifest!;

      expect(manifest.isValid, isTrue);
      expect(manifest.name, 'Test App');
      expect(manifest.api, '86.3');
      expect(manifest.target, 'f7');
      expect(manifest.stackSize, 2048);
      expect(manifest.version, '4.2');
      expect(manifest.hasIcon, isTrue);
      expect(manifest.isPlugin, isFalse);
    });

    test('lists undefined symbols as API imports', () {
      final info = FapInfo.parse(buildFap())!;
      expect(info.imports, ['furi_delay_ms', 'furi_record_open']);
    });

    test('accounts for every section the loader allocates', () {
      final info = FapInfo.parse(buildFap())!;

      expect(info.codeSize, 256);
      expect(info.readOnlyDataSize, 64);
      expect(info.bssSize, 128);
      expect(info.relocationSize, 32);
      expect(info.ramTotal, 256 + 64 + 128 + 32);
      expect(info.ramLargestBlock, 256);
      expect(info.hasFastRelocations, isTrue);
    });

    test('skips ARM sections the firmware ignores', () {
      final info = FapInfo.parse(buildFap())!;
      expect(
        info.loadedSections.map((s) => s.name),
        isNot(contains('.ARM.exidx')),
      );
    });

    test('unpacks the assets bundle', () {
      final assets = FapInfo.parse(buildFap())!.assets!;

      expect(assets.dirs, ['sounds']);
      expect(assets.files.map((f) => f.path), [
        'plugins/extra.fal',
        'tone.wav',
      ]);
      expect(assets.totalSize, 7);
      expect(assets.signature, '0102030405060708090a0b0c0d0e0f10');
      expect(assets.plugins.single.path, 'plugins/extra.fal');
    });

    test('rejects files that are not ELF', () {
      expect(FapInfo.parse(Uint8List.fromList([1, 2, 3, 4])), isNull);
    });

    test('reports a broken manifest', () {
      final bytes = buildFap(metaMagic: 0xdeadbeef);
      expect(FapInfo.parse(bytes)!.isValid, isFalse);
    });
  });

  group('evaluateFap', () {
    FapInfo info({int apiMajor = 86, int target = 7}) =>
        FapInfo.parse(buildFap(apiMajor: apiMajor, target: target))!;

    test('passes an app built for the same API major', () {
      final compat = evaluateFap(info(), deviceApi: '86.9', deviceTarget: 'f7');
      expect(compat.verdict, FapVerdict.ok);
      expect(compat.isBlocking, isFalse);
    });

    test('flags an app built for an older API', () {
      final compat = evaluateFap(
        info(apiMajor: 85),
        deviceApi: '86.9',
        deviceTarget: 'f7',
      );
      expect(compat.verdict, FapVerdict.apiTooOld);
      expect(compat.isBlocking, isTrue);
    });

    test('flags an app built for a newer API', () {
      final compat = evaluateFap(
        info(apiMajor: 88),
        deviceApi: '86.9',
        deviceTarget: 'f7',
      );
      expect(compat.verdict, FapVerdict.apiTooNew);
    });

    test('flags a hardware target mismatch', () {
      final compat = evaluateFap(
        info(target: 18),
        deviceApi: '86.9',
        deviceTarget: 'f7',
      );
      expect(compat.verdict, FapVerdict.targetMismatch);
    });

    test('stays quiet when the device API is unknown', () {
      final compat = evaluateFap(info(), deviceApi: null, deviceTarget: null);
      expect(compat.verdict, FapVerdict.unknown);
      expect(compat.isBlocking, isFalse);
    });

    test('marks unreadable files', () {
      expect(evaluateFap(null).verdict, FapVerdict.unreadable);
    });

    // The manager's row shows it, and has nothing else to show it from.
    test('names the API of an app whose manifest is damaged', () {
      final compat = evaluateFap(
        FapInfo.parse(buildFap(metaMagic: 0xdeadbeef)),
      );
      expect(compat.verdict, FapVerdict.invalidManifest);
      expect(compat.appApi, isNotNull);
    });

    // An app that was never copied here has a manifest and no file.
    test('judges by the API alone', () {
      FapVerdict of(String? app, String? device) =>
          evaluateApi(app, deviceApi: device).verdict;

      expect(of('86.3', '86.0'), FapVerdict.ok);
      expect(of('80.0', '86.0'), FapVerdict.apiTooOld);
      expect(of('88.0', '86.0'), FapVerdict.apiTooNew);
      expect(of(null, '86.0'), FapVerdict.unknown);
      expect(of('', '86.0'), FapVerdict.unknown);
      expect(of('86.0', null), FapVerdict.unknown);
    });

    test('a broken file is not one for another firmware', () {
      expect(
        [
          for (final v in FapVerdict.values)
            if (FapCompat(v).isForOtherFirmware) v,
        ],
        [FapVerdict.targetMismatch, FapVerdict.apiTooOld, FapVerdict.apiTooNew],
      );
    });
  });

  group('FapFactsPanel', () {
    Future<void> pump(WidgetTester tester, InstalledApp app) {
      return tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.dark, Colors.orange),
          home: Scaffold(
            body: FapFactsPanel(
              info: app.fap,
              checked: app.fapChecked,
              deviceApi: '86.9',
              deviceTarget: 'f7',
            ),
          ),
        ),
      );
    }

    InstalledApp app({FapInfo? fap, bool checked = true}) => InstalledApp(
      alias: 'test_app',
      path: '/ext/apps/Tools/test_app.fap',
      folder: 'Tools',
      size: 512,
      fap: fap,
      fapChecked: checked,
    );

    testWidgets('asks for a sync when the file was not read', (tester) async {
      await pump(tester, app(checked: false));
      expect(find.textContaining('Sync the manager'), findsOneWidget);
    });

    testWidgets('shows what the loader would allocate', (tester) async {
      await pump(tester, app(fap: FapInfo.parse(buildFap())));

      expect(find.text('Runs on this firmware'), findsNothing);
      expect(find.text('86.3'), findsOneWidget);
      expect(find.text('f7'), findsOneWidget);
      expect(find.text('480 B'), findsOneWidget);
      expect(find.textContaining('2 files'), findsOneWidget);
      expect(find.text('fast (fastfap)'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('explains why an app will not start', (tester) async {
      await pump(tester, app(fap: FapInfo.parse(buildFap(apiMajor: 84))));
      expect(find.text('Built for API 84.3, firmware is 86.9'), findsOneWidget);
    });
  });
}
