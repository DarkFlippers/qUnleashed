import '../../../services/localization/l10n.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;

import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart';
import 'package:flipperlib/flipperlib.dart';
import 'package:flutter/foundation.dart';

import '../../../services/connection/link_service.dart';
import '../../../services/flipper_activity.dart';
import '../../../services/exists_on_flipper.dart';
import '../../../services/guarded.dart';
import '../../../services/progress_throttle.dart';
import '../../../services/storage/paths.dart' show kFirmwareTempPrefix;
import '../../../services/telemetry/traced.dart';
import 'install_failure.dart';
import 'source.dart';
import 'update_state.dart';
import '../../../services/logging.dart';

const _tag = '[FirmwareInstaller]';
const _remoteRoot = '/ext/update';

/// The installer's running commentary, tagged.
///
/// Commentary only. [LogService.info] is not kept and folds out of a release
/// build, so a failure that has to survive one says so at its own call site
/// rather than coming through here - which is why this helper does not carry
/// the level for every site in the file.
void _log(String msg) => LogService.info('$_tag $msg');

class FirmwareInstaller {
  const FirmwareInstaller._();

  /// Flashes [source] onto the Flipper that is in play when this is called.
  ///
  /// Declared as one task, so the directory it makes, every file it uploads,
  /// the md5 checks between them and the command that finally starts the update
  /// all reach that same Flipper. Warm sessions let the user switch devices
  /// without the link dropping, and before this the second half of a firmware
  /// went wherever they switched to - onto a Flipper holding the first half of
  /// nothing, told to install it.
  ///
  /// Nothing here gives up when the user switches. Half a firmware is worse
  /// than an old one, so a flash that has begun finishes where it began; what a
  /// switch changes is only which screen is entitled to show its progress, and
  /// that is `FirmwareUpdateTracker`'s job.
  ///
  /// Flashes [source], and hands back the state it ended on.
  ///
  /// Returned as well as published through [onState], because the two answer
  /// different questions: the stream is what the screen follows, and the
  /// return is what the caller acts on afterwards.
  ///
  /// Four outcomes reach a caller - [UpdateDone], [UpdateError],
  /// [UpdateDownloadFailed] and [UpdateWaitingForReconnect], the last being a
  /// DFU flash the user has to power-cycle out of. Which of them happened used
  /// to be knowable only by inspecting the last state the button had seen, and
  /// that worked solely because `UpdateWaitingForReconnect` is terminal: one
  /// trailing emission anywhere and #118's latch came back silently, with every
  /// test still green. #132.
  ///
  /// A failure of the install arrives as one of the two failed outcomes. The
  /// temp directory is made before the try that sees to that, so a full disk or
  /// an unwritable temp path still throws, and the button's catch around this
  /// call is for that.
  ///
  /// Timed as one operation - ADR 0013 §2 - and timed from **outside**
  /// `runTask`, so the span covers the wait in the request queue as well as
  /// the install. The user is waiting for both, and a background-priority task
  /// behind a long file listing is exactly the case where the two differ.
  ///
  /// `trace.failed()` rather than a throw, because a failed install is an
  /// outcome here and not an exception. Without that call every one of them
  /// would be a successful transaction, which is worse than none - a real
  /// duration with a false verdict.
  ///
  /// `outcome` carries the state's type and `failure` its [InstallFailure].
  /// The error text goes to neither: it is what the user is shown, and it may
  /// name a file.
  static Future<UpdateState> install({
    required FirmwareSource source,
    required FlipperClient client,
    required void Function(UpdateState) onState,
  }) => traced('firmware.install', (trace) async {
    trace.note('source', source.isRemote ? 'remote' : 'local');
    final UpdateState state;
    try {
      state = await client.activity.run(
        FlipperWork.firmwareUpdate,
        () => client.runTask(
          FlipperRequestPriority.background,
          () => _install(
            source: source,
            client: client,
            onState: onState,
            trace: trace,
          ),
        ),
      );
    } catch (e) {
      // The temp directory, which is made before anything is caught.
      trace.failed(InstallFailure.of(e, client).name);
      rethrow;
    }
    trace.note('outcome', state.runtimeType.toString());
    switch (state) {
      case UpdateError(failure: InstallFailure.disconnected):
        trace.cancelled();
      case UpdateError(:final failure):
        trace.failed(failure.name);
      case UpdateDownloadFailed():
        trace.failed(InstallFailure.download.name);
      default:
        break;
    }
    return state;
  });

