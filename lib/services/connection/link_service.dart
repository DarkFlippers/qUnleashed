import 'dart:async';

import 'package:flipperlib/flipperlib.dart' hide DateTime;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show MethodCall, MethodChannel;

import '../flipper_activity.dart';
import '../guarded.dart';
import '../logging.dart';
import '../same_flipper.dart';
import '../telemetry/traced.dart';
import 'connect_report.dart';
import 'device_settings.dart';
import 'known_devices.dart';

enum LinkSession { none, connecting, connected, active }

/// Where `MainActivity` reports a cable Android handed the app, as method
/// `attached` with the device node. See [LinkService.usbHandedOver].
const usbHandOverChannel = MethodChannel('qunleashed/usb');

/// Routes [usbHandOverChannel] to [links]. Harmless off Android, where
/// nothing sends on it.
void listenForUsbHandOver(LinkService links) {
  usbHandOverChannel.setMethodCallHandler((call) async {
    if (call case MethodCall(method: 'attached', :final String arguments)) {
      links.usbHandedOver(arguments);
    }
  });
}

enum LinkActivity {
  idle,
  connecting,

  /// The remembered Flipper is out of range, and the app is waiting for it
  /// to come back (#529). Not busy: the radio is not held, so a tap still
  /// dials it by hand, and that calls the wait off.
  waiting,

  /// [waiting], with the adapter off or not allowed to this app. The row
  /// says so rather than only that it waits - #526 made a dial in that state
  /// ask for Bluetooth, and a wait that hid it would undo that - and the wait
  /// goes on, listening again once the adapter is on.
  waitingForBluetooth,
}

/// One row of the connection list: a Flipper the app can reach right now or
/// remembers, with everything the row shows folded in.
class LinkEntry {
  const LinkEntry({
    required this.id,
    required this.link,
    required this.name,
    required this.address,
    required this.session,
    required this.heard,
    required this.activity,
    this.device,
    this.known,
  });

  final String id;
  final FlipperLink link;
  final String name;

  /// Where the device is, in the terms of its own transport: the Bluetooth
  /// address, or the serial port the cable shows up as.
  final String address;
  final FlipperDevice? device;
  final KnownDevice? known;
  final LinkSession session;
  final bool heard;
  final LinkActivity activity;

  bool get isUsb => link == FlipperLink.usb;
  bool get isBle => link == FlipperLink.ble;
  bool get held => session != LinkSession.none;
  bool get busy =>
      activity == LinkActivity.connecting || session == LinkSession.connecting;

  /// Never beside [busy]: a session flipperlib is already connecting is
  /// what the row is about, even in the moment before the wait is stopped.
  bool get waiting =>
      !busy &&
      (activity == LinkActivity.waiting ||
          activity == LinkActivity.waitingForBluetooth);

  String get key => '${link.name}:$id';
}

/// An auto-connect that failed and has not been answered since.
///
/// Auto-connect runs off a debounced timer with no gesture behind it, so
/// there is nothing to hang a dialog on - and popping one for a cable event
/// would be wrong even if there were. The condition also outlives the
/// attempt: the port stays in `_UsbCable.autoTried` until something changes,
/// and the Flipper that just failed is not dialled again before that, except
/// a few times while an install waits for it ([LinkService.usbReturnRetries]).
/// From the user's side the cable does nothing, forever, with no explanation.
///
/// So the failure is kept rather than only logged, and the device page shows
/// it until it stops being true. #120.
class AutoConnectFailure {
  const AutoConnectFailure({
    required this.key,
    required this.name,
    required this.error,
  });

  /// The `link:id` of the Flipper that was being dialled.
  final String key;

  /// What to call it in the hint.
  final String name;

  /// The thrown object, for [FlipperConnectErrorKind] and for the log.
  final Object error;

  bool get isBle => key.startsWith('ble:');
}

/// Owns every link decision the app makes on its own: which USB Flippers are
/// plugged in, which remembered BLE ones were actually heard, and when to
/// connect without being asked.
///
/// USB presence is event-driven: the OS reports attach and detach, and each
/// report re-enumerates the ports. BLE presence is evidence only: a device
/// starts offline and is shown online once the radio has heard it, through a
/// search or a live link. It is never scanned for on its own: the remembered
/// Flipper is waited for by its address (`LinkService._armWait`), and
/// dialled when the wait answers.
/// What is known about one USB cable, and when each answer stops being true.
///
/// The three per-cable questions `LinkService` used to keep as three sets
/// keyed by the same USB device id. They are here as named members with their
/// lifetimes as methods, because reading the wrong one is what shipped #460
/// and #461 and a set named for one question cannot refuse the other. #469.
///
/// Two things deliberately not here. `_userDisconnectedKey` is one slot shared
/// with BLE, so absorbing it would change behaviour - a second cable the user
/// disconnected is forgotten the moment they disconnect another, and whether
/// that is intended is a question of its own rather than part of a refactor.
/// `_CliHold.tried` stays on the hold, which is where #461 put it: it is
/// hold-scoped, not cable-scoped, and a new hold is meant to have tried
/// nothing.
class _UsbCable {
  /// The app is meant to be holding this link.
  ///
  /// Connecting to the cable is that statement, and it outlives the link: a
  /// Flipper that rebooted into the updater or had its cable knocked out is
  /// taken back when it returns, because nobody asked for it to go. Only the
  /// user letting it go clears it, so it survives absence - [forgetAbsentPorts]
  /// leaves it alone.
  ///
  /// Whether `autoConnectUsb` gets a say in the take-back depends on
  /// [appFormed], not on this.
  bool held = false;

  /// This hold is one the app dialled on its own, until somebody asks for it.
  ///
  /// [held] means *the app is meant to be holding this link*, and the hold
  /// tier honours it ahead of `autoConnectUsb`: a link the user asked for is
  /// not something a setting they flipped afterwards takes back. Since #458
  /// turned that setting on by default the app's own dial became the main
  /// thing setting this, so a cable dialled at launch kept being taken back
  /// after the user turned the setting off - with `trigger: 'holding this
  /// one'`, on behalf of nobody. #460.
  ///
  /// So the hold stays one tier and this records who formed it. One place
  /// sets it - the dial in `_reconcileOnce` that takes a cable nobody asked
  /// about - and three clear it again, each because the answer has stopped
  /// being true rather than as a courtesy:
  ///
  /// - `connect` and `connectDevice`, the two by-hand paths. Pressing either
  ///   is the statement the hold tier exists for, whoever dialled first.
  /// - `awaitUsbReturn`, the install path, and the reason this is an
  ///   endorsement rather than a condition on the setting. The hold has to
  ///   survive a reboot into the updater and that wait has no deadline, so an
  ///   app-formed hold standing down on the return would hang the install for
  ///   good.
  /// - `disconnectDevice`, which is not an endorsement at all: it lets the
  ///   hold go and the origin goes with it, so nothing stale is left to answer
  ///   for a link formed later by some path that sets neither.
  ///
  /// `_restoreCli` forms a link too and deliberately sets nothing. A user with
  /// a terminal open on a Flipper has asked for that link about as plainly as
  /// this app can be asked, so the hold a restore leaves behind is a
  /// user-formed one. Taking a hold back is not a write either: the app is
  /// acting on a statement that is already there, and recording it would turn
  /// every user-formed hold into an app-formed one the first time a cable was
  /// knocked out.
  ///
  /// Reachable with [held] false, which is why this is a field here rather
  /// than a map keyed on holds: the origin is set before the dial, and a dial
  /// that failed leaves it behind with no hold at all.
  bool appFormed = false;

  /// The ports of this cable auto-connect has dialled since they appeared.
  ///
  /// Unlike [held] and [appFormed] it does not survive absence, and that is the
  /// whole of what makes the next appearance a fresh question rather than one
  /// already answered.
  ///
  /// Ports and not one flag for the cable, although [held] and [appFormed] are
  /// per cable. Those two are statements about the Flipper; this is an attempt
  /// against a port, and a Flipper that re-enumerates has a port nobody has
  /// tried yet. As a flag it answered "already dialled" for the new port and
  /// the take-back never happened - which is the hang #465 is about, rebuilt
  /// out of its own fix. #465.
  ///
  /// [LinkService._askAgain] is the other thing that removes a port, for the
  /// events that make a cable a fresh question while it stays in: they are its
  /// callers.
  final Set<String> autoTried = {};

  /// The ports this cable has been seen on, of those still present.
  ///
  /// A desktop USB id *is* the port - `DesktopUsbDiscoveredDevice.id` returns
  /// `portName` - so one Flipper is several ids over its life: it reboots into
  /// the updater and comes back as a different `COM` number. The record is
  /// keyed by [LinkService._cableKey] so that it stays one record, and this is
  /// what lets a question asked about a port still find it. #465.
  ///
  /// Pruned to what is present, in the same pass that calls [forgetAbsentPorts],
  /// because the only thing that asks is `disconnectDevice` - and it is asked
  /// about a link that is up.
  final Set<String> ports = {};

  /// The user put away the offer to switch to this cable
  /// ([LinkService.usbOffer]). True until the cable is unplugged: the next
  /// time it is plugged in is a new question.
  bool offerDismissed = false;

  /// Nothing left to say about this cable, so the entry can go.
  ///
  /// Read by [LinkService._forgetAbsent] after [forgetAbsentPorts], so that
  /// the map does not keep an entry for every cable ever plugged into the
  /// machine while the two answers that outlive absence still do.
  bool get isSpent => !held && !appFormed && ports.isEmpty && autoTried.isEmpty;

