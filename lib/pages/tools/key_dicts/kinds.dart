import 'package:flutter/material.dart';

import '../../../services/localization/l10n.dart';
import '../../../services/storage/key_dict_storage.dart';
import '../../../theme/colors/category.dart';

/// Which radio a dictionary's keys are for, for the overview's two groups.
enum KeyDictBand { nfc, rfid }

/// The key dictionaries the Flipper keeps a user copy of.
///
/// The paths are the records in `key_dict_storage.dart`, which MIFARE Classic
/// and Ultralight-C recovery write through, so the page that edits a
/// dictionary and the run that adds to it cannot disagree about which file
/// that is. Every one is read with the firmware's `keys_dict` reader and tried
/// user list first, top to bottom, then the built-in list - after, for MIFARE
/// Classic, a per-card `mf_classic_dict_<uid>.nfc` when there is one.
///
/// KeeLoq's `keeloq_mfcodes_user` is not here on purpose: a different format,
/// out of scope for this page.
enum KeyDictKind {
  mfClassic(mfClassicKeyDict, KeyDictBand.nfc),
  mfPlus(mfPlusKeyDict, KeyDictBand.nfc),
  mfUltralightC(mfUltralightCKeyDict, KeyDictBand.nfc),
  mfUltralightAes(mfUltralightAesKeyDict, KeyDictBand.nfc),
  t5577(t5577KeyDict, KeyDictBand.rfid);

  const KeyDictKind(this.paths, this.band);

  final KeyDictPaths paths;
  final KeyDictBand band;

  int get keyChars => paths.keyChars;

  String title(L10n l10n) => switch (this) {
    mfClassic => l10n.keyDictsMfClassic,
    mfPlus => l10n.keyDictsMfPlus,
    mfUltralightC => l10n.keyDictsMfUltralightC,
    mfUltralightAes => l10n.keyDictsMfUltralightAes,
    t5577 => l10n.keyDictsT5577,
  };

  /// What one entry is, with its size: a password for the T5577, a key for
  /// the rest.
  String unit(L10n l10n) => this == t5577
      ? l10n.keyDictsPasswordBytes(keyChars ~/ 2)
      : l10n.keyDictsKeyBytes(keyChars ~/ 2);

  String get iconAsset => switch (band) {
    KeyDictBand.nfc => 'assets/ic/fileformat/nfc.svg',
    KeyDictBand.rfid => 'assets/ic/fileformat/rfid.svg',
  };

  /// The Archive's colours for the two file kinds.
  Color get iconColor => switch (band) {
    KeyDictBand.nfc => ArchiveCategoryColor.nfc.color,
    KeyDictBand.rfid => ArchiveCategoryColor.rfid.color,
  };
}