  static Future<UpdateState> _install({
    required FirmwareSource source,
    required FlipperClient client,
    required void Function(UpdateState) onState,
    required TraceScope trace,
  }) async {
    final tempDir = io.Directory.systemTemp.createTempSync(kFirmwareTempPrefix);
    // The wait for the Flipper to come back happens after this directory is
    // gone: an install runs for as long as it runs - half an hour on a large
    // firmware - and an unpacked bundle has no business sitting on disk for
    // it.
    FlipperDevice? awaitReturnOf;
    // Read before the download: a connection that drops during it is waited
    // for below. It used to turn the install into a recovery, which looked for
    // a Flipper in DFU mode and found none.
    final recovery = !client.isConnected;
    try {
      if (source.isRemote) onState(const UpdateFetching());

      final downloadThrottle = ProgressThrottle();
      final archivePath = await source.resolveArchive(tempDir.path, (p) {
        if (downloadThrottle.shouldEmit(p)) onState(UpdateDownloading(p));
      });

      final extracted = await _extractFlat(archivePath);
      if (extracted.dirName == null || extracted.files.isEmpty) {
        return _report(
          onState,
          UpdateError(
            l10n.firmwareErrorEmptyArchive,
            InstallFailure.badArchive,
          ),
        );
      }

      if (recovery) {
        // Noted here, so that a recovery is told from an install whether it
        // works or not. Its failures and an install's have nothing in common.
        trace.note('recovery', true);
        // Awaited rather than returned straight: the catch below is what
        // turns a throw into an UpdateError, and a future handed back
        // unawaited leaves the try before it can.
        return await _installViaDfu(extracted.files, onState);
      }

      final remoteDir = '$_remoteRoot/${extracted.dirName}';
      _log('archive root: ${extracted.dirName}; remote dir: $remoteDir');

      if (await _sizeOnFlipper(client, _remoteRoot) == null) {
        await _makeFolder(client, _remoteRoot);
      }
      await _makeFolder(client, remoteDir);

      final files = extracted.files;
      String? manifestPath;
      final uploadThrottle = ProgressThrottle();
      // How many went up and how long asking for the md5s took. A build the
      // Flipper already holds - a reinstall, a switch back to an earlier
      // version, a retry - uploads nothing, and the md5 pass is then all there
      // is between the download and the start; it was never measured (#614).
      // Noted on the way out, so an install that failed partway still says
      // how far it got.
      var uploaded = 0;
      final totalBytes = files.fold(0, (sum, f) => sum + f.data.length);
      var doneBytes = 0;
      final checking = Stopwatch();
      final link = client.bindCurrentSession().device?.link;
      if (link != null) trace.note('link', link.name);
      trace.note('files', files.length);

      try {
        for (var i = 0; i < files.length; i++) {
          final f = files[i];
          final flipperPath = '$remoteDir/${f.name}';
          if (f.name == 'update.fuf') manifestPath = flipperPath;

          double progress(double sent) => totalBytes == 0
              ? 0
              : (doneBytes + sent * f.data.length) / totalBytes;

          onState(
            UpdateVerifying(
              progress(0),
              fileIndex: i + 1,
              fileCount: files.length,
            ),
          );
          checking.start();
          final kept = await _isOnFlipper(client, flipperPath, f, trace);
          checking.stop();
          if (kept) {
            _log('keeping ${f.name}: md5 matches (${f.md5})');
            doneBytes += f.data.length;
            continue;
          }

          _log('uploading ${f.name} (${f.data.length}B)');
          uploadThrottle.reset();
          void report(double sent) => onState(
            UpdateUploading(
              progress(sent),
              fileIndex: i + 1,
              fileCount: files.length,
            ),
          );
          report(0);
          await _untilSent(
            () => client.storageWriteChunked(
              flipperPath,
              f.data,
              // A build's resources take longer over Bluetooth than the
              // connection lasts for many, and one restart was all they had:
              // the second drop ended the install. #750.
              persistent: true,
              onRestart: () => trace.count('restarts'),
              onProgress: (p) {
                if (uploadThrottle.shouldEmit(p)) report(p);
              },
            ),
          );
          doneBytes += f.data.length;
          uploaded++;
        }
      } finally {
        trace.note('uploaded', uploaded);
        trace.note('md5_ms', checking.elapsedMilliseconds);
      }

      if (manifestPath == null) {
        return _report(
          onState,
          UpdateError(l10n.firmwareErrorNoManifest, InstallFailure.badBundle),
        );
      }

      _log('starting update: $manifestPath');
      onState(UpdateStarting(alreadyOnFlipper: uploaded == 0));
      final target = client.bindCurrentSession().device;
      final request = UpdateRequest(updateManifest: manifestPath);
      await _ask(client, () => client.runUpdate(request));

      // Over USB the Flipper is followed through the install: it switches its
      // USB controller off to reboot into the updater, and the port coming
      // back is the signal to take the link again. Over BLE it is the user's
      // call — the radio comes back whenever the install is done, and only
      // they know when to reach for it.
      awaitReturnOf = (target?.isUsb ?? false) ? target : null;
      if (awaitReturnOf == null) {
        return _report(onState, const UpdateDone());
      }
      onState(const UpdateInstalling());
    } on FlipperUpdateRefusedException catch (e) {
      // Nothing was flashed, and the exception carries no stack - the session
      // fails a request without one - so the reason is the whole record. #617.
      final line = '$_tag the Flipper refused the update: $e';
      if (source.isRemote && !_isTheFlippersOwn(e.reason)) {
        // A package from the feed was checked against its sha256 where the
        // feed gives one, every file on the card either matched the archive's
        // md5 or was just uploaded from it, and the target is the app's
        // choice: a refusal of the package itself is most likely a broken
        // release or the wrong pick, and every user installing it meets it.
        LogService.error(line);
      } else {
        // The card, the internal storage and a file the user picked are
        // theirs: kept for a report, not raised.
        LogService.caught(line);
      }
      return _report(
        onState,
        UpdateError(_refusalMessage(e), InstallFailure.of(e, client)),
      );
    } on FirmwareDownloadException catch (e, st) {
      // The user's network, at the level the list of versions failing the
      // same way has. The cause is only here: the UI is given the server.
      LogService.warn('$_tag update failed: ${LogService.describe(e, st)}');
      return _report(onState, UpdateDownloadFailed(e.host));
    } catch (e, st) {
      // error rather than the commentary helper: UpdateError hands the UI a
      // message and no stack, so this is the only place the stack for
      // a flash that died mid-write exists at all - and that is the one
      // failure in this app most worth reproducing from a bug report.
      final failure = InstallFailure.of(e, client);
      final line = '$_tag update failed: $e\n$st';
      if (failure == InstallFailure.disconnected) {
        // The user's own doing, so there is nothing to look into.
        LogService.caught(line);
      } else {
        LogService.error(line);
      }
      return _report(
        onState,
        UpdateError(_messageFor(failure) ?? e.toString(), failure),
      );
    } finally {
      try {
        tempDir.deleteSync(recursive: true);
      } catch (e) {
        // An extracted firmware bundle is tens to hundreds of megabytes, and
        // a cleanup that fails leaves all of it in the system temp directory
        // for good. It accumulates per install, the user feels it as disk
        // pressure, and nothing connects it back to this app. #119.
        LogService.warn('$_tag could not remove ${tempDir.path}: $e');
      }
    }

    // Only reached when the install bound a USB device: every other path has
    // returned by now, which is what lets this end in one outcome rather than
    // a second nullable check.
    final target = awaitReturnOf;
    await LinkService.instance.awaitUsbReturn(target);
    _log('${target.name} is back');
    return _report(onState, const UpdateDone());
  }