  /// Claims the one automatic dial [port] gets this appearance, or says it is
  /// taken.
  ///
  /// One call because the caller is a `continue` in a loop: as a separate
  /// check and record it is two statements that have to agree, which is the
  /// shape the set's `add` return value was keeping honest.
  bool claimAutoDial(String port) => autoTried.add(port);

  /// The ports of this cable that are no longer there.
  ///
  /// [autoTried] and [offerDismissed] are the answers that stop being true, and
  /// a port going away is what makes its next appearance a fresh question.
  /// [held] and [appFormed] surviving this is the point of both of them - they
  /// are about the Flipper, not about where it is plugged in.
  void forgetAbsentPorts(Set<String> present) {
    ports.removeWhere((port) => !present.contains(port));
    autoTried.removeWhere((port) => !present.contains(port));
    if (ports.isEmpty) offerDismissed = false;
  }
}

class LinkService extends ChangeNotifier {
  LinkService._();

  static final LinkService instance = LinkService._();

  /// A service of its own, already started on [client].
  ///
  /// [instance] stays the one the app uses - ADR 0002 leaves the existing
  /// singletons alone. This exists because [entries] is the list a user picks
  /// a Flipper from and could not be exercised at all: the constructor is
  /// private, and [start] is one-shot, so a second case would have inherited
  /// the first one's client and its sessions.
  @visibleForTesting
  factory LinkService.forTest(FlipperClient client) =>
      LinkService._()..start(client);

  /// How long a scheduled reconcile waits after the last request for one.
  /// Each request restarts the wait, so a burst of cable, session and settings
  /// events is answered by one reconcile, this long after the last of them. A
  /// Bluetooth wait that finds its Flipper runs the reconcile at once, without
  /// this.
  ///
  /// Visible so the tests that wait it out are written in terms of it:
  /// `settle()` in `test/link_fixture.dart` waits this plus a margin, longer
  /// when a pass starts late, and assumes this stays longer than that margin
  /// plus one of its polls.
  @visibleForTesting
  static const Duration usbDebounce = Duration(milliseconds: 250);

  FlipperClient? _client;
  final KnownDevicesStore _known = KnownDevicesStore.instance;
  final DeviceSettings _settings = DeviceSettings.instance;

  bool _suspended = false;
  List<FlipperDevice> _usbPresent = const [];
  final Set<String> _heardBle = {};

  /// The dials in flight, by row key. Only dials: a row's wait is read off
  /// [_bleWait] instead, in [_activityOf].
  final Map<String, LinkActivity> _activity = {};

  /// The Bluetooth links that were up at the last sessions event, so that
  /// `_onSessions` can tell one that has just come up. Seeded in [start] from
  /// whatever the client already holds.
  ///
  /// Up means `connected`, and stays true while a link that was up reconnects.
  /// Not every `connecting` session: flipperlib emits a new one as `connecting`
  /// before it is `connected`, so a set that counted those already held the id
  /// when the link came up, and the device was never remembered - which left
  /// the Bluetooth auto-connect with no target, or a stale one. But a
  /// reconnect is `connected`, `connecting`, `connected` again, and it is not
  /// a link coming up: counted out in the middle, every dropped link was
  /// remembered again, which rewrites the preferences file each time and moves
  /// the Flipper that dropped ahead of the other one as the next launch's
  /// target.
  Set<String> _bleUpIds = {};

  /// What the service knows about each USB cable, keyed by its device id.
  ///
  /// Three questions that were three sets of the same key type, each with its
  /// own rule for when an entry stops being true and each rule written only in
  /// a paragraph of doc. Both of the previous batch's bugs were one of those
  /// sets answering a question it was not asked - #461 read *auto-connect has
  /// dialled this cable* as *the restore has tried it*, #460 read *the app is
  /// meant to be holding this link* as *the user asked for this link* - so the
  /// rules live on [_UsbCable] as named members and the prune is one pass.
  /// #469.
  ///
  /// Read through [_isHeld] and [_isAppFormed], which answer for a cable
  /// nothing has been said about yet without putting an entry in the map;
  /// [_cable] is the one that creates. An entry that has nothing left to say
  /// is dropped by [_forgetAbsent], so this holds one entry per
  /// cable with a live hold or a live origin plus the ones present right now.
  final Map<String, _UsbCable> _usbCables = {};

  /// How [device] is keyed in [_usbCables]: what makes two sightings the same
  /// cable.
  ///
  /// The serial when the cable reported a usable one, and the port otherwise.
  /// The serial is what survives a re-enumeration and the port is not, so
  /// keying on the port made one Flipper several records - which is #465, and
  /// keying on the port *as well* made it several records that answered for
  /// each other.
  ///
  /// It also decides when it says **no**. A port the Flipper vacated can be
  /// handed straight to the next one plugged in - on Linux `/dev/ttyACM<n>`
  /// takes the lowest free index, so it usually is - and two cables that both
  /// report a serial are the same cable only if the serials agree. Widening on
  /// the serial while still matching on the port is what let an install's wait
  /// end on a different Flipper, and `installer.dart` reports `UpdateDone` the
  /// line after.
  ///
  /// Prefixed, so that a serial can never be mistaken for a port name.
  ///
  /// A cable with no usable serial keeps exactly the behaviour it had: matched
  /// by port, and a re-enumeration loses it. `''` counts as none - Windows
  /// reports that from `getParentSerialNumber`'s own fallback when its parent
  /// walk finds nothing, and `ports_linux.dart` passes an empty sysfs read
  /// through - and so does Android, which needs none because its id is
  /// `vid:pid` and does not change across a reboot. One cable that reports a
  /// serial on one enumeration and `''` on the next is two records, which
  /// loses the hold rather than attaching it to the wrong device: the failure
  /// this is allowed to have.
  static String _cableKey(FlipperDevice device) {
    final serial = device.serialNumber;
    return (serial != null && serial.isNotEmpty)
        ? 'serial:$serial'
        : 'port:${device.id}';
  }

  /// The record for [device], created if this is the first thing to say about
  /// it.
  _UsbCable _cable(FlipperDevice device) =>
      _usbCables.putIfAbsent(_cableKey(device), _UsbCable.new)
        ..ports.add(device.id);

  /// What is known about [device] without inventing an entry.
  _UsbCable? _cableOf(FlipperDevice device) => _usbCables[_cableKey(device)];

  /// The cable holding the port [id].
  ///
  /// A scan, over one entry per cable present plus those with a live hold.
  _UsbCable? _cableOnPort(String id) =>
      _usbCables.values.where((cable) => cable.ports.contains(id)).firstOrNull;

  /// The cable [device] is, or the one holding port [id] when there is no
  /// device to go on.
  ///
  /// `LinkEntry.device` and `disconnectDevice`'s argument are both nullable - a
  /// remembered device the picker lists has no session behind it - and the id
  /// is the one thing those callers always have. The device is preferred
  /// because it carries the serial, which is the identity; the port is how the
  /// record is found without one.
  _UsbCable? _cableFor(String id, FlipperDevice? device) =>
      device != null ? _cableOf(device) : _cableOnPort(id);

  /// Whether the app is meant to be holding the USB link to [device].
  bool _isHeld(FlipperDevice device) => _cableOf(device)?.held ?? false;

  /// Whether the hold on [device] is one the app formed by itself.
  bool _isAppFormed(FlipperDevice device) =>
      _cableOf(device)?.appFormed ?? false;

  String? _userDisconnectedKey;

  // Keys whose connect was called off while it was in flight: by the user's
  // Disconnect, or by [_yieldToCable] for the remembered dial. The platform
  // reports an aborted connect as a failure like any other, and a cancel that
  // answered with "connection failed" would read as the app refusing to do
  // what it was just told to stop doing - or, for the yield, blame a Flipper
  // nobody failed to reach.
  final Set<String> _cancelled = {};

  /// The wait for the remembered Flipper while one runs. See [_armWait].
  FlipperBleWait? _bleWait;

  /// The remembered Flipper the wait found, until the reconcile dials it.
  /// Cleared by anything that stops the wait ([_stopWaiting]): found means
  /// nothing has stood the Bluetooth tier down since, and a found Flipper
  /// left over from before a suspend would be dialled hours later without
  /// being seen.
  String? _bleFound;

  /// Set by a Disconnect the user pressed - on any link, and "Stop waiting" is
  /// one - and cleared by a connect they ask for. Any link and not only the
  /// remembered one, because the Flipper on a cable they just let go of is
  /// often the same Flipper, and the wait would take it straight back.
  bool _waitStopped = false;

  /// Dials in a row that the wait found the Flipper for and that then failed.
  /// A found Flipper is in range, so a failure here is most often a bond or a
  /// firmware that refuses, and each attempt can raise the PIN prompt again:
  /// after [_maxRefusedDials] the app stops waiting until the user connects
  /// by hand. A Flipper at the edge of range counts too, on purpose - telling
  /// it apart by the error would let one that answers the probe and fails
  /// every dial loop, and a tap retries it.
  int _refusedDials = 0;
  static const int _maxRefusedDials = 3;

  /// Whether the last wait ended by itself, without the Flipper, and nothing
  /// has connected or waited since. [awaited] would otherwise promise what
  /// nobody is doing.
  bool _waitEnded = false;

  /// The remembered Flipper whose Bluetooth dial is in flight, while it is and
  /// no cable has called it off. [_yieldToCable] is the one thing that reads
  /// it.
  String? _rememberedDial;
  AutoConnectFailure? _autoFailure;
  _CliHold? _cliHold;
  Timer? _usbTimer;
  bool _reconciling = false;
  bool _reconcileAgain = false;

