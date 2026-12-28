// Each app installed from the catalog is one Sentry transaction, however many
// were asked for at once, and says how it ended. Why: `installOrUpdate` in the
// engine, and #771.
//
// Driven through the real queue and a real hub, because the claim is about what
// arrives. The name is pinned too: the installs chart in Sentry counts
// transactions called `app.install`, and a rename would empty it.
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/apps/data/catalog_context.dart';
import 'package:qunleashed/pages/apps/data/install_engine.dart';
import 'package:qunleashed/services/storage/paths.dart';
import 'package:qunleashed/services/telemetry/traced.dart';
import 'package:sentry_flutter/sentry_flutter.dart';

import 'documents_root_fakes.dart';
import 'install_engine_fakes.dart';
import 'sentry_capture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late InstallFlipper client;
  late InstallEngine engine;
  late List<SentryTransaction> sent;

  /// Called while an app is downloaded.
  late void Function(String alias) during;

  // For the whole file, because the save this is for is not awaited:
  // `installEngine` has why.
  setUpAll(() {
    debugUseDocumentsRoot(useTempRoot());
    addTearDown(() => debugUseDocumentsRoot(null));
  });

  setUp(() async {
    during = (_) {};
    client = InstallFlipper();
    engine = installEngine(client, during: (alias) => during(alias));
    sent = await captureTransactions();
  });

  Future<bool> install(String alias) => installApp(engine, alias);

  test('apps installed together are one transaction each', () async {
    final operations = <SpanId?>{};
    during = (_) => operations.add(operationSpan()?.context.spanId);

    final done = await Future.wait([install('a'), install('b')]);
    await settleTransactions(sent, 2);

    expect(done, [true, true], reason: 'premise: both installed');
    expect(sent.map((t) => t.name), ['app.install', 'app.install']);
    expect(sent.map((t) => t.status), ['ok', 'ok']);
    expect(
      sent.expand((t) => t.childOperations),
      isEmpty,
      reason: 'an app is not a part of the one installed before it',
    );
    expect(operations, hasLength(2), reason: 'each works inside its own');
    expect(operations, isNot(contains(null)));
    final queued = [for (final t in sent) t.data['queued_ms'] as int];
    // Half of it, because a timer can fire a little early on Linux.
    final wait = kTaskCooldown.inMilliseconds ~/ 2;
    expect(queued.first, lessThan(wait));
    expect(queued.last, greaterThan(wait), reason: 'behind the first');
  });

  test('an update says so, and neither says which app', () async {
    expect(await install('chosen_app'), isTrue);
    expect(await install('chosen_app'), isTrue);
    await settleTransactions(sent, 2);

    expect(sent.map((t) => t.data['update']), [false, true]);
    expect('${sent.map((t) => t.toJson())}', isNot(contains('chosen_app')));
  });

  test('one cancelled while it runs says cancelled', () async {
    during = engine.cancel;

    expect(await install('a'), isFalse);
    await settleTransactions(sent, 1);

    expect(sent.single.name, 'app.install');
    expect(
      sent.single.status,
      'cancelled',
      reason: 'the user changing their mind is not a failed install',
    );
    expect(engine.actions, isEmpty);
    expect(engine.isCancelling('a'), isFalse);
  });

  test('one cancelled before its turn is not reported', () async {
    during = (_) => engine.cancel('b');

    expect(await Future.wait([install('a'), install('b')]), [true, false]);
    await settleTransactions(sent, 1);

    expect(sent.single.status, 'ok', reason: 'only the first was started');
  });

  test('one that fails says so', () async {
    client.writeFailure = StateError('ERROR_STORAGE_FULL');

    expect(await install('a'), isFalse);
    await settleTransactions(sent, 1);

    expect(sent.single.status, 'internal_error');
  });

  test('a queue that ends with the link reports the one it was at', () async {
    during = (_) {
      client.ready = false;
      engine.handleDisconnect(reconnecting: false);
    };

    final done = await Future.wait([
      for (final alias in ['a', 'b', 'c']) install(alias),
    ]);
    await settleTransactions(sent, 1);

    expect(done, [false, false, false]);
    expect(sent.map((t) => t.status), [
      'internal_error',
    ], reason: 'the two that had not started are not reported');
  });

  test('one for a Flipper that was swapped is not a failed one', () async {
    client.same = false;

    expect(await install('a'), isFalse);
    await settleTransactions(sent, 1);

    expect(sent.single.status, 'cancelled');
  });

  group('one that a dropped link interrupts', () {
    late Future<bool> done;

    setUp(() async {
      during = (_) => client.ready = false;
      done = install('a');
      await pumpEventQueue();
      expect(engine.actions.keys, ['a'], reason: 'premise: it waits');
    });

    test('is still one install', () async {
      client.ready = true;
      engine.handleConnect();

      expect(await done, isTrue);
      await settleTransactions(sent, 1);
      expect(sent.map((t) => t.status), ['ok']);
    });

    test('and that is cancelled then says cancelled', () async {
      engine.cancel('a');

      expect(await done, isFalse);
      await settleTransactions(sent, 1);
      expect(sent.map((t) => t.status), ['cancelled']);
    });

    test('and that never gets it back is a failed one', () async {
      engine.handleDisconnect(reconnecting: false);

      expect(await done, isFalse);
      await settleTransactions(sent, 1);
      expect(sent.map((t) => t.status), ['internal_error']);
    });

    test('and that another Flipper ends says cancelled', () async {
      engine.handleDeviceChange();

      expect(await done, isFalse);
      await settleTransactions(sent, 1);
      expect(sent.map((t) => t.status), ['cancelled']);
    });
  });
}