  /// What the user can do about [failure], or null when it takes the error's
  /// own words to say.
  static String? _messageFor(InstallFailure failure) => switch (failure) {
    InstallFailure.noAnswer => l10n.firmwareErrorNoAnswer,
    InstallFailure.linkLost ||
    InstallFailure.usbRemoved ||
    InstallFailure.usbWrite => l10n.firmwareErrorLinkLost,
    _ => null,
  };

  /// Publishes [state] and hands it back, so a terminal state is named once
  /// rather than built twice.
  static UpdateState _report(
    void Function(UpdateState) onState,
    UpdateState state,
  ) {
    onState(state);
    return state;
  }

  /// Whether [reason] is about the Flipper's own storage rather than the
  /// package: the SD card's file system, or the internal flash. Exhaustive, so
  /// a reason flipperlib adds is a choice made here rather than an error by
  /// default.
  static bool _isTheFlippersOwn(FlipperUpdateRefusal reason) =>
      switch (reason) {
        FlipperUpdateRefusal.pointerNotWritten ||
        FlipperUpdateRefusal.pointerMismatch ||
        FlipperUpdateRefusal.internalStorageFull => true,
        FlipperUpdateRefusal.manifestPathInvalid ||
        FlipperUpdateRefusal.manifestNotFound ||
        FlipperUpdateRefusal.manifestInvalid ||
        FlipperUpdateRefusal.stageMissing ||
        FlipperUpdateRefusal.stageCorrupted ||
        FlipperUpdateRefusal.targetMismatch ||
        FlipperUpdateRefusal.manifestOutdated ||
        FlipperUpdateRefusal.unspecified => false,
      };