  /// How many reconcile passes have started: run, or put off because one was
  /// already running - which is a pass too, since it is what decides to yield
  /// a Bluetooth dial to a cable. Read by `settle()` in
  /// `test/link_fixture.dart`, which says why. #676.
  @visibleForTesting
  int get passes => _passes;
  int _passes = 0;

  final StreamController<FlipperDevice> _releasedCtrl =
      StreamController<FlipperDevice>.broadcast();
  StreamSubscription<void>? _usbSub;
  StreamSubscription<List<FlipperSessionInfo>>? _sessionsSub;
  StreamSubscription<FlipperConnectionState>? _connectionSub;
  StreamSubscription<FlipperDevice>? _heardSub;

  FlipperClient get _c => _client ?? FlipperOneClient().get();

  /// Fires when the user closed the active link and no other session took
  /// its place: the device page has nothing left to describe.
  Stream<FlipperDevice> get activeReleased => _releasedCtrl.stream;

  bool get scanning => _c.isScanning;

  /// The remembered Flipper that Bluetooth is there to take back, or null
  /// while something stands that off. What [_reconcileOnce] waits for.
  KnownDevice? get _remembered =>
      _suspended ||
          !_settings.autoConnectBle ||
          _waitStopped ||
          _refusedDials >= _maxRefusedDials
      ? null
      : _known.lastDevice;

  /// Whether this service connects [device] by itself once it comes in range,
  /// and has not stopped trying.
  ///
  /// About the time with no link: it does not ask whether there is one. And
  /// for the whole of that time, where [LinkEntry.waiting] has gaps - before
  /// the wait starts, while the Flipper it found is dialled, and until the
  /// next one starts when that dial fails. `BleForegroundService` keeps the
  /// app running on this, and a no in one of those gaps would stop it for
  /// good.
  bool awaits(FlipperDevice device) =>
      _client != null && !_waitEnded && (_remembered?.matches(device) ?? false);

  /// Whether the wait is on for a Flipper that cannot be heard now, because
  /// Bluetooth is off or this app may not use it.
  bool get waitsForBluetooth => _bleWait?.radioOn.value == false;

  /// Whether the last Disconnect the user pressed was for [device], and they
  /// have not asked for it since.
  bool letGoByUser(FlipperDevice device) =>
      _userDisconnectedKey == '${device.link.name}:${device.id}';

  /// The last auto-connect that failed, while that is still the situation.
  ///
  /// Cleared when the same Flipper comes up, when it goes away, when the user
  /// dials it by hand - the picker reports its own outcome then - and by
  /// [dismissAutoConnectFailure]. Nothing else expires it, because nothing
  /// else changes the answer: see [AutoConnectFailure].
  AutoConnectFailure? get autoConnectFailure => _autoFailure;

  /// Puts the hint away. The condition may well still hold; the user has read
  /// it. A cable is not dialled again until something changes it, or a few
  /// times more while an install waits for it ([usbReturnRetries]), and the
  /// remembered Flipper is tried no more than [_maxRefusedDials] times in a
  /// row, so the hint is not raised again behind their back for long.
  void dismissAutoConnectFailure() {
    if (_autoFailure == null) return;
    _autoFailure = null;
    notifyListeners();
  }

  /// Remembers one failed auto-dial for the device page's hint, and reports it
  /// - ADR 0013 §2. Both auto-dials run in [_autoDial], which calls this.
  ///
  /// Not for a CLI restore, which is only reported ([_reportAutoFailure]): the
  /// page that holds the CLI says so itself, and the hint would call a terminal
  /// an auto-connect and replace one the user has not read. #467.
  ///
  /// The hint also goes up for a remembered dial the user called off, which is
  /// wrong. Fixing it needs that dial to set an activity as [_open] does, and
  /// that moves `LinkEntry.busy` on a connect path.
  void _recordAutoFailure(
    String key,
    String name,
    Object error,
    StackTrace stack,
  ) {
    _autoFailure = AutoConnectFailure(key: key, name: name, error: error);
    _reportAutoFailure(key, error, stack);
    notifyListeners();
  }

  /// Reports one failed attempt of the app's own: an auto-dial, or the CLI
  /// restore.
  ///
  /// **A cancel is not reported.** [connect] and [_open] never get this far:
  /// they set an activity, so `disconnectDevice` puts the key in [_cancelled]
  /// and they swallow the abort at [_cancelledAndSaidSo]. The remembered-BLE
  /// dial sets no activity, so a Disconnect cannot put it in [_cancelled], and
  /// a dial the user called off reaches [_autoDial]'s catch carrying
  /// flipperlib's own `BLE connect aborted`, a string no needle matches, which
  /// over BLE is an issue. One user cancelling the remembered dial would have
  /// filed one, in the list §2 keeps for strings the classifier can learn
  /// from. (One [_yieldToCable] called off is in [_cancelled] and is swallowed
  /// inside the dial, so it never gets here.) [_restoreCli] had the same hole
  /// from the other side: it *does* set an activity, and its catch does not
  /// consult it.
  ///
  /// [_userDisconnectedKey] and not [_cancelled], because
  /// `disconnectDevice` sets it unconditionally - so one condition covers all
  /// three paths. It is also what [_reconcileOnce] refuses to dial a cable
  /// again on; the Bluetooth tier stops on [_waitStopped], which the same
  /// Disconnect sets.
  void _reportAutoFailure(String key, Object error, StackTrace stack) {
    if (_userDisconnectedKey == key) return;
    reportConnectFailure(
      error,
      stack,
      attempt: ConnectAttempt.auto,
      isBle: key.startsWith('ble:'),
    );
  }

  void _clearAutoFailure(String key) {
    if (_autoFailure?.key != key) return;
    _autoFailure = null;
    notifyListeners();
  }

  /// Whether anything may connect on its own right now.
  bool get suspended => _suspended;

  /// Set while a DFU repair holds the USB port, and while the app is shutting
  /// down; nothing connects on its own until it is released.
  set suspended(bool value) {
    if (_suspended == value) return;
    _suspended = value;
    if (value) {
      _stopWaiting();
    } else {
      _scheduleReconcile();
    }
  }

  void start(FlipperClient client) {
    if (_client != null) return;
    _client = client;
    _bleUpIds = _bleUp(client.sessions, const {});
    _usbSub = client.usbEvents.listen((_) => _scheduleReconcile());
    _sessionsSub = client.sessionsStream.listen(_onSessions);
    _connectionSub = client.connectionStream.listen(_onConnection);
    _heardSub = client.bleHeard.listen(_onHeard);
    _known.addListener(notifyListeners);
    _settings.addListener(_scheduleReconcile);
    // [usbOffer] waits for the work there.
    client.activity.addListener(notifyListeners);
    unawaited(guarded('[Link] load device settings', _settings.load));
    unawaited(
      guarded(
        '[Link] load known devices',
        () => _known.load().whenComplete(_scheduleReconcile),
      ),
    );
  }

  // ── Rows ─────────────────────────────────────────────────────────────────

  List<LinkEntry> get entries {
    final sessions = {
      for (final s in _c.sessions) '${s.device.link.name}:${s.device.id}': s,
    };
    final usb = <LinkEntry>[];
    final seenUsb = <String>{};
    for (final device in _usbPresent) {
      seenUsb.add(device.id);
      usb.add(_usbEntry(device, sessions['usb:${device.id}']));
    }
    for (final s in sessions.values) {
      if (!s.device.isUsb || seenUsb.contains(s.device.id)) continue;
      usb.add(_usbEntry(s.device, s));
    }
    usb.sort((a, b) => a.name.compareTo(b.name));

    final ble = <LinkEntry>[
      for (final known in _known.devices)
        _bleEntry(known, sessions['ble:${known.id}']),
    ];
    return [...usb, ...ble];
  }

  LinkEntry _usbEntry(FlipperDevice device, FlipperSessionInfo? session) {
    final key = 'usb:${device.id}';
    return LinkEntry(
      id: device.id,
      link: FlipperLink.usb,
      name: _c.getNameOf(device) ?? device.name,
      address: _usbAddress(device),
      device: device,
      session: _sessionOf(session),
      heard: true,
      activity: _activityOf(key),
    );
  }

  // The port the cable came up as: the COM port or tty path on a desktop, the
  // device node on Android. The plain id is neither on Android, where it is
  // the vendor and product pair.
  static String _usbAddress(FlipperDevice device) {
    final source = device.source;
    if (source is DesktopUsbDiscoveredDevice) return source.portName;
    if (source is AndroidUsbDiscoveredDevice) {
      return source.usbDevice.deviceName;
    }
    return device.id;
  }

  LinkEntry _bleEntry(KnownDevice known, FlipperSessionInfo? session) {
    final key = 'ble:${known.id}';
    final state = _sessionOf(session);
    return LinkEntry(
      id: known.id,
      link: FlipperLink.ble,
      name: known.name,
      address: known.id,
      device: session?.device,
      known: known,
      session: state,
      heard: state != LinkSession.none || _heardBle.contains(known.id),
      activity: _activityOf(key),
    );
  }

  /// The cable that the Flipper in front is plugged in with too, while the app
  /// talks to it over Bluetooth. Null for a cable of another Flipper, and for
  /// one whose name cannot be read ([isSameFlipperByName]). #769.
  LinkEntry? get cableBesideBluetooth {
    final rows = entries;
    final front = rows
        .where((row) => row.isBle && row.session == LinkSession.active)
        .firstOrNull;
    if (front == null) return null;
    return rows.where((row) {
      final device = row.device;
      return row.isUsb &&
          device != null &&
          isSameFlipperByName(device, front.name);
    }).firstOrNull;
  }

