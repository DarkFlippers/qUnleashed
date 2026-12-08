// What Files asks of the dictionaries - whether a file is one - answered from
// a list in services, because Files may not import the tool. The list and the
// tool's own kinds are two spellings of one set, held together here.
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/tools/key_dicts/kinds.dart';
import 'package:qunleashed/services/storage/key_dict_storage.dart';

void main() {
  test("the list Files reads is the tool's dictionaries, in its order", () {
    expect(keyDictPaths, [for (final kind in KeyDictKind.values) kind.paths]);
  });

  test('a user or a system file is a dictionary, in any case', () {
    for (final kind in KeyDictKind.values) {
      expect(isKeyDictFile(kind.paths.user), isTrue, reason: kind.name);
      expect(isKeyDictFile(kind.paths.system), isTrue, reason: kind.name);
      expect(
        isKeyDictFile(kind.paths.user.toUpperCase()),
        isTrue,
        reason: 'FAT: the same file',
      );
    }
  });

  test('the copies beside one, and a per-card dictionary, are not', () {
    final mfc = KeyDictKind.mfClassic.paths;
    expect(isKeyDictFile(mfc.backup), isFalse);
    expect(isKeyDictFile('${mfc.user}.tmp'), isFalse);
    expect(
      isKeyDictFile('/ext/nfc/assets/mf_classic_dict_1a2b3c4d.nfc'),
      isFalse,
    );
    expect(isKeyDictFile('/ext/nfc/mf_classic_dict_user.nfc'), isFalse);
  });
}
