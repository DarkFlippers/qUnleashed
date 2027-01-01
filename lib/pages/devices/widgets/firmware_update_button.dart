import 'package:file_picker/file_picker.dart';
import 'package:flipperlib/flipperlib.dart';
import 'package:flutter/material.dart';

import '../../../services/connection/link_service.dart';
import '../../../services/localization/l10n.dart';
import '../../../services/logging.dart';
import '../../../components/config.dart';
import '../../../components/dialogs/confirm.dart';
import '../../../components/dialogs/connection.dart';
import '../../../theme/theme.dart';
import '../../../components/notification.dart';
import '../../../components/progress_button.dart';
import '../../../services/storage/picker_memory.dart';
import '../device_scope.dart';
import '../firmware/directory.dart';
import '../firmware/install_failure.dart';
import '../firmware/installer.dart';
import '../firmware/matcher.dart';
import '../firmware/source.dart';
import '../firmware/update_state.dart';
import '../firmware/update_tracker.dart';
import '../models/device_info.dart';
import 'install_link_dialog.dart';

class FirmwareUpdateButton extends StatefulWidget {
  const FirmwareUpdateButton({
    super.key,
    required this.entry,
    required this.fetchState,
    required this.latestVersion,
    required this.deviceVersion,
    required this.deviceInfo,
    required this.selectedChannelId,
    required this.selectedVariant,
    required this.client,
    required this.links,
    this.onRetry,
    @visibleForTesting this.install,
  });

  final FirmwareEntry entry;

  /// What the firmware directory is doing. See [FirmwareFetchState].
  final FirmwareFetchState fetchState;

  final String? latestVersion;
  final String? deviceVersion;
  final Map<String, String> deviceInfo;
  final String selectedChannelId;
  final UnleashedVariant selectedVariant;
  final FlipperClient client;

  /// Where a cable the Flipper is plugged in with is found, and opened when the
  /// user picks it for the install.
  final LinkService links;

  /// Fetches the firmware directory again, after [fetchState] says the network
  /// failed, and completes once that attempt is over - at once, when a fetch
  /// is already in flight and its answer is the one coming.
  ///
  /// With one, such a failure with no version to offer turns the button into
  /// RETRY - on any channel but custom, which keeps its INSTALL. Without one -
  /// the changelog page, which is handed a snapshot of the card's state and
  /// would not see the retry land - and for an answer the app could not read,
  /// the button is a disabled CAN'T CHECK. Either way the link under it
  /// installs from a file.
  final Future<void> Function()? onRetry;

  /// Stands in for [FirmwareInstaller.install].
  ///
  /// For tests, and a constructor argument rather than a static so nothing can
  /// replace the flasher process-wide: the widget under test gets its own and
  /// no other instance is touched. The state the failure path below exists to
  /// leave - `UpdateWaitingForReconnect` - is emitted only from the DFU
  /// recovery path, which runs a real flash over FFI, so there is no other way
  /// to reach it from a test.
  @visibleForTesting
  final Future<UpdateState> Function({
    required FirmwareSource source,
    required FlipperClient client,
    required void Function(UpdateState) onState,
  })?
  install;

  @override
  State<FirmwareUpdateButton> createState() => _FirmwareUpdateButtonState();
}

class _FirmwareUpdateButtonState extends State<FirmwareUpdateButton> {
  final FirmwareUpdateTracker _tracker = FirmwareUpdateTracker.instance;

  /// The Flipper this button is speaking about: the one on screen, not the one
  /// an update is running on. They differ exactly while the user has switched
  /// away from a flash in progress, and then this button is about the device
  /// they switched to and must offer that device's own choices.
  ///
  /// The uid is the client's and not [FirmwareUpdateButton.deviceInfo]'s: the
  /// changelog page has a copy of that from when it was opened, and the
  /// Flipper on screen can be another one since.
  FlipperRef get _flipper => (
    deviceId: widget.client.scopedDeviceId,
    uid: DeviceInfoReader.hardwareUid(widget.client.deviceInfoWatchSnapshot),
  );

  /// What the flash ended as, for the button that was on screen to see it.
  ///
  /// Only a running update needs to survive a device switch, and only that goes
  /// into the tracker. An outcome does not: once the flash is over the device
  /// itself is the answer - it reboots, reports its new firmware, and the
  /// ordinary comparison takes over - so keeping outcomes in the shared tracker
  /// would leave a "done" sitting on the button for the rest of the run.
  ///
  /// The exception is [UpdateDownloadFailed], which the tracker keeps instead,
  /// and this only when there is no device id: see [_onState].
  UpdateState? _outcome;

  UpdateState? get _updateState =>
      _tracker.stateFor(_flipper, widget.entry.shortName, inDfu: _dfuOnly) ??
      _outcome;