  /// The cable to offer in place of Bluetooth on the device page, or null.
  ///
  /// Offered and not taken: the cable may be in only to charge, and going over
  /// to it stops a running emulation. #769.
  ///
  /// Not one that is connected already, which the user left for Bluetooth; nor
  /// one they disconnected or put the offer away for; nor one the app could
  /// not open, while the page says so ([autoConnectFailure]). Not while a lost
  /// terminal waits to come back, nor while the app is busy with a Flipper:
  /// that work stays on the link it started on, so the switch would not make
  /// it faster.
  LinkEntry? get usbOffer {
    final cable = cableBesideBluetooth;
    final device = cable?.device;
    if (cable == null || device == null || cable.held || cable.busy) {
      return null;
    }
    if (_userDisconnectedKey == cable.key ||
        (_cableOf(device)?.offerDismissed ?? false) ||
        _autoFailure?.key == cable.key ||
        _cliDown != null ||
        _c.activity.running.isNotEmpty) {
      return null;
    }
    return cable;
  }

  /// Puts [usbOffer] away until its cable is plugged in again.
  void dismissUsbOffer() {
    final device = cableBesideBluetooth?.device;
    if (device == null) return;
    _cable(device).offerDismissed = true;
    notifyListeners();
  }

  static LinkSession _sessionOf(FlipperSessionInfo? session) {
    if (session == null) return LinkSession.none;
    if (session.connecting) return LinkSession.connecting;
    if (!session.connected) return LinkSession.none;
    return session.active ? LinkSession.active : LinkSession.connected;
  }

  // ── Actions ──────────────────────────────────────────────────────────────

  /// Opens or activates the link of [entry]. Throws when it failed.
  ///
  /// A remembered BLE device is dialled straight by its address: the platform
  /// resolves it without discovery, so asking first whether it is in range
  /// would only delay the connect that answers the same question.
  ///
  /// Timed as one operation — ADR 0013 §2 names connect first, because "it
  /// took ages to connect" is the bug report this app gets most and nothing
  /// until now could say over which transport or how long. The transport is
  /// attached because it is the one fact that splits the answer; the device id
  /// is not, and a name least of all.
  ///
  /// [traced] goes **after** the early return. A caller that asks twice while
  /// the first attempt is running is not a second connect, and recording it as
  /// a nil-duration one would put a cloud of empty operations around every
  /// real one.
  Future<void> connect(LinkEntry entry) async {
    if (entry.busy || entry.session == LinkSession.active) return;
    await _byHand(entry.key, () => _connect(entry));
  }

  Future<void> _connect(LinkEntry entry) {
    return traced('device.connect', (trace) async {
      trace.note('link', entry.link.name);
      trace.note('held', entry.held);
      if (entry.isUsb) _usbLinkAskedFor(entry.id, entry.device);
      if (entry.held) {
        await _c.activateById(entry.id, link: entry.link);
        return;
      }
      if (entry.isUsb) {
        final device = entry.device;
        if (device == null) return;
        await _open(device, entry.key, trace: trace);
        return;
      }
      _setActivity(entry.key, LinkActivity.connecting);
      try {
        await _c.connectBleAddress(entry.id, name: entry.name);
        await _c.switchToRpcMode();
      } catch (e) {
        if (_cancelledAndSaidSo(entry.key, trace)) return;
        if (classifyConnectError(e) ==
            FlipperConnectErrorKind.deviceUnreachable) {
          _heardBle.remove(entry.id);
        }
        rethrow;
      } finally {
        _cancelled.remove(entry.key);
        _setActivity(entry.key, LinkActivity.idle);
      }
    });
  }

  /// Connects to a device the search found. Throws on failure.
  ///
  /// Timed like [connect], and separately: reaching a device the search just
  /// found is a different thing from dialling a remembered one, and lumping
  /// them under one name would hide which of the two is slow.
  Future<void> connectDevice(FlipperDevice device) async {
    final key = '${device.link.name}:${device.id}';
    await _byHand(
      key,
      () => traced('device.connect.discovered', (trace) async {
        trace.note('link', device.link.name);
        if (device.isUsb) _usbLinkAskedFor(device.id, device);
        await _open(device, key, trace: trace);
        if (device.isBle) _heardBle.add(device.id);
        notifyListeners();
      }),
    );
  }

  /// Whether [key] was cancelled, and if so says so on [trace].
  ///
  /// The swallow itself is right - a Disconnect pressed mid-dial is not a
  /// fault, and nor is a dial a cable called off - and that is what made it a
  /// lie once the dial was traced: the body returned normally, so the span
  /// read `ok` and carried the whole duration of an attempt the user gave up
  /// on. Attempts are given up on *because* they
  /// are hanging, so every one of them landed in the tail of the distribution
  /// the operation exists to measure.
  ///
  /// One method for the three places that swallow a cancel, so the word a
  /// dashboard filters on is written once.
  bool _cancelledAndSaidSo(String key, TraceScope trace) {
    if (!_cancelled.contains(key)) return false;
    trace.cancelled();
    return true;
  }

  /// [trace] is the caller's span: all three callers run inside one, and this
  /// is where a cancel is known.
  Future<void> _open(
    FlipperDevice device,
    String key, {
    required TraceScope trace,
  }) async {
    // This dial takes the place of the one waiting to be made, which would
    // otherwise come on top of its answer.
    if (device.isUsb) _usbReturnOf(device)?.retry?.cancel();
    _setActivity(key, LinkActivity.connecting);
    try {
      await _c.connect(device);
      await _c.switchToRpcMode();
    } catch (e) {
      if (_cancelledAndSaidSo(key, trace)) return;
      if (device.isUsb) _retryUsbReturn(device, e);
      rethrow;
    } finally {
      _cancelled.remove(key);
      _setActivity(key, LinkActivity.idle);
    }
  }

  /// The user asked for the USB link on [id] by hand, so the app no longer
  /// owns the hold: see [_UsbCable.appFormed], where clearing it *is* the
  /// endorsement. Not to be confused with [disconnectDevice], which lets the
  /// hold go rather than endorsing it.
  ///
  /// Nothing is created for a cable with no record: there is no hold to
  /// endorse, and the dial that would make one sets the origin itself.
  void _usbLinkAskedFor(String id, FlipperDevice? device) =>
      _cableFor(id, device)?.appFormed = false;

  Future<void> disconnect(LinkEntry entry) =>
      disconnectDevice(entry.device, id: entry.id, link: entry.link);

  Future<void> disconnectDevice(
    FlipperDevice? device, {
    required String id,
    required FlipperLink link,
  }) async {
    final key = '${link.name}:$id';
    _userDisconnectedKey = key;
    // Disconnect means stop connecting by itself, and "Stop waiting" is this
    // same call: see [_waitStopped].
    _waitStopped = true;
    _stopWaiting();
    // Pressed while the attempt is still running, this is a cancel: the
    // teardown below aborts it and the attempt's own failure is swallowed.
    if (_activity[key] == LinkActivity.connecting) _cancelled.add(key);
    if (link == FlipperLink.usb) {
      // Both, and in one place: the origin answers for the hold, so a hold let
      // go with an origin left behind would answer for a link formed later by
      // some path that sets neither. The entry itself goes if the prune finds
      // nothing left on it.
      //
      // Found by port rather than by key, because `device` is nullable here
      // and the id is the only thing this always has. One record per cable is
      // what makes that enough: while the hold was one entry per *port*, this
      // released the port the user pressed Disconnect on and left a sibling
      // entry answering for the same Flipper, so the next appearance was taken
      // back on behalf of nobody. #465, and #460's shape through a new door.
      _cableFor(id, device)
        ?..held = false
        ..appFormed = false;
    }
    final active = _c.connectedDevice ?? _c.connectingDevice;
    final wasActive = active != null && active.id == id && active.link == link;
    if (wasActive) {
      await _c.disconnect();
    } else {
      await _c.disconnectDevice(id, link: link);
    }
    if (wasActive && !_c.isConnected && !_c.isConnecting) {
      _releasedCtrl.add(device ?? active);
    }
    notifyListeners();
  }

  Future<void> forget(LinkEntry entry) async {
    final known = entry.known;
    if (known == null) return;
    _heardBle.remove(entry.id);
    await _known.forget(known);
    // A wait for it stops, and the remembered Flipper may be another one now:
    // both are the reconcile's, and the store's own notification only redraws.
    _scheduleReconcile();
  }