  /// What to tell the user about an update the Flipper would not stage.
  ///
  /// Grouped by what the user can do about it rather than one sentence per
  /// reason: four reasons mean a file of the package is missing or fails its
  /// check on the card, and the fifth, a manifest path the updater does not
  /// accept, is never returned today. Trying again uploads any whose md5 no longer
  /// matches the archive, which mends a copy damaged on the card but not a
  /// package that was wrong to begin with - hence the other build. The log
  /// line keeps the reason itself.
  static String _refusalMessage(FlipperUpdateRefusedException e) =>
      switch (e.reason) {
        FlipperUpdateRefusal.manifestPathInvalid ||
        FlipperUpdateRefusal.manifestNotFound ||
        FlipperUpdateRefusal.manifestInvalid ||
        FlipperUpdateRefusal.stageMissing ||
        FlipperUpdateRefusal.stageCorrupted => l10n.firmwareRefusedDamaged,
        FlipperUpdateRefusal.pointerNotWritten ||
        FlipperUpdateRefusal.pointerMismatch => l10n.firmwareRefusedSdCard,
        FlipperUpdateRefusal.targetMismatch => l10n.firmwareRefusedTarget,
        FlipperUpdateRefusal.manifestOutdated => l10n.firmwareRefusedOutdated,
        FlipperUpdateRefusal.internalStorageFull =>
          l10n.firmwareRefusedInternalFull,
        FlipperUpdateRefusal.unspecified => l10n.firmwareRefusedOther(e.code),
      };

