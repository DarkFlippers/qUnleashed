// The ID that names a Windows or Linux install in reports - #698.
//
// Android, iOS and macOS get one from the native SDK; sentry-native's binding
// gives the Dart side none. `Telemetry.start`'s half - that it reads the ID
// only where it is needed and puts it on the hub it brought up - is in
// `telemetry_lifecycle_test.dart`, beside the `build()` fixture it needs.
import 'dart:io';

import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/services/logging.dart' show KeptLevel;
import 'package:qunleashed/services/telemetry/install_id.dart';
import 'package:qunleashed/services/telemetry/options.dart';
import 'package:qunleashed/services/telemetry/scrub_event.dart';
import 'package:sentry_flutter/sentry_flutter.dart';

import 'kept_lines.dart';
import 'native_install_id.dart';
import 'sentry_capture.dart';

void main() {
  setUp(recordKeptLines);
  tearDown(() => debugDefaultTargetPlatformOverride = null);

  test('only Windows and Linux carry the ID from Dart', () {
    // Their native SDK gives the Dart side none. On Android, iOS and macOS a
    // user set from Dart would replace the native one, so every install
    // already counted would be counted again as new. Fuchsia has no native
    // SDK and is not shipped.
    for (final platform in TargetPlatform.values) {
      debugDefaultTargetPlatformOverride = platform;
      expect(
        installIdNeeded,
        platform == TargetPlatform.windows || platform == TargetPlatform.linux,
        reason: '$platform',
      );
    }
  });

  group("reading sentry-native's ID", () {
    test('is line 1 of the file sentry-native writes', () async {
      final path = nativeDatabase(nativeIdFile);

      expect(await readNativeInstallId(path), nativeId);
      expect(keptLines, isEmpty, reason: 'a read that worked says nothing');
    });

    test('a file with the UUID alone is read too', () async {
      // sentry-native's own reader accepts the UUID with nothing after it when
      // the DSN has no public key (`tail.len == 0` and an empty key in
      // `sentry_database.c`); this reader ignores line 2, so it accepts it
      // either way.
      expect(await readNativeInstallId(nativeDatabase(nativeId)), nativeId);
    });

    test('with no path it reads sentry-native\'s own default folder', () async {
      // The SDK was given no path, so it used `.sentry-native` in the
      // working directory, and that is where the file is.
      final requested = <String>[];
      // Built outside the override: `File()` consults `createFile` itself,
      // so building it inside would recurse.
      final file = File('${nativeDatabase(nativeId)}/installation_id');

      final id = await IOOverrides.runZoned(
        () => readNativeInstallId(null),
        createFile: (path) {
          requested.add(path);
          return file;
        },
      );

      expect(id, nativeId);
      expect(requested, ['.sentry-native/installation_id']);
    });

    test('a file written after the read began is still read', () async {
      // On Windows 10 runs sentry-native's init on a worker and returns
      // before it is done, so on a first launch the file comes later.
      final folder = nativeDatabase(null);

      final read = readNativeInstallId(folder);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      File('$folder/installation_id').writeAsStringSync(nativeIdFile);

      expect(await read, nativeId);
      expect(keptLines, isEmpty, reason: 'a read that worked says nothing');
    });

    test('a missing file is no ID, and says so at caught', () async {
      expect(
        await readNativeInstallId(
          nativeDatabase(null),
          patience: Duration.zero,
        ),
        isNull,
      );
      expect(keptAbout('no sentry-native install id'), isNotEmpty);
      expect(keptLevels, everyElement(KeptLevel.caught));
    });

    test('a file in another shape is no ID, and says which', () async {
      // A sentry-native bump that changes the format must not put something
      // else on every report as the user.
      for (final contents in [
        'not-a-uuid',
        '',
        nativeId.toUpperCase(),
        'x$nativeId',
      ]) {
        clearKeptLines();

        expect(
          await readNativeInstallId(nativeDatabase(contents)),
          isNull,
          reason: '"$contents"',
        );
        expect(
          keptAbout('does not start with a UUID'),
          isNotEmpty,
          reason: '"$contents"',
        );
        expect(keptLevels, everyElement(KeptLevel.caught));
      }
    });
  });

  group('on a report', () {
    // Through a real hub and the production scrubbers, because the user is
    // applied from the scope when a report is captured: a test of the scope
    // alone would pass with a scrubber that dropped it. The scrubbers rewrite
    // the event in place, and what they produce depends only on the event and
    // not on when they run, so running them on what was captured gives what
    // `beforeSend` would have sent.
    test('an error carries the ID as its user, and nothing else', () async {
      final events = (await captureSignals()).events;

      await nameInstall(nativeId);
      await Sentry.captureMessage('[Test] something failed');
      await Sentry.close();

      // The whole map, so anything `nameInstall` or the scrubber added beside
      // the ID fails it. The IP is the options block's: this hub is not built
      // from it, and `sendDefaultPii` is pinned in the lifecycle test.
      expect(scrubEvent(events.single).toJson()['user'], {'id': nativeId});
    });

    test('so does a transaction', () async {
      final transactions = await captureTransactions();

      await nameInstall(nativeId);
      await Sentry.startTransaction('ext-read', 'storage.read').finish();
      await Sentry.close();

      expect(scrubTransaction(transactions.single).toJson()['user'], {
        'id': nativeId,
      });
    });
  });
}