  /// Waits for [device] to hold a USB link again after the one it had went
  /// away, or to be back over Bluetooth.
  ///
  /// Bluetooth counts because a switch to the cable leaves that link behind it,
  /// and it can be back first. The cable then stands down like any other, and
  /// the install stayed on "Installing..." until the user switched by hand. The
  /// Flipper starts neither while it updates, so either one says it is over.
  /// #769.
  ///
  /// This device, not whichever Flipper turns up: the link belongs to the one
  /// that was sent away to install, and the app is holding it on the user's
  /// behalf.
  ///
  /// No deadline: a firmware install can run for half an hour, and the Flipper
  /// coming back is the only honest signal that it is over. The wait ends on a
  /// session, not on a clock.
  ///
  /// Which is why it matches on the cable rather than on the port. A Flipper
  /// that re-enumerated as a different `COM` number was not the device this
  /// watched for, and with no deadline that left the install on "Installing..."
  /// until the app was restarted. [_cableKey] is the same answer the hold tier
  /// uses, including where it says no: the port this device left can be handed
  /// to the next Flipper plugged in, and ending on that one makes
  /// `installer.dart` report `UpdateDone` while this one is still flashing.
  Future<void> awaitUsbReturn(FlipperDevice device) async {
    // Being sent away to install firmware and waited for is the user asking
    // for this link as plainly as pressing Connect, and [_UsbCable.appFormed]
    // says why this one is load-bearing rather than tidy: the wait below has
    // no deadline.
    _usbLinkAskedFor(device.id, device);
    final key = _cableKey(device);
    bool matches(FlipperSessionInfo s) =>
        s.connected && s.device.isUsb && _cableKey(s.device) == key;
    bool holds(List<FlipperSessionInfo> sessions) => sessions.any(matches);
    // Back already, on a port it did not leave on - so not the link it still
    // had when this started, which is the case the gone-then-returned pair
    // below is for. `installer.dart` deletes a hundreds-of-megabyte extraction
    // in the `finally` *before* this is awaited, and `autoConnectUsb` is on by
    // default, so the Flipper can be dialled and up before the wait begins.
    // Requiring a gone event first latched "Installing..." for the life of the
    // app on the commonest configuration there is.
    bool backOnAnotherPort(List<FlipperSessionInfo> sessions) =>
        sessions.any((s) => matches(s) && s.device.id != device.id);
    if (backOnAnotherPort(_c.sessions)) return;
    bool onBluetooth(List<FlipperSessionInfo> sessions) => sessions.any(
      (s) =>
          s.connected &&
          s.device.isBle &&
          isSameFlipperByName(device, s.device.name),
    );
    final result = Completer<void>();
    var left = !holds(_c.sessions);
    // A Bluetooth link that was up when the cable went is the one from before
    // the restart, and says nothing until it has dropped.
    var bluetoothLeft = !onBluetooth(_c.sessions);
    final sub = _c.sessionsStream.listen((sessions) {
      if (result.isCompleted) return;
      final overBluetooth = onBluetooth(sessions);
      if (!holds(sessions)) {
        left = true;
        if (!overBluetooth) {
          bluetoothLeft = true;
        } else if (bluetoothLeft) {
          result.complete();
        }
        return;
      }
      if (left || backOnAnotherPort(sessions)) {
        result.complete();
        return;
      }
      bluetoothLeft = !overBluetooth;
    });
    final wait = _UsbReturnWait(key);
    _usbReturns.add(wait);
    try {
      await result.future;
    } finally {
      _usbReturns.remove(wait);
      wait.retry?.cancel();
      await sub.cancel();
    }
  }

  /// The installs that wait in [awaitUsbReturn].
  final List<_UsbReturnWait> _usbReturns = [];

  /// How long a cable that an install waits for is left alone after a dial of
  /// it failed, twice as long after each further one.
  ///
  /// The dial comes the moment Android lists the Flipper, which has only just
  /// started, and one that failed was the only one until a replug: the install
  /// stayed on "Installing..." with the update long done. #884.
  @visibleForTesting
  static Duration usbReturnRetryDelay = const Duration(seconds: 3);

  /// How many more dials that cable gets, for the whole wait: a replug does not
  /// start the count over. Counted, because each one can hold Android's main
  /// thread for seconds.
  static const int usbReturnRetries = 3;

  _UsbReturnWait? _usbReturnOf(FlipperDevice device) {
    final key = _cableKey(device);
    return _usbReturns.where((w) => w.cable == key).firstOrNull;
  }

  /// Has [device] dialled again in a while, if an install waits for it and
  /// [error] is not an answer the user gave, or did not give, to the USB
  /// permission dialog: another dial would raise the dialog again.
  void _retryUsbReturn(FlipperDevice device, Object error) {
    final wait = _usbReturnOf(device);
    if (wait == null) return;
    if (wait.retriesLeft == 0 ||
        error is FlipperUsbOpenUnansweredError ||
        error is FlipperUsbPermissionDeniedError) {
      LogService.warn(
        '[Link] an install waits for ${device.name}, which is not dialled '
        'again by itself until it is replugged',
      );
      return;
    }
    final pause =
        usbReturnRetryDelay * (1 << (usbReturnRetries - wait.retriesLeft));
    wait.retriesLeft--;
    _armUsbRetry(wait, device, pause);
  }

  /// Put off while the remembered Flipper is dialled over Bluetooth: if it is
  /// the one waited for, that link ends the wait as well, and a cable that
  /// already failed once would call the dial off ([_yieldToCable]).
  void _armUsbRetry(_UsbReturnWait wait, FlipperDevice device, Duration pause) {
    wait.retry?.cancel();
    wait.retry = Timer(pause, () {
      if (_rememberedDial != null) {
        _armUsbRetry(wait, device, pause);
        return;
      }
      _askAgain(device);
      _scheduleReconcile();
    });
  }

  /// Keeps the CLI of [channel] held across the link: when its Flipper
  /// returns after the link went away, or another one is plugged in, it is
  /// taken back in CLI rather than RPC and the new channel goes to
  /// [onChannel]. An attempt that fails goes to [onFailure], and once it has
  /// ended [cliStalled] says whether the app has given up. [releaseCli] lets
  /// it go.
  void holdCli(
    FlipperCliChannel channel, {
    required void Function(FlipperCliChannel channel) onChannel,
    required void Function(Object error) onFailure,
  }) {
    // A new hold has tried nothing, which is a property of the object rather
    // than something to remember: a cable a previous hold failed on would
    // otherwise be unreachable to this one for as long as it stays plugged
    // in, the same shape as #461 one hold along.
    _cliHold = _CliHold(channel, onChannel, onFailure);
    // Opening a terminal on a cable is asking for that cable, so an earlier
    // Disconnect of it no longer stands. Left in place, it kept the restore
    // off this cable for as long as it stayed plugged in.
    if (_userDisconnectedKey == 'usb:${channel.device.id}') {
      _userDisconnectedKey = null;
    }
  }

  /// Lets the CLI go, and gives the cables it was lost on back to auto-connect:
  /// its own if the channel is down, and those the restore could not open.
  ///
  /// One that auto-connect dialled is in [_UsbCable.autoTried]. Left there, it
  /// would not be dialled again until a replug, with nothing on the device page
  /// to say so.
  void releaseCli() {
    final hold = _cliHold;
    _cliHold = null;
    if (hold == null) return;
    final lost = _usbPresent.where((d) => hold.lostOn(d.id)).toList();
    if (lost.isEmpty) return;
    lost.forEach(_askAgain);
    _scheduleReconcile();
  }

  /// The held CLI while its channel is down, which is when it wants a cable.
  _CliHold? get _cliDown {
    final hold = _cliHold;
    return hold == null || hold.channel.isOpen ? null : hold;
  }

  /// Whether the held CLI is down and nothing will take it back by itself: its
  /// cable is in, or another the restore has tried is, and none is left that it
  /// may try ([_cliCandidates]). #467.
  ///
  /// False with neither in, because plugging the Flipper in is what the hold
  /// waits for, and false while a cable is being opened. Computed from what the
  /// restore goes by, not stored, so the two cannot disagree. It ends with
  /// [retryCli], a replug, another cable or [usbHandedOver], not by waiting.
  bool get cliStalled {
    final hold = _cliDown;
    return hold != null &&
        _usbPresent.any((d) => hold.lostOn(d.id)) &&
        _cliCandidates(hold).isEmpty &&
        !_usbPresent.any((d) => _activity.containsKey('usb:${d.id}'));
  }

  /// Takes the held CLI back once more, because the user asked: every cable
  /// that is in may be tried again. Does nothing unless [cliStalled].
  ///
  /// A cable the user disconnected is left alone while there is another to
  /// try, and is taken when it is the only one: they are asking for a terminal
  /// with nothing else in to open it on.
  void retryCli() {
    final hold = _cliHold;
    if (hold == null || !cliStalled) return;
    hold.tried.clear();
    if (_cliCandidates(hold).isEmpty) _userDisconnectedKey = null;
    notifyListeners();
    _scheduleReconcile();
  }

  /// Forgets that [device] was tried, by auto-connect and by the CLI restore.
  void _askAgain(FlipperDevice device) {
    _cableOf(device)?.autoTried.remove(device.id);
    _cliHold?.tried.remove(device.id);
  }

  /// Android handed the app the cable on [deviceNode]: the user confirmed the
  /// system's "Open qUnleashed?" dialog for it, which also grants the USB
  /// permission.
  ///
  /// With the app running, the attach broadcast has usually started an
  /// automatic dial before that. flipperlib's permission gate lets a dial that
  /// is still waiting see the grant; one that already ended left its port in
  /// [_UsbCable.autoTried], and nothing would dial it again until a replug.
  /// The confirmation is new information about that cable, so its port is a
  /// fresh question for auto-connect again, and for the CLI restore
  /// ([_askAgain]).
  ///
  /// It is not a by-hand connect: nothing is dialled that auto-connect would
  /// not dial, and a cable the user disconnected stays disconnected. Only the
  /// cable Android named, since its dialog also covers the DFU bootloader and
  /// every other Flipper plugged in. A dial still in flight is not doubled -
  /// the reconcile this schedules waits behind it - but its claim is cleared
  /// too, so if it then fails the cable is dialled once more. If that dial is
  /// the remembered Bluetooth one, it is called off instead: see
  /// [_yieldToCable].
  void usbHandedOver(String deviceNode) {
    for (final device in _usbPresent) {
      if (_usbAddress(device) == deviceNode) _askAgain(device);
    }
    _scheduleReconcile();
  }

  // ── Events ───────────────────────────────────────────────────────────────