  /// Waits for [client] to come back after a recovery flash.
  ///
  /// True if it did, false if it did not - a bad cable, a device that needs a
  /// manual power cycle, or a flash that left it unable to boot. The deadline
  /// is a return value rather than an exception because it is an outcome of
  /// the recovery, not a fault in the wait: whoever called has a transitional
  /// state to leave either way.
  ///
  /// It lives here rather than in the button because the state being waited
  /// out is the one this class enters - see the `UpdateWaitingForReconnect`
  /// below, which is the only place it is ever emitted. The button was just
  /// where the waiting happened to be written. #118.
  ///
  /// Not [FlipperClient.waitForRpcSession], which has the same shape and is
  /// not the same question. That one ends early on a terminal disconnect and
  /// requires a live transport, both right for a session that faulted and
  /// should come back - and both wrong here, where the device has just been
  /// flashed, is deliberately gone, and has to re-enumerate before any
  /// transport exists. It would report a brick the moment the old link died.
  static Future<bool> awaitReconnect(
    FlipperClient client, {
    Duration timeout = const Duration(seconds: 30),
  }) async {
    if (client.isConnected) return true;
    // The subscription is owned rather than left to `firstWhere`, because
    // `Future.timeout` times out the future and cannot reach the work behind
    // it: every recovery that ran out of time used to leave a listener on a
    // broadcast stream that lives as long as the client. Owning it also means
    // a stream that ends or errors is an outcome this can name, instead of
    // `firstWhere` raising a bare `StateError` for a closed stream.
    final done = Completer<bool>();
    void finish(bool back) {
      if (!done.isCompleted) done.complete(back);
    }

    final sub = client.connectionStream.listen(
      (_) {
        if (client.isConnected) finish(true);
      },
      // An error does not end a broadcast stream, so the reconnect can still
      // arrive: this is recorded and the wait runs on to the deadline. Ending
      // it here would turn one spurious error into a reported brick.
      onError: (Object e, StackTrace st) => LogService.warn(
        '$_tag reconnect wait saw a stream error: '
        '${LogService.describe(e, st)}',
      ),
      // The link ending says nothing about the device, and it ends
      // milliseconds after the flash rather than half a minute later - so
      // reporting a brick would be a guess written into the log as a fact, on
      // the most consequential screen in the app. Asking the client is the
      // only honest answer left, and it is only worth a line when the answer
      // is no: a device that came back quietly is a success, not a warning.
      onDone: () {
        if (!done.isCompleted && !client.isConnected) {
          LogService.warn('$_tag reconnect wait ended without an answer');
        }
        finish(client.isConnected);
      },
    );
    try {
      return await done.future.timeout(timeout);
    } on TimeoutException catch (e, st) {
      // error, not the commentary helper: the device was flashed and did not
      // come back, which is the worst outcome this app produces. Before #118
      // this exception was caught and dropped, so the one session most worth
      // reading a bug report about held nothing at all.
      LogService.error(
        '$_tag device did not reconnect after recovery: '
        '${LogService.describe(e, st)}',
      );
      return false;
    } finally {
      // Cancelled but not awaited. Releasing the listener is the whole reason
      // this owns the subscription; when that teardown finishes is nobody's
      // business, and the answer is already in hand. Awaiting it also wedged
      // the wait under the widget-test clock, where the cancel future did not
      // resolve inside a pump.
      //
      // Guarded all the same: a teardown that throws would otherwise arrive as
      // an unlabelled [uncaught] in the middle of an install. #23
      unawaited(guarded('[Installer] release state listener', sub.cancel));
    }
  }

  /// Timed as its own operation — ADR 0013 §2 names DFU separately from the
  /// install it is reached from.
  ///
  /// Called from inside `firmware.install`, so it arrives as its **child
  /// span**: was the install slow, and was it slow because it fell back to DFU.
  ///
  /// `trace.failed()` for the same reason as its caller: every fault here
  /// returns an [UpdateError] rather than throwing.
  static Future<UpdateState> _installViaDfu(
    List<_UpdateFile> files,
    void Function(UpdateState) onState,
  ) => traced('firmware.dfu', (trace) async {
    final state = await _dfu(files, onState);
    trace.note('outcome', state.runtimeType.toString());
    if (state is UpdateError) trace.failed(state.failure.name);
    return state;
  });

