import 'dart:async';
import 'dart:io' show FileSystemException;

import 'package:flipperlib/flipperlib.dart' hide DateTime, File;
// Not exported, and what a transport throws: only `isLinkDropError` is meant to
// know the type.
import 'package:flipperlib/src/transport/transport.dart'
    show FlipperTransportError;
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/devices/firmware/directory.dart';
import 'package:qunleashed/pages/devices/firmware/install_failure.dart';
import 'package:qunleashed/pages/devices/firmware/source.dart';
import 'package:qunleashed/services/http/app_http.dart';

import 'source_code.dart';

/// The name an install's span gets for each error that can end one. #752.
///
/// Against the real `FlipperClient.isLinkDropError`. Several reasons are read
/// out of sentences flipperlib writes, so the last test holds those to its
/// source: a reword over there would turn a reason into another one without
/// anything saying so.
void main() {
  final client = FlipperClient();

  String nameOf(Object error) => InstallFailure.of(error, client).name;

  /// The error a request gets when the session ends for [reason].
  Object ended(Object reason) => StateError('Disconnected: $reason');

  group('an error that ended an install', () {
    final serialWrite = FlipperTransportError(
      'Serial write failed: write returned 0 at offset 512',
    );
    final cases = <String, (Object, String)>{
      'an answer that did not come': (TimeoutException('rpc'), 'no-answer'),
      'the desktop port refusing a write': (serialWrite, 'usb-write'),
      'the session that ended with it': (ended(serialWrite), 'usb-write'),
      'the Android port refusing a write': (
        FlipperTransportError('Android USB write failed (512 bytes): gone'),
        'usb-write',
      ),
      'the Android port not answering a write': (
        FlipperTransportError(
          'Android USB write timed out (512 bytes); port presumed dead',
        ),
        'usb-write',
      ),
      'a cable that was pulled out': (ended('usb removed'), 'usb-removed'),
      'a Bluetooth link that dropped': (ended('BLE disconnected'), 'link-lost'),
      'a transport that is gone': (
        StateError('No active transport'),
        'link-lost',
      ),
      'a disconnect the user asked for': (
        ended('disconnect requested'),
        'cancelled',
      ),
      'a full SD card': (
        FlipperRpcStorageInternalException(
          Main(commandStatus: CommandStatus.ERROR_STORAGE_INTERNAL),
        ),
        'flipper:ERROR_STORAGE_INTERNAL',
      ),
      'an update the Flipper would not start': (
        FlipperUpdateRefusedException(
          Main(
            commandStatus: CommandStatus.ERROR_INVALID_PARAMETERS,
            systemUpdateResponse: UpdateResponse(
              code: UpdateResponse_UpdateResultCode.TargetMismatch,
            ),
          ),
        ),
        'refused:targetMismatch',
      ),
      'a file that is no archive': (
        const FormatException('Filter error, bad data'),
        'bad-archive',
      ),
      'a file on this side that cannot be read': (
        const FileSystemException('Cannot open file', '/home/me/fw.tgz'),
        'local-file',
      ),
      'a build that is not on the server': (
        AppHttpException(404, 'https://example.com/fw.tgz'),
        'download',
      ),
      'a list with nothing usable in it': (
        FirmwareDirectoryUnreadable.one('document: not an object'),
        'bad-list',
      ),
      'a channel with no build': (
        const FirmwareSourceException('No version', InstallFailure.noBuild),
        'no-build',
      ),
      'anything else': (StateError('a new one'), 'other'),
    };
    cases.forEach((what, expected) {
      final (error, name) = expected;
      test('$what is $name', () => expect(nameOf(error), name));
    });
  });

  group('a recovery that stopped', () {
    final cases = <String, (DfuHostFailure, String, String)>{
      'no driver': (
        DfuHostFailure.driverMissing,
        'libusb: not supported',
        'recovery:driver-missing',
      ),
      'no access': (
        DfuHostFailure.accessDenied,
        'libusb: access',
        'recovery:access-denied',
      ),
      'no permission': (
        DfuHostFailure.permissionDenied,
        'denied',
        'recovery:permission-denied',
      ),
      'no Flipper': (
        DfuHostFailure.other,
        'Bad state: DFU device not found within 15s',
        'recovery:not-found',
      ),
      'a flash that failed': (
        DfuHostFailure.other,
        'Bad state: Failed to flash firmware',
        'recovery:flash-failed',
      ),
      'a radio flash that failed': (
        DfuHostFailure.other,
        'Bad state: Failed to flash radio stack',
        'recovery:flash-failed',
      ),
      'anything else': (
        DfuHostFailure.other,
        'Bad state: something',
        'recovery:other',
      ),
    };
    cases.forEach((what, expected) {
      final (failure, error, name) = expected;
      test('$what is $name', () {
        expect(InstallFailure.ofRecovery(failure, error).name, name);
      });
    });
  });

  // The error's own text can hold a file name or an address, and it is what
  // this list is here to keep out of a report.
  test('no reason repeats the text of an error', () {
    const secret = 'my-own-name';
    for (final error in <Object>[
      TimeoutException(secret),
      const FormatException(secret),
      const FileSystemException(secret, secret),
      StateError(secret),
      StateError('Disconnected: $secret'),
      StateError('Serial write failed: $secret'),
      FlipperTransportError(secret),
      Exception(secret),
    ]) {
      expect(nameOf(error), isNot(contains(secret)), reason: '$error');
    }
    for (final failure in DfuHostFailure.values) {
      expect(
        InstallFailure.ofRecovery(failure, secret).name,
        isNot(contains(secret)),
      );
    }
  });

  group('flipperlib still writes', () {
    const sentences = {
      'client/client.dart': [
        "teardownLocked('disconnect requested')",
        "teardownLocked('usb removed')",
      ],
      'session/session.dart': [r"StateError('Disconnected: $reason')"],
      'transport/usb/link.dart': ["'Serial write failed: "],
      'transport/usb/android.dart': [
        "'Android USB write failed (",
        "'Android USB write timed out (",
      ],
      'dfu/recovery_runner.dart': [
        "'DFU device not found within ",
        "'Failed to flash firmware'",
        "'Failed to flash radio stack'",
      ],
    };
    sentences.forEach((path, expected) {
      for (final sentence in expected) {
        test(sentence, () {
          SourceCode('lib/modules/flipperlib/lib/src/$path').at(sentence);
        });
      }
    });
  });
}