  bool get _installingOther => _tracker.isInstallingOther(
    _flipper,
    widget.entry.shortName,
    inDfu: _dfuOnly,
  );

  static bool _isOutcome(UpdateState state) =>
      state is UpdateDone ||
      state is UpdateError ||
      state is UpdateDownloadFailed;

  /// The last install on this Flipper, when it was of this firmware and did not
  /// download. Starting another clears it.
  UpdateDownloadFailed? get _failedDownload => switch (_updateState) {
    final UpdateDownloadFailed failed => failed,
    _ => null,
  };

  String? _inlineMessage;

  bool _dfuPresent = false;

  @override
  void initState() {
    super.initState();
    _tracker.addListener(_onTrackerChanged);
  }

  @override
  void dispose() {
    _tracker.removeListener(_onTrackerChanged);
    super.dispose();
  }

  void _onTrackerChanged() {
    if (mounted) setState(() {});
  }

  late QAppColors _colors;

  Color get _activeColor => widget.entry.colors.primary;
  Color get _inactiveColor => _colors.textMuted;

  bool get _isCustom => widget.selectedChannelId == kCustomFirmwareChannelId;

  bool get _dfuOnly => !widget.client.isConnected && _dfuPresent;

  InstallAction _installAction() => FirmwareMatcher(
    entry: widget.entry,
    latestVersion: widget.latestVersion,
    deviceVersion: widget.deviceVersion,
    deviceInfo: widget.deviceInfo,
    selectedChannelId: widget.selectedChannelId,
    selectedVariant: widget.selectedVariant,
  ).resolve();

  /// Whether an install is running on this Flipper: of this firmware or of
  /// another, and over this connection or over its other one.
  bool get _inProgress =>
      (_updateState?.isRunning ?? false) || _installingOther;