  void _onSessions(List<FlipperSessionInfo> sessions) {
    // Every connected cable, whoever asked - which is why who asked is
    // recorded where the asking happens rather than guessed at here.
    // `_UsbCable.appFormed` is the other half of this answer, and the hold
    // tier in `_reconcileOnce` reads the two together.
    for (final session in sessions) {
      if (session.device.isUsb && session.connected) {
        _cable(session.device).held = true;
      }
    }

    // The hint is about a Flipper the app could not reach. One that is now
    // connecting or connected answers it, whoever asked.
    final failure = _autoFailure;
    if (failure != null) {
      for (final session in sessions) {
        if (!(session.connected || session.connecting)) continue;
        final key = '${session.device.link.name}:${session.device.id}';
        if (key == failure.key) {
          _clearAutoFailure(key);
          break;
        }
      }
    }

    final before = _bleUpIds;
    _bleUpIds = _bleUp(sessions, before);
    for (final s in sessions) {
      if (!_bleUpIds.contains(s.device.id) || before.contains(s.device.id)) {
        continue;
      }
      _heardBle.add(s.device.id);
      unawaited(
        guarded('[Link] remember device', () => _known.remember(s.device)),
      );
    }

    if (sessions.any((s) => s.connected || s.connecting)) _waitEnded = false;

    notifyListeners();
    _scheduleReconcile();
  }

  void _onConnection(FlipperConnectionState state) {
    final device = state.device;
    if (device == null || !device.isBle) return;
    if (state.connected) {
      _heardBle.add(device.id);
    } else if (!state.reconnecting &&
        !state.connecting &&
        state.closeReason != null &&
        _userDisconnectedKey != 'ble:${device.id}') {
      _heardBle.remove(device.id);
    }
    notifyListeners();
  }

  void _onHeard(FlipperDevice device) {
    if (!_known.devices.any((k) => k.matches(device))) return;
    if (_heardBle.add(device.id)) notifyListeners();
  }

  /// The Bluetooth links in [sessions] that are up, given those that were up
  /// [before]. See [_bleUpIds].
  static Set<String> _bleUp(
    List<FlipperSessionInfo> sessions,
    Set<String> before,
  ) => {
    for (final s in sessions)
      if (s.device.isBle &&
          (s.connected || (s.connecting && before.contains(s.device.id))))
        s.device.id,
  };

  void _setActivity(String key, LinkActivity activity) {
    if (activity == LinkActivity.idle) {
      _activity.remove(key);
    } else {
      _activity[key] = activity;
    }
    notifyListeners();
  }

  /// Runs [connect], a link the user asked for by hand on [key].
  ///
  /// Before it, everything that stood auto-connect down on the user's word
  /// stands aside: their Disconnect of [key], the hint about an automatic
  /// dial that failed - a hand-dialled connect reports its own outcome in the
  /// picker, so that hint has nothing left to say - and the wait, which may
  /// run again ([_waitStopped]), with the refusals starting over. A running
  /// wait gives way too: for the same Flipper flipperlib would call it off
  /// anyway, for another over Bluetooth two connects at once over one radio
  /// help neither, and over a cable the link it makes stands the wait down
  /// in any case.
  ///
  /// After it, whatever came of it, a reconcile, which waits again if the
  /// connect came to nothing. One refused before it made a session -
  /// Bluetooth off, a permission - emits nothing, so nothing else would ask.
  Future<void> _byHand(String key, Future<void> Function() connect) async {
    _askedFor(key);
    _stopWaiting();
    try {
      await connect();
    } finally {
      _scheduleReconcile();
    }
  }

  void _askedFor(String key) {
    if (_userDisconnectedKey == key) _userDisconnectedKey = null;
    _clearAutoFailure(key);
    _waitStopped = false;
    _refusedDials = 0;
  }

  /// The user asked for the Bluetooth link to [id] with something that dials
  /// it past this service: a home-screen widget, by way of `ColdLink`. What
  /// stood auto-connect down on their word stands aside as in [_byHand], or a
  /// Disconnect from before the tap would answer for the link the tap made.
  void bluetoothAskedFor(String id) => _askedFor('ble:$id');

  // ── Auto-connect ─────────────────────────────────────────────────────────

  void _scheduleReconcile() {
    _usbTimer?.cancel();
    _usbTimer = Timer(
      usbDebounce,
      () => unawaited(guarded('[Link] reconcile', _reconcile)),
    );
  }

  Future<void> _reconcile() async {
    _passes++;
    if (_reconciling) {
      _reconcileAgain = true;
      // Busy, and if what it is busy with is a Bluetooth connect nobody
      // asked for, whatever asked may be a cable that should take its place.
      unawaited(guarded('[Link] yield to a cable', _yieldToCable));
      return;
    }
    _reconciling = true;
    try {
      await _reconcileOnce();
    } finally {
      _reconciling = false;
      if (_reconcileAgain) {
        _reconcileAgain = false;
        _scheduleReconcile();
      }
    }
  }

  Future<void> _reconcileOnce() async {
    if (_client == null) return;
    await _settings.load();
    await _refreshUsb();
    if (_suspended) return;
    // A connect in flight is left alone, but for one a cable takes the place
    // of: see [_yieldToCable]. The session it calls off emits as it goes, and
    // that asks for the reconcile that takes the cable.
    if (_c.isConnecting) {
      await _yieldToCable();
      return;
    }

    final cli = _cliDown;
    if (cli != null && await _restoreCli(cli)) return;

    final held = _c.sessions.any((s) => s.connected || s.connecting);
    // A Flipper the app is holding comes first, and one the user asked for
    // comes back whatever the setting says: they asked for that link and never
    // let it go. A hold the app formed by itself has no such statement behind
    // it, so it is only taken back while the setting that formed it is still
    // on - `_UsbCable.appFormed` is which is which. The setting also adds the
    // cables nobody has asked for yet, and between those two that is all it
    // decides — whether the app forms that intent by itself when a cable
    // appears.
    // It is **on** by default, so in a default build a cable that is in at
    // launch is dialled here and this method returns before the remembered
    // Bluetooth device below is ever considered. That ordering is how a cable
    // wins at launch - and the one case where a cable does not win is a
    // hold the app formed with the setting since turned off, which falls
    // through to the radio exactly as a cable nobody has dialled does, because
    // that is what the setting was turned off to mean. One that arrives while
    // the remembered dial is under way wins through `_yieldToCable`, which
    // asks the same question (`_usbCandidates`). Neither checks presence, and
    // a guard like
    // `if (_usbPresent.isNotEmpty) return;` before the BLE branch is not it.
    // `_usbPresent` is presence, not candidacy: a cable is skipped below for
    // being one the user disconnected, or one already tried, and such a guard
    // would turn each of those into no link at all for as long as it stays in
    // - including making this setting *off* disable Bluetooth auto-connect
    // whenever a cable is plugged in.
    if (!held) {
      for (final device in _usbCandidates()) {
        if (!_cable(device).claimAutoDial(device.id)) continue;
        final holding = _isHeld(device);
        // The dial that takes a cable nobody asked about, and the one place
        // that writes the origin. `_restoreCli` forms a link too and leaves
        // this alone on purpose - see the field.
        if (!holding) _cable(device).appFormed = true;
        // The cable wins, so the radio stops listening for a Flipper that may
        // well be this one. The next reconcile waits again if the cable fails.
        _stopWaiting();
        await _autoConnect(device, holding ? 'holding this one' : 'plugged in');
        return;
      }
    }

    // The Bluetooth tier waits for the remembered Flipper rather than dialling
    // it: one attempt bounded at 30 s gave up on a Flipper that was off at
    // launch for the rest of the run (#529). The wait finds it and the dial
    // below connects it, bounded as it was. The wait runs for as long as
    // nothing is held, the setting is on, the user has not said stop, and
    // the Flipper has not refused [_maxRefusedDials] dials in a row.
    //
    // Nor beside a dial this service has in flight. [held] does not see one
    // until flipperlib makes its session, which is after the connect has
    // waited for the radio and its queue: a reconcile in between would arm
    // the wait the dial just stopped, a pending connect beside it.
    final last = _remembered;
    if (held ||
        _activity.containsValue(LinkActivity.connecting) ||
        last == null) {
      _stopWaiting();
      return;
    }
    final found = _bleFound;
    _bleFound = null;
    if (found == last.id) {
      await _dialRemembered(last);
      return;
    }
    _armWait(last);
  }

  /// Starts the wait for [target], unless it is already the one waited for.
  ///
  /// The wait holds nothing: flipperlib's lifecycle chain is not taken until
  /// the Flipper is in range, so a cable plugged in meanwhile opens at once.
  /// When it answers, the reconcile runs straight away rather than after the
  /// debounce - nothing is bursting, and the Flipper has just come back into
  /// fast advertising for the dial to find.
  void _armWait(KnownDevice target) {
    // One a connect called off can still be on its way out when that connect
    // has failed already, and then nobody would be waiting.
    final running = _bleWait;
    if (running != null && running.id == target.id && !running.isCancelled) {
      return;
    }
    _stopWaiting();
    final wait = _c.waitForBleAddress(target.id);
    _bleWait = wait;
    _waitEnded = false;
    // Read by [_activityOf] as the row is built; this only redraws it.
    wait.radioOn.addListener(notifyListeners);
    notifyListeners();
    LogService.info('[Link] waiting for ${target.name} to come in range');
    final waited = Stopwatch()..start();
    unawaited(
      guarded('[Link] wait for the remembered Flipper', () async {
        final found = await wait.found;
        // Stopped or replaced meanwhile, by something that has already put
        // the row back.
        if (!identical(_bleWait, wait)) return;
        // Not found is a wait flipperlib ended. It is over when there is no
        // adapter, when the client stopped reconnecting a link that kept
        // dropping, and when the wait itself failed, which flipperlib reports
        // as an error. It is not when a connect to this Flipper called it off,
        // as a home-screen widget's does: that makes a session, whose end asks
        // for the reconcile that waits again. Neither is a reason to start
        // another one here.
        //
        // Before the next line, which tells the listeners.
        _waitEnded = !found && !wait.isCancelled;
        _stopWaiting();
        if (!found) return;
        // The wait is its own number and not part of the connect's span:
        // `device.connect.auto` times the dial from here, which is the part
        // that can be slow for a reason worth fixing.
        LogService.info(
          '[Link] ${target.name} came in range after '
          '${waited.elapsed.inSeconds} s',
        );
        _bleFound = target.id;
        await _reconcile();
      }),
    );
  }

