import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flipperlib/flipperlib.dart' hide DateTime;
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/services/connection/link_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'known_device_ids.dart';
import 'link_autoconnect_test.dart' show FakeDialClient, connected, connecting;
import 'link_fixture.dart';
import 'telemetry_sinks.dart';

// Keeping a CLI channel across the link, which had no tests at all.
//
// `grep holdCli test/` returned nothing before this file, in either
// direction: neither the restore that works nor the one that does not was
// asserted anywhere, which is most of why #461 reached a default build
// unnoticed.
//
// The hold is what the remote CLI page runs inside. It is not a convenience:
// a channel that dies takes the terminal with it, and the user is looking at
// a cable that is still plugged in.

/// A channel a test can kill without unplugging anything.
///
/// That distinction is the whole subject here. A Flipper that detaches takes
/// its id out of both USB sets on the next reconcile, and the restore worked
/// on that path all along; a channel that dies while the cable stays in is
/// the one that did not, until #461.
class FakeCliChannel implements FlipperCliChannel {
  FakeCliChannel(this.device);

  @override
  final FlipperDevice device;

  bool _open = true;

  @override
  bool get isOpen => _open;

  final _text = StreamController<String>.broadcast();
  final _connection = StreamController<FlipperConnectionState>.broadcast();

  @override
  Stream<String> get text => _text.stream;

  @override
  Stream<FlipperConnectionState> get connection => _connection.stream;

  /// A session fault, the firmware closing the CLI, an RPC error - whatever
  /// ended it, the cable is still in.
  void die() {
    _open = false;
    unawaited(end());
  }

  /// Whether a page listens to it, which is what makes it that page's terminal.
  bool get heard => _text.hasListener;

  /// What a page listens to, over. A case that puts one up ends every channel.
  Future<void> end() => Future.wait([_text.close(), _connection.close()]);

  int closeCalls = 0;

  @override
  Future<void> close({bool backToRpc = true}) async => closeCalls += 1;

  @override
  Future<void> write(Uint8List bytes) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// [FakeDialClient], plus the CLI half this file is about: an `openCli` that
/// hands back a channel a case can kill, and that can be made to fail or to
/// wait first. The dial's `connectThrows` and `parkConnect` come along, for the
/// cases where a Bluetooth dial has failed or is in the way.
class FakeCliClient extends FakeDialClient {
  /// The channels handed back, in order. A failed `openCli` is only in [asked].
  final List<FakeCliChannel> opened = [];

  /// Every `openCli` asked for, the ones that failed included.
  final List<String> asked = [];

  /// Raised by every `openCli` while set, for the failure half of the hold.
  Object? cliThrows;

  /// The cables [cliThrows] is for; every one of them when null.
  Set<String>? cliThrowsOn;

  /// When set, `openCli` waits on it before it answers, with a channel or with
  /// [cliThrows], so a case can let the hold go while an open is in flight.
  Completer<void>? parkOpen;

  /// Without the turn [FakeDialClient] waits: a restore that failed closes what
  /// it left, and [settle] needs a pass to decide in microtasks only.
  @override
  Future<void> disconnectDevice(String id, {FlipperLink? link}) async {
    if (link != FlipperLink.usb) return super.disconnectDevice(id, link: link);
    disconnects.add('usb:$id');
  }

