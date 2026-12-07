import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/tools/mifare/mfkey32_models.dart';
import 'package:qunleashed/pages/tools/mifare/nested_api.dart';
import 'package:qunleashed/pages/tools/mifare/nested_models.dart';
import 'package:qunleashed/pages/tools/mifare/nested_recoverer.dart';
import 'package:qunleashed/pages/tools/mifare/recover_controller.dart';
import 'package:qunleashed/pages/tools/mifare/recover_models.dart';
import 'package:qunleashed/services/localization/l10n.dart';
import 'package:qunleashed/services/storage/key_dict_storage.dart';

import 'kept_lines.dart';
import 'recover_controller_test.dart'
    show FakeKnownKeys, FakeReaderApi, FakeTagApi, FakeUploadClient;

/// A nested attack that throws costs its sector key, not the run.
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
        mfApi: FakeReaderApi(),
        nestedApi: FakeTagApi(exists: true),
        nestedRecoverer: _FailsOnSector('1', key),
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
}

/// Throws on [sector] and answers [key] for every other.
class _FailsOnSector implements NestedRecoverer {
  _FailsOnSector(this.sector, this.key);

  final String sector;
  final BigInt key;

  @override
  Future<BigInt?> recoverKey(NestedNonce nonce) async {
    if (nonce.sectorName == sector) {
      throw const FormatException('the engine broke');
    }
    return key;
  }
}
