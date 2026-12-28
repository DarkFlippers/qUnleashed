// What closing the app for its update would cut short, counted where the
// work starts (#549).
import 'dart:async';

import 'package:flipperlib/flipperlib.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/services/flipper_activity.dart';

void main() {
  late FlipperActivity activity;

  setUp(() => activity = FlipperActivity());

  test('counts work from its start until it ends', () async {
    final hold = Completer<void>();
    final running = activity.run(FlipperWork.fileTransfer, () => hold.future);
    expect(activity.running, [FlipperWork.fileTransfer]);
    hold.complete();
    await running;
    expect(activity.running, isEmpty);
  });

  // Work can start while a page is being built, when a listening widget must
  // not be told.
  test('says that work started and ended, but not at once', () async {
    final heard = <List<FlipperWork>>[];
    activity.addListener(() => heard.add(activity.running));
    final hold = Completer<void>();
    final running = activity.run(FlipperWork.fileTransfer, () => hold.future);
    expect(heard, isEmpty);
    await pumpEventQueue();
    expect(heard, [
      [FlipperWork.fileTransfer],
    ]);

    hold.complete();
    await running;
    await pumpEventQueue();
    expect(heard, hasLength(2));
    expect(heard.last, isEmpty);
  });

  test('work that fails has ended too, and still throws', () async {
    await expectLater(
      activity.run(FlipperWork.appInstall, () async => throw StateError('x')),
      throwsStateError,
    );
    expect(activity.running, isEmpty);
    await expectLater(
      activity.run<void>(FlipperWork.appInstall, () => throw StateError('y')),
      throwsStateError,
    );
    expect(activity.running, isEmpty, reason: 'a body that throws at once');
  });

  test('two of one kind are named once, until both have ended', () async {
    final first = Completer<void>();
    final second = Completer<void>();
    final a = activity.run(FlipperWork.keyRecovery, () => first.future);
    final b = activity.run(FlipperWork.keyRecovery, () => second.future);
    expect(activity.running, [FlipperWork.keyRecovery]);
    first.complete();
    await a;
    expect(activity.running, [FlipperWork.keyRecovery]);
    second.complete();
    await b;
    expect(activity.running, isEmpty);
  });

  test('names what runs in its own order, not the order it started', () async {
    final hold = Completer<void>();
    final a = activity.run(FlipperWork.keyRecovery, () => hold.future);
    final b = activity.run(FlipperWork.fileTransfer, () => hold.future);
    expect(activity.running, [
      FlipperWork.fileTransfer,
      FlipperWork.keyRecovery,
    ]);
    hold.complete();
    await Future.wait([a, b]);
  });

  test('is one per client, the same one each time', () async {
    final one = FlipperClient();
    final other = FlipperClient();
    expect(identical(one.activity, one.activity), isTrue);
    final hold = Completer<void>();
    final running = one.activity.run(
      FlipperWork.firmwareUpdate,
      () => hold.future,
    );
    expect(one.activity.running, [FlipperWork.firmwareUpdate]);
    expect(other.activity.running, isEmpty);
    hold.complete();
    await running;
  });
}
