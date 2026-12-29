import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/tools/mifare/hardnested_recoverer.dart';
import 'package:qunleashed/pages/tools/mifare/mfkey32_models.dart';
import 'package:qunleashed/pages/tools/mifare/nested_models.dart';
import 'package:qunleashed/pages/tools/mifare/nested_recoverer.dart';
import 'package:qunleashed/pages/tools/mifare/recover_controller.dart';
import 'package:qunleashed/pages/tools/mifare/recover_models.dart';
import 'package:qunleashed/services/localization/l10n.dart';
import 'package:qunleashed/services/native.dart';
import 'package:qunleashed/services/storage/key_dict_storage.dart';

import 'kept_lines.dart';
import 'recover_controller_test.dart'
    show FakeKnownKeys, FakeNested, FakeUploadClient;
import 'recover_reader_keys_test.dart' show FakeReaderCrack, line;

/// A tag attack that throws costs its sector key, not the run - and a missing
/// engine is reported once for each attack it stops.
///
/// Left to propagate, the throw reached the run's own catch, which ends the
/// run before the dictionary write - so the keys the other pairs gave up,
/// already on screen, were never saved.
void main() {
  test(
    'a nested attack that throws costs its sector key, not the run',
    () async {
      recordKeptLines();
      const log =
          'Sec 1 key A cuid e37aa759 nt0 aaaaaaaa ks0 11111111 par0 1111 '
          'nt1 bbbbbbbb ks1 22222222 par1 1111 dist 0\n'
          'Sec 2 key A cuid e37aa759 nt0 cccccccc ks0 33333333 par0 1111 '
          'nt1 dddddddd ks1 44444444 par1 1111 dist 0\n';
      final key = BigInt.parse('A0A1A2A3A4A5', radix: 16);
      final controller = RecoverController(
        client: FakeUploadClient(
          '',
          byPath: {pathNestedLog: log, mfClassicKeyDict.user: ''},
        ),
        // Sector 1 is the first attacked: the log's order.
        nestedRecoverer: FakeNested(
          key,
          onFirstCall: () => throw const FormatException('the engine broke'),
        ),
        knownKeyFilter: (_) => FakeKnownKeys(),
      );
      addTearDown(controller.dispose);

      await controller.start();

      final saved = controller.state as RecoverSaved;
      expect(saved.hasFailures, isTrue);
      expect(saved.keys, [formatMifareKey(key.toInt())]);
      expect(controller.entries.map((e) => (e.sectorName, e.key, e.note)), [
        ('1', null, l10n.mfAttackFailed),
        ('2', formatMifareKey(key.toInt()), null),
      ]);
      expect(controller.doneUnits, controller.totalUnits);
      expect(keptAbout('[Recover] nested attack failed on 1/'), isNotEmpty);
    },
  );

  // The two attacks look up different symbols in the library. One flag for
  // both would report whichever ran first, and the other only once that one
  // was fixed and shipped.
  test('a missing engine is reported once for each attack it stops', () async {
    recordKeptLines();
    const unavailable = NativeEngineUnavailable('no symbol');
    final controller = RecoverController(
      client: FakeUploadClient(
        '',
        byPath: {
          pathNonceLog: '${line(1, 2)}\n${line(3, 4, sector: 1)}\n',
          pathNestedLog:
              'Sec 2 key A cuid e37aa759 nt0 aaaaaaaa ks0 11111111 par0 1111 '
              'nt1 bbbbbbbb ks1 22222222 par1 1111 dist 0\n',
          mfClassicKeyDict.user: '',
        },
      ),
      mfRecoverer: FakeReaderCrack(onAttack: (_) => throw unavailable),
      nestedRecoverer: FakeNested(
        BigInt.zero,
        onFirstCall: () => throw unavailable,
      ),
      knownKeyFilter: (_) => FakeKnownKeys(),
    );
    addTearDown(controller.dispose);

    await controller.start();

    expect(controller.entries.map((e) => e.note), [
      for (var i = 0; i < 3; i++) l10n.mfAttackUnavailable,
    ]);
    expect(
      keptAbout('[Recover] native engine unavailable'),
      unorderedEquals([contains('mfkey32 attack'), contains('nested attack')]),
    );
  });

  group('a hardnested attack that throws', () {
    // A weak pair and two hardnested groups, sectors 1, 5 and 6.
    const log =
        'Sec 1 key A cuid e37aa759 nt0 aaaaaaaa ks0 11111111 par0 1111 '
        'nt1 bbbbbbbb ks1 22222222 par1 1111 dist 0\n'
        'Sec 5 key A cuid e37aa759 nt0 db7df8ae ks0 77ff617e par0 1111\n'
        'Sec 6 key A cuid e37aa759 nt0 aabbccdd ks0 11223344 par0 1111\n';

    RecoverController controllerThrowing(
      Object Function(int call) hardnested, {
      NestedRecoverer? nested,
    }) => RecoverController(
      client: FakeUploadClient(
        '',
        byPath: {pathNestedLog: log, mfClassicKeyDict.user: ''},
      ),
      nestedRecoverer: nested ?? FakeNested.several(const []),
      hardnestedRecoverer: _ThrowingHardnested(hardnested),
      knownKeyFilter: (_) => FakeKnownKeys(),
    );

    // Each call says something different, so the log's fold cannot be what
    // keeps it to one line. Nested is unusable too: a guard shared with that
    // attack would say hardnested's line never.
    test('for a library it cannot use says so once, on every group', () async {
      recordKeptLines();
      final controller = controllerThrowing(
        (call) => NativeEngineUnavailable('group $call'),
        nested: FakeNested(
          BigInt.zero,
          onFirstCall: () => throw const NativeEngineUnavailable('nested'),
        ),
      );
      addTearDown(controller.dispose);

      await controller.start();

      expect(controller.entries.map((e) => (e.sectorName, e.note)), [
        ('1', l10n.mfAttackUnavailable),
        ('5', l10n.mfHardnestedUnavailable),
        ('6', l10n.mfHardnestedUnavailable),
      ]);
      expect(
        keptAbout('[Recover] hardnested engine unavailable'),
        hasLength(1),
      );
      expect(
        keptAbout('[Recover] native engine unavailable for the nested attack'),
        hasLength(1),
      );
    });

    test('for any other reason says so for each group', () async {
      recordKeptLines();
      final controller = controllerThrowing(
        (call) => StateError('group $call'),
      );
      addTearDown(controller.dispose);

      await controller.start();

      expect(controller.entries.map((e) => (e.sectorName, e.note)), [
        ('1', null),
        ('5', l10n.mfHardnestedFailed),
        ('6', l10n.mfHardnestedFailed),
      ]);
      expect(keptAbout('[Recover] hardnested engine failed'), hasLength(2));
      expect((controller.state as RecoverSaved).hasFailures, isTrue);
    });
  });
}

/// A hardnested engine whose every call throws what [error] gives for it.
class _ThrowingHardnested implements HardnestedRecoverer {
  _ThrowingHardnested(this.error);

  final Object Function(int call) error;
  int _calls = 0;

  @override
  Future<HardnestedResult> recoverKey({
    required int cuid,
    required List<int> ntEnc,
    required List<int> parEnc,
    void Function(double fraction)? onProgress,
    bool Function()? isCancelled,
  }) async => throw error(++_calls);
}