  static Future<UpdateState> _dfu(
    List<_UpdateFile> files,
    void Function(UpdateState) onState,
  ) async {
    final byName = {for (final f in files) f.name: f};
    _log('DFU recovery; bundle files: ${byName.keys.join(', ')}');

    final fuf = _parseFuf(byName['update.fuf']?.data);
    final firmwareName = fuf?.firmware ?? 'firmware.dfu';
    final firmware = byName[firmwareName];
    if (firmware == null) {
      return _report(
        onState,
        UpdateError(
          l10n.firmwareErrorNoBinary(firmwareName),
          InstallFailure.badBundle,
        ),
      );
    }
    if (fuf == null) {
      return _report(
        onState,
        UpdateError(l10n.firmwareErrorBadManifest, InstallFailure.badBundle),
      );
    }
    final obError = fuf.optionBytesError;
    if (obError != null) {
      return _report(onState, UpdateError(obError, InstallFailure.badBundle));
    }
    final radio = fuf.radio == null ? null : byName[fuf.radio!];
    _log(
      'DFU files: firmware=$firmwareName(${firmware.data.length}B) '
      'radio=${fuf.radio}(${radio?.data.length ?? 0}B) '
      'manifest radioAddr=0x${(fuf.radioAddress ?? 0).toRadixString(16)} '
      '(unused: target is derived from SFSA, as in qFlipper) '
      'obRef=${fuf.obReference?.length} '
      'obCompare=${fuf.obCompareMask?.length} '
      'obWrite=${fuf.obWriteMask?.length}',
    );

    final request = RecoveryRequest(
      firmwareDfu: Uint8List.fromList(firmware.data),
      radioBin: radio == null ? null : Uint8List.fromList(radio.data),
      obReference: fuf.obReference!,
      obCompareMask: fuf.obCompareMask!,
      obWriteMask: fuf.obWriteMask!,
    );

    onState(const UpdateUploading(0));
    final done = Completer<void>();
    UpdateError? failed;
    final sub = runRecovery(request).listen(
      (message) {
        switch (message) {
          case RecoveryProgress(:final step, :final percent):
            onState(_dfuProgressState(step, percent));
          case RecoveryLog(:final message, :final level):
            // Recovery runs in a spawned isolate, so LogService's statics are
            // not the ones the runner can reach - this port is the only way
            // anything it saw crosses back. _log is commentary by contract
            // and folds out of a release build, which for the four lines
            // marked warning is the whole of the report: a radio stack that
            // did not flash still ends in RecoveryDone, by design, and the
            // button lands on "recovered". #119.
            switch (level) {
              case RecoveryLogLevel.progress:
                _log('DFU: $message');
              case RecoveryLogLevel.warning:
                LogService.warn('$_tag DFU: $message');
            }
          case RecoveryDone():
            if (!done.isCompleted) done.complete();
          case RecoveryFailed(:final error, failure: final reason):
            // Recorded here because it cannot be recorded where it happened:
            // recovery runs in a spawned isolate, and flipperlib's log sink is
            // a static, so none of its own error logging reaches this one.
            // What crosses the port is the outcome, and without this a failed
            // flash leaves nothing behind in a build that prints nothing.
            LogService.error('[DFU] recovery failed ($reason): $error');
            failed = UpdateError(
              _dfuFailureMessage(reason, error),
              InstallFailure.ofRecovery(reason, error),
            );
            if (!done.isCompleted) done.complete();
        }
      },
      onError: (Object e, StackTrace st) {
        LogService.error('[DFU] recovery stream failed: $e\n$st');
        failed = UpdateError(
          '$e',
          InstallFailure.ofRecovery(DfuHostFailure.other, '$e'),
        );
        if (!done.isCompleted) done.complete();
      },
    );
    await done.future;
    await sub.cancel();

    return _report(onState, failed ?? const UpdateWaitingForReconnect());
  }

  static String _dfuFailureMessage(DfuHostFailure failure, String error) {
    return switch (failure) {
      DfuHostFailure.driverMissing => l10n.firmwareErrorDfuDriverMissing,
      DfuHostFailure.accessDenied => l10n.firmwareErrorDfuAccessDenied,
      DfuHostFailure.permissionDenied => l10n.firmwareErrorDfuPermissionDenied,
      DfuHostFailure.other => error,
    };
  }

  static UpdateState _dfuProgressState(RecoveryStep step, double percent) {
    return UpdateRecovering(step, (percent / 100).clamp(0.0, 1.0));
  }

  static _Fuf? _parseFuf(List<int>? data) {
    if (data == null) return null;
    final text = String.fromCharCodes(data);
    String? firmware;
    String? radio;
    int? radioAddress;
    Uint8List? obReference;
    Uint8List? obCompareMask;
    Uint8List? obWriteMask;
    for (final raw in const LineSplitter().convert(text)) {
      final line = raw.trim();
      if (line.isEmpty || line.startsWith('#')) continue;
      final i = line.indexOf(':');
      if (i < 0) continue;
      final key = line.substring(0, i).trim();
      final value = line.substring(i + 1).trim();
      switch (key) {
        case 'Firmware':
          firmware = value;
        case 'Radio':
          radio = value;
        case 'Radio address':
          radioAddress = _parseLeAddress(value);
        case 'OB reference':
          obReference = _parseHexBytes(value);
        case 'OB mask':
          obCompareMask = _parseHexBytes(value);
        case 'OB write mask':
          obWriteMask = _parseHexBytes(value);
      }
    }
    return _Fuf(
      firmware: firmware,
      radio: radio,
      radioAddress: radioAddress,
      obReference: obReference,
      obCompareMask: obCompareMask,
      obWriteMask: obWriteMask,
    );
  }

