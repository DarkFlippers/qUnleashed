import 'package:flutter/foundation.dart';

import 'update_state.dart';

/// A Flipper as an install knows it: the id of the connection it is on, and
/// the uid of its chip once it has said it.
///
/// The id is there from the start, but it names the connection: one Flipper
/// has a different one over Bluetooth than on a cable, and on Android every
/// Flipper on a cable has the same one. The uid is the Flipper's own, and
/// comes with the device info. So the uids decide when both are known, and
/// the ids otherwise. #747.
typedef FlipperRef = ({String? deviceId, String? uid});

bool _sameFlipper(FlipperRef a, FlipperRef b) => a.uid != null && b.uid != null
    ? a.uid == b.uid
    : a.deviceId != null && a.deviceId == b.deviceId;

typedef _Held = ({FlipperRef flipper, String entry, UpdateState state});

/// Which Flipper each firmware update belongs to, and how far it has got.
///
/// An update outlives the screen that started it. The flash is bound to the
/// session it began on and carries on there whatever the user does next, so the
/// one thing a device switch may not do is lose track of it: holding the
/// progress in the button's own state meant that switching away threw it out,
/// and coming back showed a Flipper with no update running, offering to start
/// one - over a firmware that was already half written.
///
/// Held by the Flipper and by the firmware entry that started the update, so
/// what shows the progress is the button that would have started it - over
/// either of the Flipper's connections. The buttons of the other firmwares ask
/// [isInstallingOther], because one Flipper takes one install at a time: the
/// first of two to finish restarts it under the other.
///
/// A download that failed is held here too, until the next update on that
/// device: see `_onState` in the button.
///
/// Nothing is held until a Flipper has been connected since launch, because the
/// client has no id before that. After it, a Flipper in DFU is held under the
/// id of the last one connected.
class FirmwareUpdateTracker extends ChangeNotifier {
  FirmwareUpdateTracker._();

  static final FirmwareUpdateTracker instance = FirmwareUpdateTracker._();

  final List<_Held> _held = [];

  /// The install [flipper] is in, or was in last.
  ///
  /// One that is only waiting for the Flipper to come back is held for the
  /// connection it waits on, and not for the other one: the wait for a cable
  /// has no deadline (`LinkService.awaitUsbReturn`), and a Flipper that came
  /// back over Bluetooth without being recognised has to be free to take
  /// another. So does one that
  /// is [inDfu]: the firmware's own updater does not go there, so that install
  /// is over, and the Flipper needs a repair.
  _Held? _on(FlipperRef flipper, {required bool inDfu}) {
    for (final held in _held.reversed) {
      if (!_sameFlipper(held.flipper, flipper)) continue;
      final here = held.flipper.deviceId == flipper.deviceId;
      final counts = switch (held.state) {
        UpdateInstalling() => here && !inDfu,
        UpdateWaitingForReconnect() => here,
        _ => true,
      };
      if (counts) return held;
    }
    return null;
  }

  UpdateState? stateFor(
    FlipperRef flipper,
    String entry, {
    bool inDfu = false,
  }) {
    final held = _on(flipper, inDfu: inDfu);
    return held?.entry == entry ? held?.state : null;
  }

  /// Whether a firmware other than [entry] is being installed on [flipper].
  bool isInstallingOther(
    FlipperRef flipper,
    String entry, {
    bool inDfu = false,
  }) {
    final held = _on(flipper, inDfu: inDfu);
    return held != null && held.entry != entry && held.state.isRunning;
  }

  /// Holds [state] for [flipper], in place of what was held for it.
  void publish(FlipperRef flipper, String entry, UpdateState state) {
    if (flipper.deviceId == null) return;
    _held
      ..removeWhere((held) => _sameFlipper(held.flipper, flipper))
      ..add((flipper: flipper, entry: entry, state: state));
    notifyListeners();
  }

  /// Lets go of the install that [flipper] is in over this connection. One it
  /// has started over the other since is not this one's to end.
  void clear(FlipperRef flipper) {
    final before = _held.length;
    _held.removeWhere(
      (held) =>
          held.flipper.deviceId == flipper.deviceId &&
          _sameFlipper(held.flipper, flipper),
    );
    if (_held.length != before) notifyListeners();
  }
}