  /// Ends the wait, if one runs, and puts its row back. Forgets a Flipper
  /// one found and the reconcile has not dialled yet: see [_bleFound].
  void _stopWaiting() {
    _bleFound = null;
    final wait = _bleWait;
    if (wait == null) return;
    _bleWait = null;
    wait.radioOn.removeListener(notifyListeners);
    notifyListeners();
    // Nothing for one that has answered already.
    unawaited(guarded('[Link] stop waiting', wait.cancel));
  }

  /// A dial in flight from [_activity], or else the wait if it is this row's,
  /// with one whose adapter is not on told apart from one listening for the
  /// Flipper. Read off [_bleWait] rather than stored beside the dial, so a
  /// wait that ends late cannot put a row that is dialling back to idle.
  LinkActivity _activityOf(String key) {
    final dial = _activity[key];
    if (dial != null) return dial;
    final wait = _bleWait;
    if (wait == null || key != 'ble:${wait.id}') return LinkActivity.idle;
    return wait.radioOn.value
        ? LinkActivity.waiting
        : LinkActivity.waitingForBluetooth;
  }

  /// Dials the remembered Flipper the wait found. The dial this tier used to
  /// make at launch, unchanged except that it learns whether it went through:
  /// a failure counts towards [_maxRefusedDials] and asks for the reconcile
  /// that waits again.
  Future<void> _dialRemembered(KnownDevice last) async {
    final key = 'ble:${last.id}';
    _rememberedDial = last.id;
    final bool connected;
    try {
      // `last` is a [KnownDevice] and carries no link of its own, hence the
      // enum.
      connected = await _autoDial(
        key: key,
        name: last.name,
        link: FlipperLink.ble,
        trigger: 'remembered',
        dial: (trace) async {
          try {
            await _c.connectBleAddress(last.id, name: last.name);
            await _c.switchToRpcMode();
          } catch (_) {
            // Called off by [_yieldToCable]: a cable took its place, which is
            // not a Flipper the app failed to reach.
            if (_cancelledAndSaidSo(key, trace)) return;
            rethrow;
          }
        },
      );
    } finally {
      _rememberedDial = null;
      _cancelled.remove(key);
    }
    if (connected) {
      _refusedDials = 0;
      return;
    }
    _refusedDials++;
    if (_refusedDials >= _maxRefusedDials) {
      LogService.warn(
        '[Link] ${last.name} was in range and refused $_refusedDials dials '
        'in a row; not waiting for it until the user connects it by hand',
      );
    }
    // Waiting again is the next reconcile's to decide, and nothing else is
    // sure to ask for one: the failed dial may have emitted no sessions.
    _scheduleReconcile();
  }

  /// The cables the USB tier would dial now, in the order it tries them: the
  /// holds it takes back first ([_takesHoldBack]: one the user asked for
  /// always, one the app formed only while `autoConnectUsb` is on), then -
  /// while that setting is on - any nobody holds. Not the one the user last
  /// disconnected, and not one already tried: the reconcile claims the first
  /// with [_UsbCable.claimAutoDial], and [_yieldToCable] asks whether there is
  /// one, so the two cannot disagree about which cables are left.
  ///
  /// None while a held CLI is down. Every cable is the restore's then
  /// ([_cliCandidates]), and one it could not open must not be dialled into RPC
  /// underneath the terminal.
  List<FlipperDevice> _usbCandidates() {
    if (_cliDown != null) return const [];
    return [
      for (final device in _usbPresent)
        if (_takesHoldBack(device)) device,
      if (_settings.autoConnectUsb)
        for (final device in _usbPresent)
          if (!_isHeld(device)) device,
    ].where((device) {
      if (_userDisconnectedKey == 'usb:${device.id}') return false;
      return !(_cableOf(device)?.autoTried.contains(device.id) ?? false);
    }).toList();
  }

  /// Calls off a Bluetooth connect nobody asked for - the remembered dial, or
  /// flipperlib reconnecting a session it lost - when a Flipper on a cable
  /// would be dialled in its place ([_yieldableBle]).
  ///
  /// A cable wins at launch because [_reconcileOnce] looks at it first, and a
  /// wait for the remembered Flipper is stopped before the cable is dialled.
  /// The dial is another matter: it runs once the wait has found the
  /// Flipper, and one that stalls - the Flipper left range again, or its PIN
  /// prompt is up - holds the reconcile for up to
  /// `FlipperClient.bleAddressConnectTimeout`, 30 s of a Flipper on the cable
  /// doing nothing. The reconcile cannot see the cable meanwhile, because it is
  /// the one awaiting the dial. So a reconcile asked for while it is - by a USB
  /// event, by [usbHandedOver], [retryCli] or [releaseCli], by the sessions
  /// event of the dial reaching the radio, by a setting turned on - runs this
  /// instead, and it aborts the
  /// platform connect as a Disconnect does; the reconcile then takes the cable.
  ///
  /// flipperlib's reconnect is the same wait from the other side. It brings a
  /// dropped session back by itself - which keeps a transfer alive across a
  /// short drop, so it is not the app's to replace - and while it runs the
  /// client is connecting, which is a reconcile's cue to stand back: a cable
  /// plugged in after a drop waited out the whole attempt, up to 30 s, before
  /// it was looked at. The reconcile that stands back runs this first.
  ///
  /// Only for a cable the reconcile would take now: one to restore a held CLI
  /// on ([_cliCandidates]), or one the USB tier would dial ([_usbCandidates]).
  /// Otherwise - the setting off and no hold to take back, the cable the user
  /// last disconnected, one already tried - Bluetooth is the only way in, and
  /// calling it off would leave none.
  ///
  /// Only once the dial's session is `connecting`, because flipperlib aborts
  /// nothing before that: while it waits for the phone's radio, or settles it
  /// after a scan, there is no platform connect yet, and the abort would leave
  /// the dial running with its key in [_cancelled] - so a real failure read as
  /// a cancel, and a dial that then connected kept the cable out. Asked first,
  /// because it is in memory and the refresh is a platform call; asked again
  /// after it. The sessions event that reports the dial connecting asks for a
  /// reconcile, which runs this again.
  ///
  /// A dial called off was cut short, not refused, so it ends a run of
  /// refusals rather than adding to it ([_maxRefusedDials]): once there is no
  /// cable to dial - here, if this one fails, as it does on Android when its
  /// permission is refused - the reconcile waits for the remembered Flipper
  /// again.
  ///
  /// A reconnect is left alone while the app is busy with a Flipper
  /// ([FlipperActivity]): an install or a file transfer waits for that session
  /// to come back, and calling it off would end the work. The cable is taken
  /// once the reconnect has given up. An install over USB that waits for its
  /// Flipper on the cable ([awaitUsbReturn]) is the exception: there the cable
  /// is what the reconnect would keep out. So is the remembered dial, which no
  /// work runs on. #750.
  ///
  /// flipperlib's `disconnectDevice` and not [disconnectDevice], which is the
  /// user's: it would record a Disconnect nobody pressed, and
  /// [_userDisconnectedKey] holds one key - so it would let go of a cable the
  /// user had disconnected - and it fires [activeReleased] at the device page.
  Future<void> _yieldToCable() async {
    final id = _yieldableBle();
    if (id == null || _suspended) return;
    if (_rememberedDial != id &&
        _usbReturns.isEmpty &&
        _c.activity.running.isNotEmpty) {
      return;
    }
    await _refreshUsb();
    if (_yieldableBle() != id) return;
    final hold = _cliDown;
    final cables = hold == null ? _usbCandidates() : _cliCandidates(hold);
    final cable = cables.firstOrNull;
    if (cable == null) return;
    final dial = _rememberedDial == id;
    // Taken, so a yield still waiting on its own refresh stands down rather
    // than aborting the same dial twice.
    _rememberedDial = null;
    LogService.info(
      '[Link] ${cable.name} came in on a cable; calling off the Bluetooth '
      '${dial ? 'dial' : 'reconnect'}',
    );
    // The dial's own catch reads this and clears it. flipperlib's reconnect
    // has no catch of ours, and a key left here would swallow the next real
    // failure on this row.
    if (dial) _cancelled.add('ble:$id');
    await _c.disconnectDevice(id, link: FlipperLink.ble);
  }

  /// The Bluetooth connect a cable may call off, if one is in flight: the
  /// remembered dial, or else a session flipperlib is reconnecting. Never a
  /// connect the user asked for, which marks its row ([_activity]) - the
  /// remembered dial is the one dial of the app's that does not - and not a
  /// reconnect beside a link that is up, which a cable would not replace.
  String? _yieldableBle() {
    final dial = _rememberedDial;
    if (dial != null) return _bleDialling(dial) ? dial : null;
    if (_c.sessions.any((s) => s.connected)) return null;
    for (final s in _c.sessions) {
      final id = s.device.id;
      if (s.device.isBle && s.connecting && !_activity.containsKey('ble:$id')) {
        return id;
      }
    }
    return null;
  }

  /// Whether the Bluetooth session for [id] is `connecting`: the one phase in
  /// which flipperlib's abort lands.
  bool _bleDialling(String id) => _c.sessions.any(
    (s) => s.device.isBle && s.device.id == id && s.connecting,
  );

