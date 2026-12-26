import 'dart:async' show TimeoutException;
import 'dart:io' show FileSystemException;

import 'package:flipperlib/flipperlib.dart';

import '../../../services/http/app_http.dart' show AppHttpException;
import 'source.dart' show FirmwareSourceException;

/// Why an install failed, as its span records it under `failure`. #752.
///
/// A short name from a fixed list and never the error's own text, which can
/// hold a file name or a server's address - ADR 0013 §6. That is why the
/// constructor is private and why nothing here keeps a string it was given:
/// what a reason is made of is this file, or the name of an enum value.
///
/// `UpdateError` and `FirmwareSourceException` cannot be built without one, so
/// a new way to fail that is written as either has a name before it compiles.
/// An exception nobody thought of arrives as [other].
final class InstallFailure {
  const InstallFailure._(this.name);

  /// The Flipper would not stage the update it was given.
  InstallFailure.refused(FlipperUpdateRefusal reason)
    : this._('refused:${reason.name}');

  /// The Flipper answered a request of the install with an error.
  ///
  /// The status it answered with and not only `storage`: a full card, a card
  /// that is not ready and one that fails to write are three things to do
  /// something about.
  InstallFailure._answered(FlipperRpcException error)
    : this._('flipper:${error.statusName}');

  final String name;

  /// The build, or the list it is looked up in, did not arrive.
  static const download = InstallFailure._('download');

  /// It arrived, and is not the file the list describes.
  static const badDownload = InstallFailure._('bad-download');

  /// The list has no build for this channel, or none for this Flipper.
  static const noBuild = InstallFailure._('no-build');

  /// The file is not an archive this app can read, or there is nothing in it.
  static const badArchive = InstallFailure._('bad-archive');

  /// The archive can be read and is missing a part, or a part is damaged.
  static const badBundle = InstallFailure._('bad-bundle');

  /// A file on the phone or the computer could not be read or written.
  static const localFile = InstallFailure._('local-file');

  /// The connection ended, or the app gave it up, for no reason named below.
  static const linkLost = InstallFailure._('link-lost');

  /// The USB port went away while nothing was being written to it: the cable,
  /// or a Flipper that restarted.
  static const usbRemoved = InstallFailure._('usb-removed');

  /// The USB port did not take what was written to it: the Flipper had stopped
  /// reading, or the port went away meanwhile. The error does not say which.
  static const usbWrite = InstallFailure._('usb-write');

  /// The Flipper is connected and did not answer in time.
  static const noAnswer = InstallFailure._('no-answer');

  /// The user ended the connection. Not a failure: `FirmwareInstaller.install`
  /// reports it as an operation that was called off. Only while the connection
  /// was up - one that had dropped by then is what ended the install.
  static const disconnected = InstallFailure._('cancelled');

  static const recoveryDriverMissing = InstallFailure._(
    'recovery:driver-missing',
  );
  static const recoveryAccessDenied = InstallFailure._(
    'recovery:access-denied',
  );
  static const recoveryPermissionDenied = InstallFailure._(
    'recovery:permission-denied',
  );
  static const recoveryNotFound = InstallFailure._('recovery:not-found');
  static const recoveryFlashFailed = InstallFailure._('recovery:flash-failed');
  static const recoveryOther = InstallFailure._('recovery:other');

  /// None of the above, which is worth looking up in the log.
  static const other = InstallFailure._('other');

  /// The reason [error] stands for, when it ended an install over [client].
  ///
  /// By type where flipperlib throws one. A connection that ended carries a
  /// sentence flipperlib wrote, so those are told apart by it.
  static InstallFailure of(Object error, FlipperClient client) =>
      switch (error) {
        FirmwareSourceException(:final failure) => failure,
        // An answer such as 404. A server that cannot be reached is a
        // `FirmwareDownloadException`, which the installer catches itself.
        AppHttpException() => download,
        TimeoutException() => noAnswer,
        FlipperRpcException() => InstallFailure._answered(error),
        // ArchiveException is one of these, and so is what the gzip decoder
        // throws for a file that ends early.
        FormatException() => badArchive,
        FileSystemException() => localFile,
        _ => _ofText('$error', isLinkDrop: client.isLinkDropError(error)),
      };

  static InstallFailure _ofText(String text, {required bool isLinkDrop}) {
    // The desktop transport's sentence, and Android's two. A test holds these
    // to what flipperlib writes, as it does those below. Ahead of the check
    // for a lost link, which does not know the bare desktop one: a request
    // that was being written when the port failed gets the port's own error.
    if (text.contains('Serial write failed') ||
        text.contains('USB write failed') ||
        text.contains('USB write timed out')) {
      return usbWrite;
    }
    if (!isLinkDrop) return other;
    // The reasons `FlipperClient` ends a session with.
    if (text.endsWith('Disconnected: disconnect requested')) {
      return disconnected;
    }
    if (text.endsWith('Disconnected: usb removed')) return usbRemoved;
    return linkLost;
  }

  /// The reason a recovery stopped: [failure], or what [error] says when the
  /// host was not what stood in the way.
  static InstallFailure ofRecovery(DfuHostFailure failure, String error) =>
      switch (failure) {
        DfuHostFailure.driverMissing => recoveryDriverMissing,
        DfuHostFailure.accessDenied => recoveryAccessDenied,
        DfuHostFailure.permissionDenied => recoveryPermissionDenied,
        // flipperlib's `recovery_runner.dart` throws both as a `StateError`,
        // and only its text crosses from the isolate it runs in.
        DfuHostFailure.other when error.contains('DFU device not found') =>
          recoveryNotFound,
        DfuHostFailure.other when error.contains('Failed to flash') =>
          recoveryFlashFailed,
        DfuHostFailure.other => recoveryOther,
      };

  @override
  String toString() => name;
}