  static int? _parseLeAddress(String value) {
    final bytes = _parseHexBytes(value);
    if (bytes == null || bytes.isEmpty) return null;
    var result = 0;
    for (var i = bytes.length - 1; i >= 0; i--) {
      result = (result << 8) | bytes[i];
    }
    return result;
  }

  static Uint8List? _parseHexBytes(String value) {
    final tokens = value.split(RegExp(r'\s+')).where((t) => t.isNotEmpty);
    final bytes = <int>[];
    for (final t in tokens) {
      final b = int.tryParse(t, radix: 16);
      if (b == null) return null;
      bytes.add(b & 0xFF);
    }
    return bytes.isEmpty ? null : Uint8List.fromList(bytes);
  }

  static Future<({String? dirName, List<_UpdateFile> files})> _extractFlat(
    String archivePath,
  ) => compute(_extractFlatIsolate, archivePath);

  static ({String? dirName, List<_UpdateFile> files}) _extractFlatIsolate(
    String archivePath,
  ) {
    final archive = _readArchive(io.File(archivePath).readAsBytesSync());

    String? dirName;
    final files = <_UpdateFile>[];

    for (final f in archive.files) {
      if (!f.isFile) continue;
      final parts = f.name.split('/').where((p) => p.isNotEmpty).toList();
      if (parts.length < 2) continue;
      // The archive root is later joined onto `/ext/update` as a directory on
      // the device, so a relative segment here would walk out of it.
      if (parts.first == '.' || parts.first == '..') continue;
      dirName ??= parts.first;
      if (parts.first != dirName) continue;
      final basename = parts.last;
      final content = f.content as List<int>;
      files.add(
        _UpdateFile(
          basename,
          content,
          md5.convert(content).toString().toLowerCase(),
        ),
      );
    }

    return (dirName: dirName, files: files);
  }

  /// The archive in a firmware file: a `.tgz`, or the plain `.tar` that Safari
  /// on a Mac makes of a downloaded one by default.
  ///
  /// Told apart by their content, because the name does not have to match it.
  /// `verify` is what refuses a file that is neither: without it a web page
  /// decodes to files with pieces of the page for names. #734.
  static Archive _readArchive(Uint8List bytes) {
    final isGzip = bytes.length > 1 && bytes[0] == 0x1F && bytes[1] == 0x8B;
    final tar = isGzip ? GZipDecoder().decodeBytes(bytes) : bytes;
    return TarDecoder().decodeBytes(tar, verify: true);
  }

  /// How many times the connection may drop during one question, and be back
  /// each time, before the install gives up.
  static const int _maxDrops = 3;

  /// Runs [request] again for as long as its time runs out before it is sent.
  ///
  /// A file that something else in the app is sending holds the link, and the
  /// request waits behind it. That says nothing about the Flipper.
  static Future<T> _untilSent<T>(Future<T> Function() request) async {
    while (true) {
      try {
        return await request();
      } on FlipperUnsentTimeoutException catch (e) {
        _log('the link was busy, asking again: $e');
      }
    }
  }

  /// Asks the Flipper for something, again after each dropped connection that
  /// came back, and [tries] times when no answer comes: one can get lost on a
  /// link that is up.
  ///
  /// Throws when the Flipper does not answer, or the connection ended for
  /// good, and nothing may be sent after that. A check that failed used to
  /// count as "the file is not there", and the upload that followed went to a
  /// Flipper that was not reading: it took no more than its buffers hold, the
  /// write failed, and the install ended with a lost connection. #751.
  static Future<T> _ask<T>(
    FlipperClient client,
    Future<T> Function() question, {
    int tries = 2,
  }) async {
    for (var unanswered = 0, drops = 0; ;) {
      try {
        return await _untilSent(question);
      } on TimeoutException {
        if (++unanswered == tries) rethrow;
      } catch (e) {
        if (!client.isLinkDropError(e) || ++drops > _maxDrops) rethrow;
        _log('the connection dropped, waiting for it: $e');
        if (!await client.waitForRpcSession(client.reconnectWindow)) rethrow;
      }
    }
  }