  /// The cables the CLI restore may open for [hold] now: not the one the user
  /// last disconnected, and not one already tried for it.
  ///
  /// Without the second, a cable that will not open would be retried on every
  /// reconcile, since a failed open is one of the things that schedule the next
  /// one.
  List<FlipperDevice> _cliCandidates(_CliHold hold) => [
    for (final device in _usbPresent)
      if (_userDisconnectedKey != 'usb:${device.id}' &&
          !hold.tried.contains(device.id))
        device,
  ];

  /// Takes the CLI back on a cable, and says whether it got as far as
  /// trying - which is what ends the reconcile, success or not.
  Future<bool> _restoreCli(_CliHold hold) async {
    final candidates = _cliCandidates(hold);
    if (candidates.isEmpty) return false;
    final previous = hold.channel.device.id;
    final device = candidates.firstWhere(
      (d) => d.id == previous,
      orElse: () => candidates.first,
    );
    hold.tried.add(device.id);
    final key = 'usb:${device.id}';
    LogService.info('[Link] restoring CLI on ${device.name}');
    _setActivity(key, LinkActivity.connecting);
    try {
      final channel = await _c.openCli(device);
      _clearAutoFailure(key);
      // It opened, so this cable is no longer an attempt that failed. The
      // next time a channel on it dies the restore gets to try again, which
      // is the difference between a hold that survives a fault and one that
      // survives exactly one.
      hold.tried.remove(device.id);
      if (!identical(_cliHold, hold)) {
        await channel.close();
        return true;
      }
      hold.channel = channel;
      hold.onChannel(channel);
    } catch (e, st) {
      LogService.warn('[Link] CLI on ${device.name} failed: $e');
      _reportAutoFailure(key, e, st);
      if (identical(_cliHold, hold)) {
        hold.onFailure(e);
        // A cable is left to try: another one, or this one, if Android handed
        // it over while it was being opened. Asked for here, because an open
        // refused at flipperlib's session limit emits nothing that would ask.
        if (_cliCandidates(hold).isNotEmpty) _scheduleReconcile();
      }
      // flipperlib keeps the session when the port opened and no prompt came,
      // and its next `openCli` hands back a channel on it without looking for
      // one. Left open, [retryCli] would hand the page a terminal that answers
      // nothing.
      await guarded(
        '[Link] close what a failed CLI restore left open',
        () => _c.disconnectDevice(device.id, link: FlipperLink.usb),
      );
    } finally {
      // A Disconnect pressed meanwhile put it there, and nothing here reads it:
      // left in place, it would swallow the next real failure on this row.
      _cancelled.remove(key);
      _setActivity(key, LinkActivity.idle);
    }
    return true;
  }

  /// Says what is being dialled, times it, and remembers a failure for the
  /// device page. The shape both auto paths share.
  ///
  /// Timed separately from [connect], for the reason [connectDevice] gives
  /// about the search: a link the app re-formed on its own is not the same
  /// operation as one a user asked for, and one name over both would hide
  /// which of them is slow.
  ///
  /// Traced at all because a validation run found `device.connect` producing
  /// nothing for a session that had plainly connected: both auto paths bypass
  /// it. [trigger] is what tells them apart afterwards, and it is a note rather
  /// than a fourth name because three values at this volume are a dimension,
  /// not three operations. Worth knowing when adding a fifth connect path:
  /// `device.connect` and `device.connect.discovered` split on *how the device
  /// was found*, while this one splits on *who asked* - two axes under one
  /// prefix, which is a wart this did not want to make worse by renaming a
  /// transaction that is already in use.
  ///
  /// One method rather than the same twenty lines twice, which is also what
  /// removes a drift: the BLE caller had to hand-write its own `link` note,
  /// because a [KnownDevice] carries no link, and carried a comment about that
  /// note drifting from this one's.
  ///
  /// [traced] goes **inside** the `try`, so the failure still reaches the catch
  /// below. It rethrows rather than swallowing - its own doc says a `traced`
  /// that swallowed would break the thing it reports on - and marks the
  /// operation failed on the way past, so the span carries the error status and
  /// [_recordAutoFailure] still runs.
  ///
  /// Answers whether the dial went through, for the remembered dial's count of
  /// refusals. One [_yieldToCable] called off answers true: nothing refused
  /// it, and the count starts over. One the user's Disconnect cut short
  /// answers false and counts, which does no harm: that Disconnect also sets
  /// [_waitStopped], and the connect by hand that clears it resets the count.
  Future<bool> _autoDial({
    required String key,
    required String name,
    required FlipperLink link,
    required String trigger,
    required Future<void> Function(TraceScope trace) dial,
  }) async {
    LogService.info('[Link] auto-connecting to $name ($trigger)');
    try {
      await traced('device.connect.auto', (trace) async {
        trace.note('link', link.name);
        // One of three literals from the two callers, not user text.
        trace.note('trigger', trigger);
        await dial(trace);
      });
      _clearAutoFailure(key);
      return true;
    } catch (e, st) {
      LogService.warn('[Link] auto-connect to $name failed: $e');
      _recordAutoFailure(key, name, e, st);
      return false;
    }
  }

  /// Whether the hold on [id] is one to take back now.
  ///
  /// Held, and either the user asked for that link - in which case a setting
  /// they flipped afterwards does not take it back - or the setting that
  /// formed it is still on. [_UsbCable.appFormed] is which is which. #460.
  ///
  /// A [FlipperDevice] and not an id, because one record answers for every
  /// port its cable has been on - and the origin has to be the same record's,
  /// or an app-formed hold taken back on a new port would read as user-formed
  /// and a since-disabled setting would take it back. #460 across #465.
  bool _takesHoldBack(FlipperDevice device) =>
      _isHeld(device) && (_settings.autoConnectUsb || !_isAppFormed(device));

  /// The USB half: a cable that appeared, or one the app is holding.
  ///
  /// Fires for a link the app is holding ([_UsbCable.held]) - a cable someone
  /// connected over and never released, which since #458 is as often the app
  /// as the user, hence [_UsbCable.appFormed] - and, while `autoConnectUsb` is
  /// on, for any Flipper on a cable with no session held.
  /// Not flipperlib's `autoReconnect`, which recovers a dropped session in
  /// place and never reaches here.
  Future<void> _autoConnect(FlipperDevice device, String why) async {
    final key = 'usb:${device.id}';
    await _autoDial(
      key: key,
      name: device.name,
      link: device.link,
      trigger: why,
      dial: (trace) => _open(device, key, trace: trace),
    );
  }

  Future<void> _refreshUsb() async {
    try {
      await _c.refreshUsbOnly();
    } catch (e) {
      LogService.warn('[Link] USB enumeration failed: $e');
    }
    _usbPresent = [
      for (final d in _c.devices)
        if (d.isUsb && _c.isFlipperDevice(d)) d,
    ];
    _forgetAbsent();
    notifyListeners();
  }

  /// Drops what does not outlast an unplug, so that a cable that went away and
  /// came back is a fresh question: for auto-connect, for the CLI restore, and
  /// for a Disconnect of it. A hint about one that is out explains nothing.
  ///
  /// Where presence is read and not in the reconcile, which sees neither the
  /// unplug nor the replug while it waits for a Bluetooth dial.
  void _forgetAbsent() {
    final present = {for (final d in _usbPresent) d.id};
    // [_UsbCable.forgetAbsentPorts] decides what survives, and an entry with
    // nothing left on it goes.
    for (final cable in _usbCables.values) {
      cable.forgetAbsentPorts(present);
    }
    _usbCables.removeWhere((_, cable) => cable.isSpent);
    _cliHold?.tried.removeWhere((id) => !present.contains(id));
    bool gone(String key) =>
        key.startsWith('usb:') && !present.contains(key.substring(4));
    if (_autoFailure case final failed? when gone(failed.key)) {
      _clearAutoFailure(failed.key);
    }
    if (_userDisconnectedKey case final key? when gone(key)) {
      _userDisconnectedKey = null;
    }
  }

  @override
  void dispose() {
    _stopWaiting();
    _usbTimer?.cancel();
    for (final wait in _usbReturns) {
      wait.retry?.cancel();
    }
    _usbSub?.cancel();
    _sessionsSub?.cancel();
    _connectionSub?.cancel();
    _heardSub?.cancel();
    _known.removeListener(notifyListeners);
    _settings.removeListener(_scheduleReconcile);
    _client?.activity.removeListener(notifyListeners);
    _releasedCtrl.close();
    super.dispose();
  }
}

/// One install waiting in [LinkService.awaitUsbReturn].
class _UsbReturnWait {
  _UsbReturnWait(this.cable);

  /// The [LinkService._cableKey] of the Flipper it waits for.
  final String cable;

  int retriesLeft = LinkService.usbReturnRetries;
  Timer? retry;
}

class _CliHold {
  _CliHold(this.channel, this.onChannel, this.onFailure);

  FlipperCliChannel channel;
  final void Function(FlipperCliChannel channel) onChannel;
  final void Function(Object error) onFailure;

  /// The cables [LinkService._restoreCli] has tried for this hold and not
  /// opened. One goes when it is unplugged, when a restore on it works, and when
  /// somebody asks again: [LinkService.retryCli] or
  /// [LinkService.usbHandedOver].
  ///
  /// Not `_UsbCable.autoTried`, which the launch dial fills: read for this, it
  /// left a terminal whose channel died with its cable in unrestored. #461.
  final Set<String> tried = {};

  /// Whether the terminal was lost on the cable [id]: its own once the channel
  /// is down, or one the restore has tried.
  bool lostOn(String id) =>
      tried.contains(id) || (!channel.isOpen && channel.device.id == id);
}