  @override
  Widget build(BuildContext context) {
    _colors = context.appColors;
    _dfuPresent = DeviceScope.of(context).dfuPresent;
    if (_updateState is UpdateWaitingForReconnect &&
        widget.client.isConnected) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _finishRecovery());
    }
    final state = _resolve();
    final progress = _progressFor(state);
    final borderColor = state.color;
    final fillColor = progress?.color ?? borderColor;
    final isIndeterminate = progress != null && progress.value == null;

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      child: Column(
        children: [
          ProgressButton(
            text: context.l10n.capitals(state.label),
            color: borderColor,
            progressColor: fillColor,
            progress: isIndeterminate ? null : progress?.value,
            indeterminate: isIndeterminate,
            onPressed: (state.enabled && !_starting)
                ? (state.retries ? _retry : _onPressed)
                : null,
            textStyle: ProgressButton.defaultTextStyle.copyWith(
              color: QAppColors.onColorFor(borderColor),
            ),
          ),
          Padding(
            padding: EdgeInsets.fromLTRB(4, 4, 4, state.link == null ? 12 : 0),
            child: Text(
              state.description,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w400,
                color: _colors.textMuted,
              ),
            ),
          ),
          // Links rather than the button: installing what is already there,
          // or a file while a server cannot be used, is the exception, and the
          // button keeps what most people came for - the answer NO UPDATE, the
          // RETRY that may yet get one, or the install once more. #614, #627,
          // #687.
          if (state.link case final link?)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: TextButton(
                onPressed: _starting ? null : link.onTap,
                style: TextButton.styleFrom(
                  foregroundColor: _activeColor,
                  visualDensity: VisualDensity.compact,
                  textStyle: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                child: Text(link.label),
              ),
            ),
        ],
      ),
    );
  }

  // True from the moment the handler is entered until the tracker has a state
  // of its own.
  //
  // _inProgress cannot do this job: it is derived from the tracker, which only
  // learns about an update at _tracker.publish() - and on the custom-archive
  // branch, which the file link reaches too, that is *after* an await on a
  // native file picker. For the picker's
  // whole lifetime the button stayed enabled and this handler re-entrant, so
  // two picks ran two concurrent FirmwareInstaller.install calls: interleaved
  // storageWriteChunked into the same /ext/update/<dir>, and two runUpdate
  // commands. The remote branch has no such gap, because everything before
  // publish() there is synchronous.
  //
  // Part of the button's enabled condition as well as the handler's guard, so a
  // second click is refused rather than silently doing nothing. The links
  // under the button read it too.
  bool _starting = false;

  /// The least time a retry that fails shows CHECKING before RETRY comes
  /// back. One that brings an answer shows it as soon as it lands.
  ///
  /// Offline, a lookup fails within milliseconds - often inside the frame the
  /// press drew. Without this, RETRY would go back to RETRY with nothing on
  /// screen in between: a press that looked as though it had done nothing.
  /// #627.
  static const _retryShownFor = Duration(milliseconds: 600);

  /// True while a retry this button started is in flight, or still inside
  /// [_retryShownFor].
  bool _retrying = false;

  /// Fetches the directory again, showing CHECKING until the answer is in.
  ///
  /// What the last install ended as stays: a failure with no version already
  /// resolves to the base state, whatever the fetch is doing, and a version
  /// that comes back changes the card's key for this button, which replaces
  /// this State.
  ///
  /// The inline message goes. A repair from the file link in DFU that did not
  /// bring the Flipper back leaves "power-cycle it and try again", which a
  /// toast said too, standing in for the server's reason under RETRY - where
  /// a press fetches the list rather than trying the repair again. After a
  /// press the reason is back, and says what the press was about. A repair
  /// that worked leaves no message to clear: the Flipper's version arrives,
  /// the card keys this button on it, and the new State starts with none.
  ///
  /// The guard is for two presses inside one frame: the button is disabled
  /// from the frame after the first.
  Future<void> _retry() async {
    final retry = widget.onRetry;
    if (retry == null || _retrying) return;
    setState(() {
      _retrying = true;
      _inlineMessage = null;
    });
    try {
      await Future.wait([retry(), Future<void>.delayed(_retryShownFor)]);
    } finally {
      if (mounted) setState(() => _retrying = false);
    }
  }

  /// Starts the install, after [confirm] says yes - or, without one and over
  /// Bluetooth, after [InstallLinkDialog] has an answer. A reinstall has a
  /// question of its own ([_confirmReinstall]) and usually nothing to upload.
  ///
  /// The question is asked inside the guard, so the guard holds for as long as
  /// the question is open.
  Future<void> _onPressed({
    Future<bool> Function()? confirm,
    bool fromFile = false,
  }) async {
    if (_inProgress || _starting) return;
    setState(() => _starting = true);
    try {
      var overUsb = false;
      if (confirm != null) {
        if (!await confirm()) return;
      } else if (widget.client.connectedDevice?.isBle ?? false) {
        final link = await InstallLinkDialog.show(context, widget.links);
        if (link == null) return;
        overUsb = link == FlipperLink.usb;
      }
      if (!mounted) {
        // Said for the reason a dropped file pick is, in [_startUpdate]: the
        // card replaces this State when the Flipper reconnects or a new
        // version arrives, and the question stays open over that.
        LogService.warn(
          '[Firmware] the button was gone before its question was answered; '
          'nothing was installed',
        );
        return;
      }
      await _startUpdate(fromFile: fromFile, overUsb: overUsb);
    } finally {
      // Only when still mounted: nothing reads _starting once the State is
      // gone, and setState after dispose throws.
      if (mounted) setState(() => _starting = false);
    }
  }

  /// Installs the selected channel's build again, once asked - offered only
  /// while that build is the one installed.
  ///
  /// The same path as the button: a remote source for the selected channel,
  /// behind the same `_starting` guard. What spares the upload is not here -
  /// the installer keeps every file whose md5 the Flipper already has, and a
  /// build installed before is usually still in `/ext/update`.
  Future<void> _confirmReinstall() => _onPressed(
    confirm: () => QConfirmDialog.show(
      context,
      title: l10n.fwuReinstallTitle(widget.latestVersion ?? ''),
      message: l10n.fwuReinstallMessage,
      confirmLabel: l10n.fwuReinstallConfirm,
      destructive: false,
    ),
  );

  /// Installs an archive the user picks, on a channel that is not custom -
  /// offered while the list of versions cannot be fetched or read, and once a
  /// build could not be downloaded.
  ///
  /// The custom channel's path, without moving the selection to it: choosing
  /// a channel is remembered across launches, and the next one, with the
  /// server back, should still be on the channel the user had. #627.
  Future<void> _installFromFile() => _onPressed(fromFile: true);

  /// Starts the install: from a picked archive on the custom channel or when
  /// [fromFile] says so, otherwise the selected channel's build.
  ///
  /// With [overUsb] the app goes over from Bluetooth to the cable first. The
  /// Bluetooth link stays up behind it, as after any switch.
  Future<void> _startUpdate({
    bool fromFile = false,
    bool overUsb = false,
  }) async {
    if (!widget.client.isConnected && !_dfuPresent) {
      QNotification.show(
        context,
        message: l10n.fwuConnectFirst,
        type: QNotificationType.warning,
      );
      return;
    }

    // `notifierOf`: this is the DFU-only branch of a button press, and all it
    // does with the controller is call `setRecovering`. The `dfuPresent` read
    // this widget really depends on is the listening one in `build`. #407.
    final device = _dfuOnly ? DeviceScope.notifierOf(context) : null;

    final FirmwareSource source;
    if (_isCustom || fromFile) {
      final PlatformFile? file;
      try {
        final start = await pickerStart(PickerPlace.firmware);
        if (!mounted) {
          // Said for the reason given below, where the pick itself is dropped.
          LogService.warn(
            '[Firmware] the button was gone before the archive picker opened; '
            'nothing was written',
          );
          return;
        }
        file = await FilePicker.pickFile(
          dialogTitle: l10n.fwuPickArchiveTitle,
          type: FileType.custom,
          allowedExtensions: const ['tgz', 'gz', 'tar'],
          initialDirectory: start,
        );
      } catch (e, st) {
        // A plugin that is missing or refuses on this platform rejects here,
        // and this method is reached from a VoidCallback - so without a catch
        // the rejection is discarded and lands in the log as [uncaught] with
        // nothing naming it, while on screen the button just flicks back to
        // enabled and no dialog ever appeared. The archive browser wraps the
        // same API for the same reason.
        LogService.error(
          '[Firmware] the archive picker failed: ${LogService.describe(e, st)}',
        );
        if (!mounted) return;
        QNotification.show(
          context,
          message: l10n.fwuAborted('$e'),
          type: QNotificationType.error,
        );
        return;
      }
      // Cancelled. Genuinely nothing to report.
      if (file == null) return;
      // Separate from the cancel above, because it is not one: a file *was*
      // chosen and came back without a usable path. `PlatformFile.path` is
      // null for any URI that is not a `file:` one, which is how a Storage
      // Access Framework pick Android could not resolve to disk arrives.
      final picked = file.path;
      if (picked == null) {
        LogService.warn(
          '[Firmware] the picker returned ${file.name} with no usable path; '
          'nothing was flashed',
        );
        if (!mounted) return;
        QNotification.show(
          context,
          message: l10n.fwuAborted('no usable path'),
          type: QNotificationType.error,
        );
        return;
      }
      await rememberPickedFile(PickerPlace.firmware, picked);
      // The page can go while the picker is open too - the dialog is modal to
      // the OS, not to Flutter, so the page behind it can be navigated away or
      // rebuilt while it is open. Without this the setState
      // below throws "setState() called after dispose()" from an async gap, and
      // the flash starts anyway with nothing on screen to report it.
      if (!mounted) {
        // Said out loud: the archive was accepted and is being thrown away. If
        // the page was merely rebuilt the button is sitting there looking
        // ready, and "I picked the file and nothing happened" would otherwise
        // arrive with no line for it anywhere.
        LogService.warn(
          '[Firmware] an archive was chosen but the button was gone before the '
          'flash could start; nothing was written',
        );
        return;
      }
      source = LocalFirmwareSource(picked);
    } else {
      source = RemoteFirmwareSource(
        entry: widget.entry,
        channelId: widget.selectedChannelId,
        target: 'f7',
        variant: widget.selectedVariant,
      );
    }

    // Read before the wait, during which what this button offers can change.
    final reinstallOf = _installAction() == InstallAction.noUpdate
        ? widget.deviceVersion
        : null;

    // Taken now, because a Flipper that reconnects during the install shows no
    // version until it has said it, and the card replaces this State for that:
    // an install that failed after it told nobody. #751. Going over to the
    // cable is such a reconnect, so from there on nothing may need [context].
    final overlay = Overlay.of(context, rootOverlay: true);

    // Kept for the cable, where the Flipper has not said it yet.
    final uid = _flipper.uid;
    if (_refuseSecond(overlay)) return;
    if (overUsb) {
      if (!await _switchToUsb(overlay)) return;
      if (_refuseSecond(overlay)) return;
    }

    device?.setRecovering(true);

    // Captured before the flash starts, and used for every report it makes:
    // the progress belongs to the Flipper being written, not to whichever one
    // the user is looking at by the time a frame of it arrives.
    final here = _flipper;
    final target = (deviceId: here.deviceId, uid: here.uid ?? uid);
    if (mounted) {
      setState(() {
        _inlineMessage = null;
        _outcome = null;
      });
    }
    _tracker.publish(
      target,
      widget.entry.shortName,
      source.isRemote ? const UpdateFetching() : const UpdateUploading(0),
    );

    var waitForReconnect = false;
    try {
      final outcome = await (widget.install ?? FirmwareInstaller.install)(
        source: source,
        client: widget.client,
        onState: (state) =>
            _onState(target, state, reinstallOf: reinstallOf, overlay: overlay),
      );
      // The outcome decides this, not a prediction made at press time. It used
      // to be guarded on `_dfuOnly`, which can disagree with the path install()
      // takes by itself, and a DFU flash that was then never waited for left
      // the button disabled on RESTARTING for good. #118.
      //
      // Read from what install() returned rather than from the last state it
      // published. Both answer the same today, and only because
      // UpdateWaitingForReconnect happens to be terminal - one trailing
      // emission anywhere in install() and the latch came back with every
      // test here still green. #132.
      waitForReconnect = outcome is UpdateWaitingForReconnect;
    } catch (e, st) {
      // FirmwareInstaller.install keeps its own failures, but the temp
      // directory it creates before that try is outside it - a full disk or an
      // unwritable temp path arrives here, and used to leave the log with
      // nothing while the user got a raw toString in a toast.
      LogService.error(
        '[Firmware] install aborted: ${LogService.describe(e, st)}',
      );
      _tracker.clear(target);
      if (mounted) setState(() => _outcome = null);
      _tell(
        overlay,
        l10n.fwuAborted('$e'),
        QNotificationType.error,
        duration: _failureShown,
      );
    } finally {
      device?.setRecovering(false);
    }

    if (waitForReconnect) {
      await _completeRecoveryOnReconnect(target);
    }
  }

  /// Asked again before anything is written: while the picker or a question was
  /// open, an install can have started on this Flipper, or its uid have arrived
  /// and shown that one is running over its other connection. #747.
  bool _refuseSecond(OverlayState overlay) {
    if (!_inProgress) return false;
    _tell(overlay, l10n.fwuDescAlreadyInstalling, QNotificationType.warning);
    return true;
  }

  /// Goes over to the cable, and returns whether the app is on it now. If not,
  /// the user is told, here or by [connectLinkEntry]: they asked for an install
  /// and get none.
  ///
  /// The cable is looked up now and not when the question was answered: a file
  /// picker may have been open since, and the port may hold another Flipper.
  ///
  /// Told from [overlay], since this button may be gone by then.
  Future<bool> _switchToUsb(OverlayState overlay) async {
    final cable = widget.links.cableBesideBluetooth;
    final unreported =
        cable == null ||
        await connectLinkEntry(overlay.context, widget.links, cable);
    final device = widget.client.connectedDevice;
    if (device != null && device.isUsb && device.id == cable?.id) return true;
    LogService.warn(
      '[Firmware] USB was picked but is not in use; nothing was installed',
    );
    if (unreported) {
      _tell(
        overlay,
        l10n.fwuUsbNotConnected,
        QNotificationType.warning,
        duration: _failureShown,
      );
    }
    return false;
  }

  /// How long a notice stays that an install failed or did not start.
  static const _failureShown = Duration(seconds: 6);

  /// A notice on [overlay], for what may outlive this button.
  void _tell(
    OverlayState overlay,
    String message,
    QNotificationType type, {
    Duration duration = QNotification.defaultDuration,
  }) {
    if (!overlay.mounted) return;
    QNotification.showOn(
      overlay,
      message: message,
      type: type,
      duration: duration,
    );
  }

  Future<void> _completeRecoveryOnReconnect(FlipperRef target) async {
    final returned = await FirmwareInstaller.awaitReconnect(widget.client);
    // Asked again rather than trusting the answer alone: build() carries a
    // post-frame _finishRecovery for a device that connects without this
    // noticing, so if that has already run, accusing the hardware here would
    // overwrite fwuRecovered with fwuRecoveryNoReconnect a frame later.
    if (returned || widget.client.isConnected) {
      _finishRecovery(target);
      return;
    }
    // Cleared before the mounted check and under the key this flash published
    // with, not the device in scope now: the state lives in the tracker, which
    // outlives both this widget and the Flipper that went away, so clearing
    // the wrong key - or not clearing at all because the page had been left -
    // is the latch this branch exists to prevent.
    _tracker.clear(target);
    if (!mounted) return;
    // The transitional state has to go whatever the answer was. It renders as
    // a disabled RESTARTING button, so returning early and leaving it set - as
    // this did until #118 - is a button the user cannot press again for the
    // rest of the session, on the one path where trying again is the whole of
    // what they can do. Clearing it drops back to the base state, which says
    // what the device is actually doing and carries the message below in its
    // description slot.
    setState(() {
      _outcome = null;
      _inlineMessage = l10n.fwuRecoveryNoReconnect;
    });
    // The other failures in this widget get a six-second red toast: an aborted
    // install in _startUpdate, an UpdateError or an UpdateDownloadFailed in
    // _onState. A device that was flashed and did not come back is the worst of
    // them, and it was the only one reported in 12px muted grey.
    QNotification.show(
      context,
      message: l10n.fwuRecoveryNoReconnect,
      type: QNotificationType.error,
      duration: const Duration(seconds: 6),
    );
  }

  void _finishRecovery([FlipperRef? target]) {
    _tracker.clear(target ?? _flipper);
    if (!mounted) return;
    setState(() {
      _outcome = null;
      _inlineMessage = l10n.fwuRecovered;
    });
  }

  void _onState(
    FlipperRef target,
    UpdateState state, {
    required String? reinstallOf,
    required OverlayState overlay,
  }) {
    if (state is UpdateDownloadFailed) {
      state = UpdateDownloadFailed(state.host, reinstallOf: reinstallOf);
    }
    // Recorded whether or not this button is still on screen: the page is torn
    // down and rebuilt on every device switch, and a flash that kept reporting
    // only while its button happened to exist is how the progress used to go
    // missing.
    //
    // A failed download stays there as well, until the next install on that
    // Flipper. A block often lets the connection through and then stalls it,
    // so the wait is [AppHttp.idleDeadline] long - and choosing another variant
    // or swiping to the other firmware in that time replaces this State, after
    // which the failure reached nobody: DOWNLOAD went back to INSTALL without
    // a word. #687.
    //
    // Only there, so that no button is left with a copy of its own once
    // another has installed something - the card is still mounted under the
    // changelog page. With no id for the tracker to hold it under, it falls
    // back to [_outcome].
    final tracked =
        !_isOutcome(state) ||
        (state is UpdateDownloadFailed && target.deviceId != null);
    if (tracked) {
      _tracker.publish(target, widget.entry.shortName, state);
    } else {
      _tracker.clear(target);
    }
    final failure = switch (state) {
      UpdateDownloadFailed(:final host) => l10n.fwuDescDownloadFailed(host),
      // The user pressed Disconnect, and knows.
      UpdateError(failure: InstallFailure.disconnected) => null,
      UpdateError(:final message) => l10n.fwuFailed(message),
      _ => null,
    };
    // Without this button too, unless the tracker holds it: that one is on the
    // card of whichever button came after.
    if (failure != null && (mounted || !tracked)) {
      _tell(overlay, failure, QNotificationType.error, duration: _failureShown);
    }
    // A notice rather than the description: the starting state lasts as long
    // as one command, and over BLE the install is reported done straight
    // after it.
    if (state is UpdateStarting && state.alreadyOnFlipper) {
      _tell(overlay, l10n.fwuAlreadyOnFlipper, QNotificationType.good);
    }
    if (!mounted) return;
    setState(() {
      _inlineMessage = null;
      _outcome = tracked ? null : state;
    });
  }

  _ResolvedButtonState _resolve() {
    if (_installingOther) {
      return _ResolvedButtonState(
        label: _baseState().label,
        color: _inactiveColor,
        description: l10n.fwuDescAlreadyInstalling,
        enabled: false,
      );
    }
    final state = _updateState;
    if (state != null && state is! UpdateIdle) {
      return _resolveUpdateState(state);
    }
    return _baseState();
  }

  /// Nothing to compare yet: the directory is being fetched, a retry is still
  /// inside [_retryShownFor], or the Flipper has not said its version.
  _ResolvedButtonState _checking() => _ResolvedButtonState(
    label: l10n.fwuLabelChecking,
    color: _inactiveColor,
    description: l10n.fwuDescChecking,
    enabled: false,
  );

  /// The directory fetch failed and left no version to offer: try it again,
  /// or install from a file.
  ///
  /// A network failure offers RETRY. An answer this app could not read does
  /// not - asking again brings the same answer back, as a rule - and says so
  /// rather than sending the user after their connection. See
  /// [FirmwareFetchState.unreadable].
  ///
  /// Not the custom channel's state, which an offline launch used to land in:
  /// that one says nothing about the server. #627.
  _ResolvedButtonState _unfetched() {
    if (_retrying) return _checking();
    final unreadable = widget.fetchState == FirmwareFetchState.unreadable;
    final canRetry = widget.onRetry != null && !unreadable;
    return _ResolvedButtonState(
      label: canRetry ? l10n.commonRetry : l10n.fwuLabelCantCheck,
      color: canRetry ? _activeColor : _inactiveColor,
      description:
          _inlineMessage ??
          (unreadable
              ? l10n.fwuDescServerUnreadable
              : l10n.fwuDescServerUnreachable),
      enabled: canRetry,
      retries: canRetry,
      link: (label: l10n.fwuInstallFromFile, onTap: _installFromFile),
    );
  }

  /// No version on the selected channel, past a fetch in flight.
  ///
  /// [label] - NO FIRMWARE or NO UPDATE - is a claim about the server's list.
  /// When the fetch failed there is no list in hand to base it on - an answer
  /// this app could not read included - and saying it anyway tells someone
  /// with no network that there is nothing to install, which is the one thing
  /// nobody here knows (#118). Otherwise the list in hand is one
  /// the server gave, now or earlier and served from the disk cache, so it
  /// says there is no build; it used to say the server could not be reached
  /// all the same (#627).
  _ResolvedButtonState _noVersion(String label) {
    if (widget.fetchState.hasFailed) return _unfetched();
    return _ResolvedButtonState(
      label: label,
      color: _inactiveColor,
      description: _inlineMessage ?? l10n.fwuDescNoBuild,
      enabled: false,
    );
  }

  /// An install of the selected channel's build.
  ///
  /// After one that did not download it also says why, and offers a file as
  /// the way round it. The reason stays rather than going with its toast,
  /// because the button is what the user is looking at when they wonder why
  /// nothing happened. It is said here and nowhere else: the custom channel
  /// downloads nothing, a RETRY is about the list of versions, and a state
  /// with nothing to press has a reason of its own.
  _ResolvedButtonState _offer(String label, String description) {
    final failed = _failedDownload;
    return _ResolvedButtonState(
      label: label,
      color: _activeColor,
      description:
          _inlineMessage ??
          (failed == null
              ? description
              : l10n.fwuDescDownloadFailed(failed.host)),
      enabled: true,
      link: failed == null
          ? null
          : (label: l10n.fwuInstallFromFile, onTap: _installFromFile),
    );
  }

  _ResolvedButtonState _baseState() {
    final description = _inlineMessage;

    if (!widget.client.isConnected && !_dfuPresent) {
      return _ResolvedButtonState(
        label: l10n.fwuLabelNoConnection,
        color: _inactiveColor,
        description: description ?? l10n.fwuDescConnect,
        enabled: false,
      );
    }

    if (_isCustom) {
      return _ResolvedButtonState(
        label: l10n.fwuLabelInstall,
        color: _activeColor,
        description:
            description ??
            (_dfuOnly ? l10n.fwuDescPickDfu : l10n.fwuDescPickInstall),
        enabled: true,
      );
    }

    if (_dfuOnly) {
      if (widget.latestVersion == null) {
        // This branch comes before the CHECKING one below, so a fetch still in
        // flight has to be caught here, or it reads as NO FIRMWARE.
        if (widget.fetchState.isLoading) return _checking();
        return _noVersion(l10n.fwuLabelNoFirmware);
      }
      return _offer(l10n.fwuLabelRepair, l10n.fwuDescDfuMode);
    }

    if (widget.fetchState.isLoading || widget.deviceVersion == '-') {
      return _checking();
    }

    if (widget.latestVersion == null) {
      return _noVersion(l10n.fwuLabelNoUpdate);
    }

    return switch (_installAction()) {
      // A reinstall, of the build that is still there. NO UPDATE would answer
      // a question nobody asked, and its link is the one that just failed.
      InstallAction.noUpdate
          when _failedDownload?.reinstallOf == widget.deviceVersion =>
        _offer(l10n.fwuLabelInstall, l10n.fwuDescUpToDate),
      InstallAction.noUpdate => _ResolvedButtonState(
        label: l10n.fwuLabelNoUpdate,
        color: _inactiveColor,
        // A refresh that failed leaves the previous directory standing, so
        // the comparison behind "up to date" was made against whatever was
        // last fetched - which may be arbitrarily old. [_noVersion] goes to
        // _unfetched for the same reason; here there is a version to show, so
        // only the explanation changes.
        description:
            description ??
            switch (widget.fetchState) {
              FirmwareFetchState.unreadable => l10n.fwuDescServerUnreadable,
              FirmwareFetchState.failed => l10n.fwuDescCantCheck,
              FirmwareFetchState.ready ||
              FirmwareFetchState.loading => l10n.fwuDescUpToDate,
            },
        enabled: false,
        // Not after a failed refresh either: the install looks the channel up
        // again when it runs, so what it fetches need not be the installed
        // build.
        link: widget.fetchState.hasFailed
            ? null
            : (label: l10n.fwuReinstall, onTap: _confirmReinstall),
      ),
      InstallAction.update => _offer(l10n.fwuLabelUpdate, l10n.fwuDescNewer),
      InstallAction.install => _offer(
        l10n.fwuLabelInstall,
        l10n.fwuDescDiffers,
      ),
    };
  }

  _ResolvedButtonState _resolveUpdateState(UpdateState state) {
    return switch (state) {
      UpdateFetching() => _ResolvedButtonState(
        label: l10n.fwuLabelDownload,
        color: _activeColor,
        description: l10n.fwuDescPreparing,
        enabled: false,
      ),
      UpdateDownloading(:final progress) => _ResolvedButtonState(
        label: l10n.fwuLabelDownload,
        color: _activeColor,
        description: l10n.fwuDescDownloadingPercent(_percent(progress)),
        enabled: false,
      ),
      UpdateVerifying(:final fileIndex, :final fileCount) =>
        _ResolvedButtonState(
          label: l10n.fwuLabelChecking,
          color: _activeColor,
          description: fileCount == 0
              ? l10n.fwuDescCheckingFiles
              : l10n.fwuDescCheckingFilesCount(fileIndex, fileCount),
          enabled: false,
        ),
      UpdateUploading(:final progress, :final fileIndex, :final fileCount) =>
        _ResolvedButtonState(
          label: l10n.fwuLabelInstalling,
          color: _activeColor,
          description: fileCount == 0
              ? l10n.fwuDescInstalling
              : l10n.fwuDescInstallingPercent(
                  _percent(progress),
                  fileIndex,
                  fileCount,
                ),
          enabled: false,
        ),
      UpdateStarting() => _ResolvedButtonState(
        label: l10n.fwuLabelRunInstaller,
        color: _activeColor,
        description: l10n.fwuDescStartingUpdater,
        enabled: false,
      ),
      UpdateInstalling() => _ResolvedButtonState(
        label: l10n.fwuLabelRestarting,
        color: _activeColor,
        description: l10n.fwuDescWaitingReconnect,
        enabled: false,
      ),
      UpdateRecovering(:final step, :final progress) => _ResolvedButtonState(
        label: _recoveryLabel(step),
        color: _activeColor,
        description: _recoveryDescription(step, progress),
        enabled: false,
      ),
      UpdateWaitingForReconnect() => _ResolvedButtonState(
        label: l10n.fwuLabelRestarting,
        color: _activeColor,
        description: l10n.fwuDescWaitingReconnect,
        enabled: false,
      ),
      UpdateDone() => _baseState(),
      // Which says so itself: see [_offer].
      UpdateDownloadFailed() => _baseState(),
      UpdateError() => _afterError(),
      UpdateIdle() => _baseState(),
    };
  }

  /// What a failed install leaves the button saying.
  ///
  /// The install again, as a rule, under the base state's explanation. Not
  /// with no version on a channel that is not custom - a file install from
  /// the link is the only way to fail there: the button would start the
  /// selected channel's build, which is not there to start, so the base state
  /// stays, whatever the fetch is doing - RETRY, CHECKING, CAN'T CHECK, or
  /// NO UPDATE once a retry brings a list with nothing on this channel. The
  /// toast has already said what went wrong with the archive.
  _ResolvedButtonState _afterError() {
    final base = _baseState();
    if (widget.latestVersion == null && !_isCustom) return base;
    return _ResolvedButtonState(
      label: _installAction() == InstallAction.update
          ? l10n.fwuLabelUpdate
          : l10n.fwuLabelInstall,
      color: _activeColor,
      description: base.description,
      enabled: true,
    );
  }

  _ProgressVisual? _progressFor(_ResolvedButtonState state) {
    return switch (_updateState) {
      UpdateFetching() => _ProgressVisual(value: null, color: state.color),
      UpdateDownloading(:final progress) => _ProgressVisual(
        value: progress,
        color: state.color,
      ),
      UpdateVerifying(:final progress) || UpdateUploading(:final progress) =>
        _ProgressVisual(value: progress, color: state.color),
      UpdateStarting() => _ProgressVisual(value: null, color: state.color),
      UpdateInstalling() => _ProgressVisual(value: null, color: state.color),
      UpdateRecovering(:final step, :final progress) => _ProgressVisual(
        value: switch (step) {
          RecoveryStep.flashingRadio ||
          RecoveryStep.flashingFirmware => progress,
          _ => null,
        },
        color: state.color,
      ),
      UpdateWaitingForReconnect() => _ProgressVisual(
        value: null,
        color: state.color,
      ),
      _ => null,
    };
  }

  static String _recoveryLabel(RecoveryStep step) => switch (step) {
    RecoveryStep.settingBootMode => l10n.fwuLabelPreparing,
    RecoveryStep.flashingRadio => l10n.fwuLabelRadio,
    RecoveryStep.flashingFirmware => l10n.fwuLabelFirmware,
    RecoveryStep.correctingOptionBytes => l10n.fwuLabelFinalizing,
    RecoveryStep.restarting => l10n.fwuLabelRestarting,
  };

  /// Rounded down, so that 100% is not said before the end.
  static int _percent(double progress) =>
      (progress.clamp(0.0, 1.0) * 100).floor();

  static String _recoveryDescription(RecoveryStep step, double progress) {
    final percent = _percent(progress);
    return switch (step) {
      RecoveryStep.settingBootMode => l10n.fwuDescRecoveryPrepare,
      RecoveryStep.flashingRadio => l10n.fwuDescFlashingRadio(percent),
      RecoveryStep.flashingFirmware => l10n.fwuDescFlashingFirmware(percent),
      RecoveryStep.correctingOptionBytes => l10n.fwuDescRestoringOptionBytes,
      RecoveryStep.restarting => l10n.fwuDescRestarting,
    };
  }
}

class _ResolvedButtonState {
  const _ResolvedButtonState({
    required this.label,
    required this.color,
    required this.description,
    required this.enabled,
    this.retries = false,
    this.link,
  });

  final String label;
  final Color color;
  final String description;
  final bool enabled;

  /// A press fetches the firmware directory again rather than installing.
  final bool retries;

  /// The link under the description, if there is one: reinstalling what is
  /// on the Flipper (#614), or installing from a file (#627).
  final _Link? link;
}

typedef _Link = ({String label, VoidCallback onTap});

class _ProgressVisual {
  const _ProgressVisual({required this.value, required this.color});

  final double? value;
  final Color color;
}