  static Future<int?> _sizeOnFlipper(FlipperClient client, String path) =>
      _ask(client, () => sizeOnFlipper(client, path));

  /// Whether [file] is on the Flipper at [path] already.
  ///
  /// Compares the sizes first. That is answered at once, and what an upload
  /// that broke off leaves behind is shorter than the file: its md5 is the
  /// long wait that a retry does not need.
  static Future<bool> _isOnFlipper(
    FlipperClient client,
    String path,
    _UpdateFile file,
    TraceScope trace,
  ) async {
    final size = file.data.length;
    try {
      if (await _sizeOnFlipper(client, path) != size) return false;
      final md5 = await _ask(
        client,
        () => _md5OnFlipper(client, path, size, trace),
        tries: 1,
      );
      return md5 == file.md5;
    } on FlipperRpcException catch (e) {
      // Uploaded instead, so the install goes on. Per file at info, after
      // ADR 0013's ruling on the archive sync's per-file md5 line; the
      // count on the span is the tally.
      _log('could not check $path, uploading it: $e');
      return false;
    }
  }

  /// The md5 of the [size] bytes at [path], or null when only the answer got
  /// lost.
  static Future<String?> _md5OnFlipper(
    FlipperClient client,
    String path,
    int size,
    TraceScope trace,
  ) async {
    try {
      final batch = await client.storageMd5sum(
        Md5sumRequest(path: path),
        timeout: _md5Limit(size),
      );
      return batch.items.firstOrNull?.md5sum.trim().toLowerCase();
    } catch (e) {
      // So that a check that failed does not read in `md5_ms` as one that was
      // slow.
      trace.count('md5_failed');
      if (e is! TimeoutException || e is FlipperUnsentTimeoutException) rethrow;
      // A Flipper that answers this is free to take the file. One that does
      // not has to be left alone, and this throws for it.
      _log('md5 check $path was not answered: $e');
      await _sizeOnFlipper(client, path);
      return null;
    }
  }

  /// How long the Flipper has to compute the md5 of [size] bytes.
  ///
  /// By the size, because the time is: it reads the whole file from its card,
  /// 512 bytes at a time. The limit was a minute for any file, and a healthy
  /// Flipper needs most of that for a build's resources - one that needed a
  /// little more was given up on, still computing. #751.
  static Duration _md5Limit(int size) =>
      Duration(seconds: 30 + size ~/ (64 * 1024));

  /// Makes [path] on the device, tolerating the one failure that is not one.
  ///
  /// A directory that is already there is the ordinary case and says nothing.
  /// Everything else the Flipper can answer - a read-only /ext, a full card, no
  /// card at all - is a reason the upload two steps later fails with a
  /// confusing write error, and the two used to be indistinguishable. #119.
  static Future<void> _makeFolder(FlipperClient client, String path) async {
    try {
      await _ask(client, () => client.storageMkdir(MkdirRequest(path: path)));
    } on FlipperRpcStorageExistException {
      return;
    } on FlipperRpcException catch (e) {
      LogService.warn('$_tag could not create $path: $e');
    }
  }
}

class _UpdateFile {
  _UpdateFile(this.name, this.data, this.md5);
  final String name;
  final List<int> data;
  final String md5;
}

class _Fuf {
  _Fuf({
    this.firmware,
    this.radio,
    this.radioAddress,
    this.obReference,
    this.obCompareMask,
    this.obWriteMask,
  });

  final String? firmware;
  final String? radio;
  final int? radioAddress;
  final Uint8List? obReference;
  final Uint8List? obCompareMask;
  final Uint8List? obWriteMask;

  String? get optionBytesError {
    const size = OptionBytes.sizeBytes;
    if (obReference?.length != size) {
      return l10n.firmwareErrorObReference;
    }
    if (obCompareMask?.length != size) {
      return l10n.firmwareErrorObMask;
    }
    if (obWriteMask?.length != size) {
      return l10n.firmwareErrorObWriteMask;
    }
    return null;
  }
}