  @override
  Future<FlipperCliChannel> openCli(FlipperDevice device) async {
    asked.add(device.id);
    final park = parkOpen;
    if (park != null) await park.future;
    final failure = cliThrows;
    if (failure != null && (cliThrowsOn?.contains(device.id) ?? true)) {
      throw failure;
    }
    final channel = FakeCliChannel(device);
    opened.add(channel);
    return channel;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeCliClient client;

  setUp(() {
    client = FakeCliClient();
    addTearDown(() async => client.close());
  });

  /// Builds a service with the two auto-connect settings in force, and a
  /// remembered BLE Flipper on disk.
  ///
  /// The remembered device is not decoration: the BLE branch of
  /// `_reconcileOnce` is where control lands when the CLI restore declines,
  /// so without a `lastDevice` the difference between "the restore worked"
  /// and "nothing happened at all" is invisible.
  Future<LinkService> serviceWith({
    bool usbAuto = true,
    bool bleAuto = true,
  }) async {
    SharedPreferences.setMockInitialValues({
      'known_devices_v1': jsonEncode([
        storedEntry(
          reportedById,
          'the remembered one',
          '2026-10-01T10:00:00.000',
        ),
      ]),
    });
    await rewindDeviceSettings(usbAuto: usbAuto, bleAuto: bleAuto);

    final service = linkServiceFor(client);
    addTearDown(service.dispose);
    return service;
  }

  /// A cable with a CLI opened on it and then held - which is what the remote
  /// CLI page leaves behind.
  ///
  /// [appDials] is whether the app dialled that cable itself on the way, and
  /// it is asserted either way. With `autoConnectUsb` on, the dial is the
  /// premise #461 is about: it is the only observable proof that the id is in
  /// `_UsbCable.autoTried`. With it off, the *absence* of a dial is the premise
  /// instead, and that case is about the restore consulting no setting.
  ///
  /// Returns the channel the page would be holding. The dial list is cleared
  /// afterwards so a case asserts on what happened *after* the hold, not on
  /// the arrangement.
  Future<
    ({
      FakeCliChannel channel,
      List<FlipperCliChannel> handed,
      List<Object> failures,
    })
  >
  heldCliOnDialledCable(LinkService links, {bool appDials = true}) async {
    client.present = [usb('A')];
    client.plugged();
    await settle();
    // The USB dials only. With `appDials` off the setting that would have
    // taken this cable is off, so control reaches the Bluetooth branch and
    // the remembered Flipper is dialled - which is correct, and which the
    // arrangement this replaced hid behind a `dialled.clear()`.
    expect(
      client.dialled.where((d) => d.startsWith('usb:')),
      appDials ? ['usb:A'] : isEmpty,
      reason: appDials
          ? 'premise: the app dialled the cable itself, so A is auto-tried'
          : 'premise: nothing dialled this cable, so A is not auto-tried',
    );

    final channel = FakeCliChannel(usb('A'));
    final handed = <FlipperCliChannel>[];
    final failures = <Object>[];
    links.holdCli(channel, onChannel: handed.add, onFailure: failures.add);
    client.dialled.clear();
    return (channel: channel, handed: handed, failures: failures);
  }

  group('a CLI hold whose Flipper went away', () {
    // The path that worked before #461 as well, and the reason it did: the
    // device going absent is what prunes the set the restore filters on, so
    // the cable is a candidate again when it comes back. Pinned first,
    // because the fix for the group below must not cost this one.
    test('is taken back when the cable returns', () async {
      final links = await serviceWith();
      final hold = await heldCliOnDialledCable(links);

      hold.channel.die();
      client.present = const [];
      client.plugged();
      await settle();

      // Cleared here and not before: while the cable is away, dialling the
      // remembered Bluetooth Flipper is the right answer and the service
      // gives it. What this case is about is the reconcile *after* the cable
      // comes back.
      client.dialled.clear();
      client.present = [usb('A')];
      client.plugged();
      await settle();

      expect(hold.handed, hasLength(1));
      expect(hold.handed.single.device.id, 'A');
      expect(
        client.dialled,
        isEmpty,
        reason: 'the CLI restore ends the reconcile before any dial',
      );
    });

    // `_restoreCli` prefers the device the hold was on and falls back to the
    // first candidate, which is `holdCli`'s own promise: "when its Flipper
    // returns after the link went away, **or another one is plugged in**, it
    // is taken back in CLI rather than RPC". Nothing pinned the fallback - the
    // neighbour case in the group below pins the *preference*, which is the
    // opposite end of the same `firstWhere`.
    test('is taken back on a neighbour when its own cable is gone', () async {
      final links = await serviceWith();
      final hold = await heldCliOnDialledCable(links);

      hold.channel.die();
      client.present = [usb('B')];
      client.plugged();
      await settle();

      expect(hold.handed, hasLength(1));
      expect(
        hold.handed.single.device.id,
        'B',
        reason: 'the terminal moves to the Flipper that is actually there',
      );
    });

    // A restore is not an auto-connect dial, so a cable it opened may still be
    // dialled once the page has let it go.
    test(
      'and is dialled there if its link drops after the page is left',
      () async {
        final links = await serviceWith(bleAuto: false);
        final hold = await heldCliOnDialledCable(links);
        hold.channel.die();
        client.present = [usb('B')];
        client.plugged();
        await settle();
        expect(hold.handed.single.device.id, 'B', reason: 'premise');
        client.reportSessions([connected(usb('B'))]);
        links.releaseCli();
        await settle();
        expect(client.dialled, isEmpty, reason: 'premise: the link is up');

        client.reportSessions(const []);
        await settle();

        expect(client.dialled, ['usb:B']);
      },
    );

    // A channel that opens for a hold nobody is holding any more has to be
    // closed, or the Flipper is left in CLI mode with nothing to talk to it -
    // every RPC call then fails until something reopens the mode. The open is
    // parked mid-flight because that is the only way to reach the window:
    // `releaseCli` has to land between `openCli` being called and its channel
    // arriving.
    test('closes a channel that opened after the hold was let go', () async {
      final links = await serviceWith();
      final hold = await heldCliOnDialledCable(links);
      final park = Completer<void>();
      client.parkOpen = park;

      hold.channel.die();
      client.present = const [];
      client.plugged();
      await settle();
      client.present = [usb('A')];
      client.plugged();
      await settle();
      expect(
        client.opened,
        isEmpty,
        reason: 'premise: the open is in flight, not finished',
      );

      links.releaseCli();
      park.complete();
      await settle(forReconcile: false);

      expect(hold.handed, isEmpty, reason: 'nobody is holding it now');
      expect(client.opened.single.closeCalls, 1);
    });

    test('is let go of by releaseCli', () async {
      final links = await serviceWith();
      final hold = await heldCliOnDialledCable(links);

      links.releaseCli();
      hold.channel.die();
      client.present = const [];
      client.plugged();
      await settle();
      client.present = [usb('A')];
      client.plugged();
      await settle();

      expect(hold.handed, isEmpty);
    });

    // A restore that cannot open tells the holder, which is what lets the CLI
    // page say so rather than sit on a dead terminal.
    test('tells the holder when the CLI will not open', () async {
      final links = await serviceWith();
      final hold = await heldCliOnDialledCable(links);

      client.cliThrows = StateError('no transport');
      hold.channel.die();
      client.present = const [];
      client.plugged();
      await settle();
      client.present = [usb('A')];
      client.plugged();
      await settle();

      expect(hold.failures, hasLength(1));
      expect(hold.handed, isEmpty);
    });
  });

  group('a CLI hold whose channel died with the cable still in', () {
    // #461. The app dialled this cable at launch, so its id is in
    // `_UsbCable.autoTried` and stays there. The restore
    // used to filter on that set, so it found no candidate, the USB branch
    // skipped the same id, and control fell through to the remembered
    // Bluetooth Flipper - dialled while the user sat on the CLI page with a
    // cable in hand, and with nothing told to the page about why its channel
    // had not come back.
    //
    // The premise is in `heldCliOnDialledCable`, which asserts the launch
    // dial happened: without it this case would pass on a cable that was
    // never auto-tried, which is exactly the state #461 is not about.
    test('is taken back on the cable it was already on', () async {
      final links = await serviceWith();
      final hold = await heldCliOnDialledCable(links);

      hold.channel.die();
      client.plugged();
      await settle();

      expect(hold.handed, hasLength(1));
      expect(hold.handed.single.device.id, 'A');
      expect(
        client.dialled,
        isEmpty,
        reason: 'and Bluetooth is not dialled instead',
      );
    });

    test('and not before it has died', () async {
      final links = await serviceWith();
      await heldCliOnDialledCable(links);

      client.plugged();
      await settle();

      expect(client.asked, isEmpty, reason: 'the terminal is open');
    });

    // The restore consults no setting, which is the rule the service states
    // about held links generally: the user asked for this terminal and the
    // hold outranks a preference about forming links by itself.
    //
    // Also the one case in this group that passed before #461, and it is here
    // to say why that is not a contradiction. With `usbAuto: false` nothing
    // ever dialled this cable, so the set the restore used to filter on was
    // empty and it found its candidate anyway. What #461 fixed is the default
    // build, where the launch dial has filled that set - which is the case
    // above.
    test('is taken back with USB auto-connect off', () async {
      final links = await serviceWith(usbAuto: false);
      final hold = await heldCliOnDialledCable(links, appDials: false);

      hold.channel.die();
      client.plugged();
      await settle();

      expect(hold.handed, hasLength(1));
    });

    // Driven by a sessions emission rather than a replug, because that is
    // the trigger production has. A channel stops being open when its session
    // faults or leaves CLI mode, and flipperlib watches each session's
    // connection stream to re-emit sessions - `_emitSessions` - which is what
    // `_onSessions` schedules a reconcile from. No USB attach event happens:
    // the cable never moved. Every other case here calls `plugged()` because
    // it is shorter, and this one is why that shortcut is not load-bearing.
    test('is taken back without a USB event to wake it', () async {
      final links = await serviceWith();
      final hold = await heldCliOnDialledCable(links);

      hold.channel.die();
      client.reportSessions(const []);
      await settle();

      expect(hold.handed, hasLength(1));
      expect(hold.handed.single.device.id, 'A');
    });

    // The guard the filter is actually for, which is why the fix is a second
    // set rather than dropping the clause. `_restoreCli` ends the reconcile
    // whenever it has a candidate, and a failed open is itself one of the
    // things that schedules the next one - so a cable that cannot be reopened
    // would be retried forever.
    test('is tried once, not on every reconcile', () async {
      final links = await serviceWith();
      final hold = await heldCliOnDialledCable(links);

      client.cliThrows = StateError('no transport');
      hold.channel.die();
      client.plugged();
      await settle();
      expect(
        hold.failures,
        hasLength(1),
        reason: 'premise: it tried, and failed',
      );

      client.plugged();
      await settle();
      client.plugged();
      await settle();

      expect(
        hold.failures,
        hasLength(1),
        reason: 'two more reconciles, no second attempt',
      );

      // Measured, and left unasserted on purpose: the reconcile after the
      // failed restore falls through to the remembered Bluetooth Flipper and
      // waits for it - the fake's first wait finds it at once, so it is
      // dialled once, and later ones are left waiting. That is not #461's
      // symptom - the restore was attempted and the cable refused - and it is
      // the same thing any cable that cannot be opened does. Pinning it here
      // would make this case fail for a reason it is not about; it is written
      // down because the log of this case shows the dial and the next reader
      // should not have to wonder whether it is the bug.
    });

    // Android handing the app the cable - the user confirmed "Open
    // qUnleashed?" for it - is a fresh question for auto-connect, and it has
    // to be one for the restore as well. Cleared for auto-connect alone, the
    // restore would still skip the cable as tried, and nothing would take it
    // back.
    test(
      'is tried again, as a terminal, when Android hands the cable over',
      () async {
        final links = await serviceWith();
        final hold = await heldCliOnDialledCable(links);

        client.cliThrows = StateError('no transport');
        hold.channel.die();
        client.plugged();
        await settle();
        await settle(forReconcile: false);
        expect(
          hold.failures,
          hasLength(1),
          reason: 'premise: it tried, and failed',
        );

        client.cliThrows = null;
        links.usbHandedOver('A');
        await settle();

        expect(hold.handed, hasLength(1));
        expect(hold.handed.single.device.id, 'A');
        expect(
          client.dialled.where((d) => d.startsWith('usb:')),
          isEmpty,
          reason: 'and the cable is not dialled into RPC instead',
        );
      },
    );

    // And the other side of that: holding on to the failure would mean a hold
    // survived exactly one fault. A restore that worked clears the cable, so
    // the next death of the channel it handed over is a new question.
    test('is taken back again when the restored channel dies too', () async {
      final links = await serviceWith();
      final hold = await heldCliOnDialledCable(links);

      hold.channel.die();
      client.plugged();
      await settle();
      expect(hold.handed, hasLength(1), reason: 'premise: the first restore');

      (hold.handed.single as FakeCliChannel).die();
      client.plugged();
      await settle();

      expect(hold.handed, hasLength(2));
    });

    // `holdCli` clears the attempt set, and this is what that is for. Without
    // it a cable one hold failed on would be unreachable to the next for as
    // long as it stays plugged in - the same shape as #461, one hold along.
    //
    // Defence rather than a path a user walks today, and worth being exact
    // about: the CLI page takes one hold per instance - `holdCli` is called
    // from `_openChannel` only, and a restored channel arrives at
    // `_onChannel`, which attaches without re-holding - and leaving the page
    // calls `releaseCli`, which clears the set anyway. So what this pins is
    // the invariant, which is what the next holder will rely on.
    test('does not inherit the cables a previous hold failed on', () async {
      final links = await serviceWith();
      final hold = await heldCliOnDialledCable(links);

      client.cliThrows = StateError('no transport');
      hold.channel.die();
      client.plugged();
      await settle();
      expect(
        hold.failures,
        hasLength(1),
        reason: 'premise: this hold tried A and failed',
      );

      client.cliThrows = null;
      final second = FakeCliChannel(usb('A'));
      final handed = <FlipperCliChannel>[];
      links.holdCli(second, onChannel: handed.add, onFailure: (_) {});

      second.die();
      client.plugged();
      await settle();

      expect(handed, hasLength(1));
    });

    // The absence prune, which none of the cases above reaches: those
    // that unplug a cable never got as far as recording an attempt on it, so
    // removing the prune left every one of them green. A *failed* attempt is
    // the only thing the prune has to clear, and a replug is the same fresh
    // question for the restore that it is for auto-connect.
    test(
      'is tried again once that cable has been unplugged and put back',
      () async {
        final links = await serviceWith();
        final hold = await heldCliOnDialledCable(links);

        client.cliThrows = StateError('no transport');
        hold.channel.die();
        client.plugged();
        await settle();
        expect(
          hold.failures,
          hasLength(1),
          reason: 'premise: it tried A, failed, and will not try again',
        );

        client.cliThrows = null;
        client.present = const [];
        client.plugged();
        await settle();
        client.present = [usb('A')];
        client.plugged();
        await settle();

        expect(hold.handed, hasLength(1));
      },
    );

    // The cable is still the one the hold was on, so a second Flipper plugged
    // in beside it is not what gets taken - `_restoreCli` prefers the
    // previous device and only falls back to the first candidate.
    test('is taken back on its own cable, not on a neighbour', () async {
      final links = await serviceWith();
      final hold = await heldCliOnDialledCable(links);

      client.present = [usb('B'), usb('A')];
      hold.channel.die();
      client.plugged();
      await settle();

      expect(hold.handed, hasLength(1));
      expect(hold.handed.single.device.id, 'A');
    });
  });

  // #467. A restore that fails is the last one until something changes, and
  // the page that holds the terminal has to be able to say so and to ask for
  // another.
  group('a CLI hold the app has stopped trying to restore', () {
    /// A hold whose one restore, on the cable still in, has failed.
    Future<
      ({
        LinkService links,
        List<FlipperCliChannel> handed,
        List<Object> failures,
      })
    >
    stalledHold() async {
      final links = await serviceWith(bleAuto: false);
      final hold = await heldCliOnDialledCable(links);
      expect(links.cliStalled, isFalse, reason: 'premise: the channel is open');
      final said = <bool>[];
      void listen() => said.add(links.cliStalled);
      links.addListener(listen);

      client.cliThrows = StateError('no transport');
      hold.channel.die();
      client.plugged();
      await settle();
      expect(hold.failures, hasLength(1), reason: 'premise: it failed');
      expect(links.cliStalled, isTrue, reason: 'premise: and was the last one');
      expect(said.last, isTrue, reason: 'the bar redraws on this and no more');
      links.removeListener(listen);
      return (links: links, handed: hold.handed, failures: hold.failures);
    }

    test('is not stalled while a cable is being opened', () async {
      final links = await serviceWith(bleAuto: false);
      final hold = await heldCliOnDialledCable(links);
      final park = client.parkOpen = Completer<void>();

      hold.channel.die();
      client.plugged();
      await settle();
      expect(client.asked, ['A'], reason: 'premise: the open is in flight');
      expect(links.cliStalled, isFalse);

      client.cliThrows = StateError('no transport');
      park.complete();
      await pumpEventQueue();
      expect(links.cliStalled, isTrue);
    });

    // Plugging a cable in is what the hold waits for with none in, so there is
    // nothing to ask the user for.
    test('is not stalled once the cable is out', () async {
      final hold = await stalledHold();

      client.present = const [];
      client.plugged();
      await settle();

      expect(hold.links.cliStalled, isFalse);
    });

    test('is not stalled for a page that let the hold go', () async {
      final hold = await stalledHold();
      hold.links.releaseCli();
      expect(hold.links.cliStalled, isFalse);
    });

    test('is taken back when the user asks', () async {
      final hold = await stalledHold();

      client.cliThrows = null;
      var said = 0;
      hold.links.addListener(() => said++);
      hold.links.retryCli();
      expect(hold.links.cliStalled, isFalse, reason: 'it is being tried again');
      expect(said, 1, reason: 'and the bar goes on the tap');
      await settle();

      expect(hold.handed, hasLength(1));
      expect(hold.links.cliStalled, isFalse);
      expect(
        client.dialled,
        isEmpty,
        reason: 'as a terminal, and not into RPC underneath one',
      );
    });

    test('is stalled again when that fails too', () async {
      final hold = await stalledHold();

      hold.links.retryCli();
      await settle();

      expect(hold.failures, hasLength(2));
      expect(hold.links.cliStalled, isTrue);

      client.plugged();
      await settle();
      expect(
        client.dialled,
        isEmpty,
        reason: 'nor into RPC under the terminal',
      );
    });

    // flipperlib keeps the session of an open that got no prompt, and hands a
    // channel back on it at once the next time: a retry that asks nothing.
    test('has left no session behind for the retry to pass off', () async {
      await stalledHold();
      expect(client.disconnects, ['usb:A']);
    });

    // The device page has no hint about a restore, so the cable must not be
    // left where nothing dials it and nothing says so.
    test('gives its cable back to auto-connect when it is let go', () async {
      final hold = await stalledHold();
      client.plugged();
      await settle();
      expect(client.dialled, isEmpty, reason: 'premise: not under a terminal');

      hold.links.releaseCli();
      await settle();

      expect(client.dialled, ['usb:A']);
    });

    test('and dials nothing when the terminal was up', () async {
      final links = await serviceWith(bleAuto: false);
      final hold = await heldCliOnDialledCable(links);
      hold.channel.die();
      client.plugged();
      await settle();
      expect(hold.handed, hasLength(1), reason: 'premise: it was taken back');

      links.releaseCli();
      await settle(forReconcile: false);

      expect(client.dialled, isEmpty);
    });

    test('and not a cable the restore never tried', () async {
      final links = await serviceWith(bleAuto: false);
      client.present = [usb('A'), usb('B')];
      client.plugged();
      await settle();
      client.plugged();
      await settle();
      expect(client.dialled, [
        'usb:A',
        'usb:B',
      ], reason: 'premise: the app has dialled both');
      client.dialled.clear();
      final channel = FakeCliChannel(usb('A'));
      links.holdCli(channel, onChannel: (_) {}, onFailure: (_) {});
      client.cliThrows = StateError('no transport');
      channel.die();
      client.plugged();
      await settle();
      expect(client.asked, ['A'], reason: 'premise: B is still to be tried');

      links.releaseCli();
      await settle();
      client.plugged();
      await settle();
      expect(client.dialled, ['usb:A']);
    });

    // The page says the link is gone at once, and the restore waits for the
    // debounce, and longer while flipperlib reconnects the session by itself.
    test('and when it is let go before the restore has started', () async {
      final links = await serviceWith(bleAuto: false);
      final hold = await heldCliOnDialledCable(links);
      hold.channel.die();

      links.releaseCli();
      await settle();

      expect(client.asked, isEmpty, reason: 'premise: nothing was tried');
      expect(client.dialled, ['usb:A']);
    });

    test('and when it is let go with the restore still running', () async {
      final links = await serviceWith(bleAuto: false);
      final hold = await heldCliOnDialledCable(links);
      final park = client.parkOpen = Completer<void>();
      client.cliThrows = StateError('no transport');
      hold.channel.die();
      client.plugged();
      await settle();
      expect(client.asked, ['A'], reason: 'premise: the open is in flight');

      links.releaseCli();
      park.complete();
      await settle();

      expect(hold.failures, isEmpty, reason: 'nobody is there to be told');
      expect(client.disconnects, ['usb:A'], reason: 'nothing is left open');
      expect(client.dialled, ['usb:A']);
    });

    // The remembered Flipper is dialled once the restore has failed, and that
    // dial can hold the reconcile for 30 s.
    group('with a Bluetooth dial in the way', () {
      /// A stalled hold, and the remembered Flipper's dial in flight.
      Future<({LinkService links, List<FlipperCliChannel> handed})> dialling({
        bool usbAuto = true,
      }) async {
        final links = await serviceWith(usbAuto: usbAuto);
        final hold = await heldCliOnDialledCable(links, appDials: usbAuto);
        client.waitsInRange = 1;
        client.parkConnect = Completer<FlipperDevice>();
        client.cliThrows = StateError('no transport');
        hold.channel.die();
        client.plugged();
        await settle();
        expect(hold.failures, hasLength(1), reason: 'premise: it failed');
        client.plugged();
        await settle();
        client.reportSessions([connecting(ble(reportedById))]);
        await pumpEventQueue();
        expect(client.dialled, [
          'ble:$reportedById',
        ], reason: 'premise: the dial is in flight');
        expect(links.cliStalled, isTrue, reason: 'premise: Retry is offered');
        client.disconnects.clear();
        client.cliThrows = null;
        return (links: links, handed: hold.handed);
      }

      // The restore asks no setting, so neither does this.
      for (final usbAuto in [true, false]) {
        test('Retry calls it off, USB auto-connect $usbAuto', () async {
          final hold = await dialling(usbAuto: usbAuto);

          hold.links.retryCli();
          await settle();
          await settle();

          expect(client.disconnects, ['ble:$reportedById']);
          expect(hold.handed, hasLength(1));
        });
      }

      // What the bar tells the user to do. The reconcile that would see the
      // cable go is the one waiting for the dial.
      test('and so does plugging the Flipper in again', () async {
        final hold = await dialling();

        client.present = const [];
        client.plugged();
        await settle();
        client.present = [usb('A')];
        client.plugged();
        await settle();
        await settle();

        expect(client.disconnects, ['ble:$reportedById']);
        expect(hold.handed, hasLength(1));
      });

      // The restore has given the cable up, so nothing would take its place.
      test('and nothing else does while the cable stays in', () async {
        await dialling();

        client.plugged();
        await settle();

        expect(client.disconnects, isEmpty);
      });
    });

    // A real terminal's cable is one the app holds, and this one has no mark
    // from a launch dial to keep it undialled.
    test('is not dialled underneath on a cable the user connected', () async {
      final links = await serviceWith(usbAuto: false, bleAuto: false);
      client.present = [usb('A')];
      client.reportSessions([connected(usb('A'))]);
      await settle();
      final channel = FakeCliChannel(usb('A'));
      links.holdCli(channel, onChannel: (_) {}, onFailure: (_) {});
      client.cliThrows = StateError('no transport');
      channel.die();
      client.reportSessions(const []);
      await settle();
      expect(client.asked, ['A'], reason: 'premise: the restore failed');

      client.plugged();
      await settle();
      expect(client.dialled, isEmpty);

      links.releaseCli();
      await settle();
      expect(client.dialled, ['usb:A'], reason: 'they never let it go');
    });

    // Leaving the page does not end a restore, and its row then has a cancel.
    test('says nothing of a restore the user called off, and does of what '
        'fails next', () async {
      final counted = recordConnectFailures();
      final links = await serviceWith(bleAuto: false);
      final hold = await heldCliOnDialledCable(links);
      final park = client.parkOpen = Completer<void>();
      hold.channel.die();
      client.plugged();
      await settle();
      expect(client.asked, ['A'], reason: 'premise: the open is in flight');

      links.releaseCli();
      await links.disconnectDevice(usb('A'), id: 'A', link: FlipperLink.usb);
      client.cliThrows = StateError('aborted');
      park.complete();
      await pumpEventQueue();
      expect(counted, isEmpty);

      // It throws, so the page that asked for the link can show the error.
      client.connectThrows = StateError('the port is busy');
      await expectLater(links.connectDevice(usb('A')), throwsStateError);
    });

    test('tries the other cable by itself before it stalls', () async {
      final links = await serviceWith(bleAuto: false);
      final hold = await heldCliOnDialledCable(links);
      client.present = [usb('A'), usb('B')];
      client.cliThrows = StateError('no transport');
      client.cliThrowsOn = {'A'};
      hold.channel.die();
      client.plugged();
      await settle();
      expect(client.asked, ['A'], reason: 'premise: its own cable first');
      expect(links.cliStalled, isFalse, reason: 'B has not been tried');

      // No USB event and no sessions: an open refused at flipperlib's limit on
      // sessions emits neither.
      await settle();

      expect(client.asked, ['A', 'B']);
      expect(hold.handed.single.device.id, 'B');
    });

    // A Flipper that restarts can come back on another port.
    test('is stalled on a port it did not leave on', () async {
      final links = await serviceWith(bleAuto: false);
      final hold = await heldCliOnDialledCable(links);
      client.present = [usb('B')];
      client.cliThrows = StateError('no transport');
      hold.channel.die();
      client.plugged();
      await settle();
      expect(client.asked, ['B'], reason: 'premise: it was tried there');
      expect(links.cliStalled, isTrue);
      client.plugged();
      await settle();
      expect(
        client.dialled,
        isEmpty,
        reason: 'nor into RPC under the terminal',
      );

      client.cliThrows = null;
      links.retryCli();
      await settle();
      expect(hold.handed.single.device.id, 'B');
    });

    test('is not stalled while that port is being opened', () async {
      final links = await serviceWith(bleAuto: false);
      final hold = await heldCliOnDialledCable(links);
      final park = client.parkOpen = Completer<void>();
      client.present = [usb('B')];
      hold.channel.die();
      client.plugged();
      await settle();
      expect(client.asked, ['B'], reason: 'premise: the open is in flight');
      expect(links.cliStalled, isFalse);

      park.complete();
      await pumpEventQueue();
    });

    test('tries every cable again when the user asks', () async {
      final links = await serviceWith(bleAuto: false);
      final hold = await heldCliOnDialledCable(links);
      client.present = [usb('A'), usb('B')];
      client.cliThrows = StateError('no transport');
      hold.channel.die();
      client.plugged();
      await settle();
      await settle();
      expect(client.asked, ['A', 'B']);
      expect(links.cliStalled, isTrue);

      links.retryCli();
      await settle();
      await settle();

      expect(client.asked, ['A', 'B', 'A', 'B']);
    });

    group('and a cable the user disconnected', () {
      test('is stalled on it, and is taken back when they ask', () async {
        final links = await serviceWith(bleAuto: false);
        final hold = await heldCliOnDialledCable(links);

        await links.disconnectDevice(usb('A'), id: 'A', link: FlipperLink.usb);
        expect(links.cliStalled, isFalse, reason: 'the channel is still open');
        hold.channel.die();
        client.plugged();
        await settle();
        expect(client.asked, isEmpty, reason: 'their Disconnect stands');
        expect(links.cliStalled, isTrue);

        links.retryCli();
        await settle();
        expect(hold.handed, hasLength(1));
      });

      test('stays disconnected when the terminal is left', () async {
        final links = await serviceWith(bleAuto: false);
        final hold = await heldCliOnDialledCable(links);
        await links.disconnectDevice(usb('A'), id: 'A', link: FlipperLink.usb);
        hold.channel.die();
        client.plugged();
        await settle();
        expect(links.cliStalled, isTrue, reason: 'premise: it was lost on A');

        links.releaseCli();
        await settle();

        expect(client.dialled, isEmpty);
      });

      test('is left alone while there is another to try', () async {
        final links = await serviceWith(bleAuto: false);
        final hold = await heldCliOnDialledCable(links);
        client.present = [usb('A'), usb('B')];
        await links.disconnectDevice(usb('B'), id: 'B', link: FlipperLink.usb);
        client.cliThrows = StateError('no transport');
        hold.channel.die();
        client.plugged();
        await settle();
        expect(links.cliStalled, isTrue, reason: 'premise');

        links.retryCli();
        await settle();
        await settle(forReconcile: false);

        expect(client.asked, ['A', 'A']);
      });

      // Its own Flipper is on its way back, so there is nothing to ask for,
      // and asking would open the terminal on the one they let go.
      test('is not offered in place of one that is only away', () async {
        final links = await serviceWith(bleAuto: false);
        final hold = await heldCliOnDialledCable(links);
        await links.disconnectDevice(usb('B'), id: 'B', link: FlipperLink.usb);
        client.present = [usb('B')];
        hold.channel.die();
        client.plugged();
        await settle();
        expect(links.cliStalled, isFalse);

        links.retryCli();
        await settle(forReconcile: false);
        expect(client.asked, isEmpty);
      });

      test('stays disconnected when a terminal opens on another', () async {
        final links = await serviceWith(bleAuto: false);
        client.present = [usb('A'), usb('B')];
        client.plugged();
        await settle();
        await links.disconnectDevice(usb('B'), id: 'B', link: FlipperLink.usb);

        final channel = FakeCliChannel(usb('A'));
        links.holdCli(channel, onChannel: (_) {}, onFailure: (_) {});
        client.cliThrows = StateError('no transport');
        channel.die();
        client.plugged();
        await settle();
        await settle(forReconcile: false);

        expect(client.asked, ['A']);
      });

      // The page opens its channel on flipperlib directly, so nothing else
      // takes back a Disconnect from before it.
      test('comes back by itself when the terminal was opened after', () async {
        final links = await serviceWith(bleAuto: false);
        client.present = [usb('A')];
        client.plugged();
        await settle();
        await links.disconnectDevice(usb('A'), id: 'A', link: FlipperLink.usb);

        final channel = FakeCliChannel(usb('A'));
        final handed = <FlipperCliChannel>[];
        links.holdCli(channel, onChannel: handed.add, onFailure: (_) {});
        channel.die();
        client.plugged();
        await settle();

        expect(handed, hasLength(1));
      });
    });

    group('and the device page', () {
      test('is not told an auto-connect failed', () async {
        final hold = await stalledHold();
        expect(hold.links.autoConnectFailure, isNull);
      });

      test('keeps the hint it had about another Flipper', () async {
        final links = await serviceWith();
        client.connectThrows = StateError('GATT 133');
        client.waitsInRange = 1;
        await settle();
        await settle();
        final before = links.autoConnectFailure;
        expect(before?.isBle, isTrue, reason: 'premise: a real one is up');
        client.connectThrows = null;

        client.present = [usb('A')];
        final channel = FakeCliChannel(usb('A'))..die();
        client.cliThrows = StateError('no transport');
        final failures = <Object>[];
        links.holdCli(channel, onChannel: (_) {}, onFailure: failures.add);
        client.plugged();
        await settle();

        expect(failures, hasLength(1), reason: 'premise: the restore failed');
        expect(links.autoConnectFailure, same(before));
      });

      test('still counts the failure', () async {
        final counted = recordConnectFailures();

        await stalledHold();

        expect(counted, ['auto/usb/unknown']);
      });
    });
  });
}
