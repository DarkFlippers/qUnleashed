/// The Sub-GHz protocols whose saved file changes with every send: the
/// firmware moves the rolling counter and writes it back to the file.
///
/// Mirrors the protocols of `SubGhzProtocolTypeDynamic` in the firmware's
/// `lib/subghz/protocols/`, by the name a file's `Protocol:` gives, without
/// the ones in [_receiveOnly]. `subghz_txrx_tx_stop` is what saves them. Nero
/// Radio is not here: two of its formats roll, but the firmware registers it as
/// static and does not save them.
const _rollingCode = {
  'Alutech AT-4N',
  'BelKorn',
  'Beninca ARC',
  'CAME Atomo',
  'Ditec GOL4',
  'Faac SLH',
  'HCS362',
  'Hay21',
  'Jarolift',
  'KeeLoq',
  'KingGates Stylo4k',
  'Nice FloR-S',
  'PPA',
  'Phoenix_V2',
  'Prastel',
  'Security+ 1.0',
  'Security+ 2.0',
  'Somfy Keytis',
  'Somfy Telis',
};

/// The protocols the firmware saves and has no encoder for.
const _receiveOnly = {'iDo 117/111'};

bool isRollingCode(String protocol) => _rollingCode.contains(protocol);

bool isReceiveOnly(String? protocol) => _receiveOnly.contains(protocol);
