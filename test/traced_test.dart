// What `traced` records about an operation a user waited on — ADR 0013 §2.
//
// Driven through a real hub with the transport replaced, because the facts
// worth holding are all about what *arrives*: the name, the status when
// nothing threw, the status when something did, the status when the body says
// it failed without throwing, and that the caller's result and exception pass
// through untouched.
//
// Asserted against `toJson()` rather than the object graph. `SentryTransaction`
// keeps its name, status and data behind `tracer`, which is `@internal` - and
// `flutter analyze` treats reaching for it as a warning, which CI treats as
// fatal. The serialized payload is public, and it is also literally what
// Sentry receives, so an assertion on it cannot pass while the wire format
// says something else.
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/services/http/app_http.dart';
import 'package:qunleashed/services/telemetry/scrub.dart';
import 'package:qunleashed/services/telemetry/traced.dart';
import 'package:sentry_flutter/sentry_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'diagnostics_prefs.dart';
import 'sentry_capture.dart';

/// Long enough for everything but a wait for [_LateTransport].
const Duration _soon = Duration(seconds: 2);

/// A transport that has no answer until [answer]. Closing the hub waits for it.
class _LateTransport implements Transport {
  final Completer<SentryId?> _answer = Completer<SentryId?>();

  void answer() {
    if (!_answer.isCompleted) _answer.complete(SentryId.empty());
  }

  @override
  Future<SentryId?> send(SentryEnvelope envelope) => _answer.future;
}

/// A request that has just ended, as `AppHttp` tells telemetry about one.
void _request() {
  final now = DateTime.now();
  AppHttp.exchangeSink!(
    HttpExchange(
      method: 'GET',
      uri: Uri.parse('https://example.com/a.fap'),
      startedAt: now,
      endedAt: now,
      status: 200,
    ),
  );
}

void main() {
  setUp(() => Scrub.debugUseHomes([r'C:\Users\Myte']));
  tearDown(() => Scrub.debugUseHomes(null));

  test('a completed operation arrives named, with status ok', () async {
    final sent = await captureTransactions();

    final value = await traced('device.connect', (trace) async => 42);
    await Sentry.close();

    expect(value, 42, reason: "the caller's result passes straight through");
    expect(sent, hasLength(1));
    expect(sent.single.name, 'device.connect');
    expect(sent.single.status, 'ok');
  });

  test('a throw passes through and the operation is marked failed', () async {
    // Nothing in `traced` catches. One that swallowed would be a reporting
    // feature that broke the thing it reports on.
    final sent = await captureTransactions();

    await expectLater(
      traced<void>('firmware.install', (trace) async {
        throw StateError('bundle is corrupt');
      }),
      throwsA(isA<StateError>()),
    );
    await Sentry.close();

    expect(sent, hasLength(1));
    expect(sent.single.status, 'internal_error');
  });

  test('failed() marks it without a throw', () async {
    // The case `FirmwareInstaller.install` needs: it is documented as never
    // throwing, so every fault arrives as a returned value. Without this the
    // transaction would say ok - a real duration with a false verdict.
    final sent = await captureTransactions();

    await traced('firmware.install', (trace) async {
      trace.failed('empty archive');
    });
    await Sentry.close();

    expect(sent.single.status, 'internal_error');
    expect(sent.single.data['failure'], 'empty archive');
  });

  test('cancelled() survives a throw that carries the cancel out', () async {
    // A cancel that has to reach the caller as an exception - a folder upload
    // the user stopped - is still not a broken invariant. #636.
    final sent = await captureTransactions();
    final cancel = StateError('cancelled');

    await expectLater(
      traced<void>('file.batch', (trace) async {
        trace.cancelled();
        throw cancel;
      }),
      throwsA(same(cancel)),
    );
    await Sentry.close();

    expect(sent.single.status, 'cancelled');
  });

  test('note attaches a fact', () async {
    final sent = await captureTransactions();

    await traced('device.connect', (trace) async {
      trace.note('link', 'ble');
      trace.note('held', false);
    });
    await Sentry.close();

    expect(sent.single.data['link'], 'ble');
    expect(sent.single.data['held'], isFalse);
  });

  test('a noted string is scrubbed, a number is left alone', () async {
    // §6: everything sent goes through the scrubber. A count or a flag cannot
    // carry a filename, so only strings are touched - rewriting a number's
    // type would change what the operation means.
    final sent = await captureTransactions();

    await traced('file.transfer', (trace) async {
      trace.note('path', r'C:\Users\Myte\card.nfc');
      trace.note('bytes', 4096);
    });
    await Sentry.close();

    // Both rules land: the home becomes `~`, and the filename goes too.
    expect(sent.single.data['path'], r'~\<name>.nfc');
    expect(sent.single.data['bytes'], 4096);
  });

  test('count reports the total, not each occurrence', () async {
    // §2 asks for this by name: an upload restarts after auto-reconnect, so
    // the duration alone says nothing about what happened.
    final sent = await captureTransactions();

    await traced('file.transfer', (trace) async {
      trace.count('restarts');
      trace.count('restarts');
      trace.count('restarts');
    });
    await Sentry.close();

    expect(sent.single.data['restarts'], 3);
  });

  test('a nested traced is a child span, not a second transaction', () async {
    // How `file.batch` contains `file.transfer` without the inner one escaping
    // as an operation of its own.
    final sent = await captureTransactions();

    await traced('file.batch', (_) async {
      await traced('file.transfer', (_) async {});
    });
    await Sentry.close();

    expect(sent, hasLength(1), reason: 'one transaction');
    expect(sent.single.name, 'file.batch');
    expect(sent.single.childOperations, ['file.transfer']);
  });

  test('one that only overlaps another is its own transaction', () async {
    // The app installs queued behind the first, #771. As a child, the second
    // was not counted, and arrived as `deadline_exceeded` when the first ended
    // before it.
    final sent = await captureTransactions();
    final first = Completer<void>();
    final second = Completer<void>();

    final a = traced('app.install', (_) => first.future);
    final b = traced('app.install', (_) => second.future);
    first.complete();
    await a;
    second.complete();
    await b;
    await Sentry.close();

    expect(sent.map((t) => t.name), ['app.install', 'app.install']);
    expect(sent.map((t) => t.status), ['ok', 'ok']);
    expect(sent.expand((t) => t.childOperations), isEmpty);
  });

  test('a screen that is loading does not take it as a child', () async {
    // `SentryNavigatorObserver` binds the screen to the scope for its first
    // seconds, and an operation started in them was a part of the screen.
    final sent = await captureTransactions();
    final screen = Sentry.startTransaction(
      'root /',
      'ui.load',
      bindToScope: true,
    );

    await traced('device.connect.auto', (_) async {});
    expect(Sentry.getSpan(), same(screen), reason: 'the scope is left alone');
    await screen.finish();
    await Sentry.close();

    expect(sent.map((t) => t.name), ['device.connect.auto', 'root /']);
  });

  test('what an operation leaves running does not nest in it', () async {
    // A listener made while connecting keeps that zone for the whole session.
    final sent = await captureTransactions();
    late final Future<void> Function() later;

    await traced('device.connect', (_) async {
      later = Zone.current.bindCallback(
        () => traced('app.install', (_) async {}),
      );
    });
    await later();
    await Sentry.close();

    expect(sent.map((t) => t.name), ['device.connect', 'app.install']);
  });

  test('past the span limit a child is dropped, not sent by itself', () async {
    // Otherwise each file past the limit would be a transaction of its own.
    // #636
    final sent = await captureTransactions(maxSpans: 2);

    await traced('file.batch', (_) async {
      for (var i = 0; i < 5; i++) {
        await traced('file.transfer', (_) async {});
      }
    });
    await Sentry.close();

    expect(sent.map((t) => t.name), ['file.batch']);
    expect(sent.single.childOperations, hasLength(2));
  });

  group('a request', () {
    late List<SentryTransaction> sent;

    setUp(() async {
      SharedPreferences.setMockInitialValues(answeredYes);
      sent = await captureTransactions();
      await wireSinks();
    });

    test('belongs to the operation that made it', () async {
      // Two at once: the scope holds the first, and the second makes it.
      final gate = Completer<void>();

      final first = traced('firmware.install', (_) => gate.future);
      await traced('app.install', (_) async => _request());
      gate.complete();
      await first;
      await Sentry.close();

      expect(
        {for (final t in sent) t.name: t.childOperations},
        {
          'app.install': ['http.client'],
          'firmware.install': isEmpty,
        },
      );
    });

    test('made outside of any goes under the one on the scope', () async {
      await traced('app.install', (_) async => Zone.root.run(_request));
      await Sentry.close();

      expect(sent.single.childOperations, ['http.client']);
    });
  });

  // There the SDK's own transport is what sends a report, so its `finish` ends
  // when Sentry has answered, or when a network that swallows packets gives up.
  for (final platform in [TargetPlatform.windows, TargetPlatform.linux]) {
    test('on ${platform.name} the caller does not wait for Sentry', () async {
      debugDefaultTargetPlatformOverride = platform;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      SharedPreferences.setMockInitialValues(answeredYes);
      final transport = _LateTransport();
      final sent = await captureTransactions(transport: transport);
      addTearDown(transport.answer);
      await wireSinks();

      await expectLater(
        traced<void>(
          'device.connect.auto',
          (_) async => throw StateError('out of range'),
        ).timeout(_soon),
        throwsStateError,
      );
      // One straight after another, which is when the first is still ending.
      await () async {
        for (final name in ['assembler.sdk', 'assembler.toolchain']) {
          await traced(name, (_) async => Zone.root.run(_request));
        }
        await traced('firmware.install', (_) async {
          await traced('firmware.dfu', (_) async {});
        });
      }().timeout(_soon);
      transport.answer();
      await settleTransactions(sent, 4);

      expect(
        {for (final t in sent) t.name: t.childOperations},
        {
          'device.connect.auto': isEmpty,
          // One that has ended does not keep the scope from the next.
          'assembler.sdk': ['http.client'],
          'assembler.toolchain': ['http.client'],
          'firmware.install': ['firmware.dfu'],
        },
      );
      expect(sent, hasLength(4), reason: 'firmware.install is sent once');
    });
  }

  test('with no hub at all it still runs the body and returns', () async {
    // Every local build and every other test file. `startTransaction` on an
    // unconfigured hub hands back a no-op span, so there is no second code
    // path here - which is the point.
    await Sentry.close();
    var ran = false;
    final value = await traced('device.connect', (trace) async {
      ran = true;
      trace.note('link', 'usb');
      trace.count('restarts');
      trace.failed();
      return 'done';
    });

    expect(ran, isTrue);
    expect(value, 'done');
  });

  test('with no hub a throw still reaches the caller', () async {
    await Sentry.close();
    await expectLater(
      traced<void>('device.connect', (_) async => throw StateError('nope')),
      throwsA(isA<StateError>()),
    );
  });
}
