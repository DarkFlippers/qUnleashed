import 'package:flipperlib/flipperlib.dart' show RecoveryStep;

import 'install_failure.dart';

sealed class UpdateState {
  const UpdateState();

  /// Whether the install is still under way, rather than not started or over.
  bool get isRunning => switch (this) {
    UpdateFetching() ||
    UpdateDownloading() ||
    UpdateVerifying() ||
    UpdateUploading() ||
    UpdateStarting() ||
    UpdateInstalling() ||
    UpdateRecovering() ||
    UpdateWaitingForReconnect() => true,
    UpdateIdle() ||
    UpdateDone() ||
    UpdateError() ||
    UpdateDownloadFailed() => false,
  };
}

class UpdateIdle extends UpdateState {
  const UpdateIdle();
}

class UpdateFetching extends UpdateState {
  const UpdateFetching();
}

class UpdateDownloading extends UpdateState {
  const UpdateDownloading(this.progress);
  final double progress;
}

class UpdateVerifying extends UpdateState {
  const UpdateVerifying(
    this.progress, {
    this.fileIndex = 0,
    this.fileCount = 0,
  });

  /// On the same scale as [UpdateUploading.progress]: the two take turns, file
  /// by file, and share a bar.
  final double progress;
  final int fileIndex;
  final int fileCount;
}

class UpdateUploading extends UpdateState {
  const UpdateUploading(
    this.progress, {
    this.fileIndex = 0,
    this.fileCount = 0,
  });

  /// How much of the whole build is on the Flipper, by size, counting the files
  /// that were there already. Not of the file [fileIndex] alone, which made the
  /// bar start over with each.
  final double progress;
  final int fileIndex;
  final int fileCount;
}

class UpdateStarting extends UpdateState {
  const UpdateStarting({this.alreadyOnFlipper = false});

  /// Every file of the build was already on the Flipper's SD card with the
  /// same md5, so nothing was uploaded. The firmware never deletes
  /// `/ext/update/<dir>` after an install - `update_operation_disarm` removes
  /// only the `/ext/.fupdate` pointer, and the updater's cleanup only what
  /// `/ext/Manifest` lists - so this is what reinstalling a build, or going
  /// back to one installed before, usually looks like.
  final bool alreadyOnFlipper;
}

class UpdateInstalling extends UpdateState {
  const UpdateInstalling();
}

class UpdateRecovering extends UpdateState {
  const UpdateRecovering(this.step, this.progress);

  final RecoveryStep step;
  final double progress;
}

class UpdateWaitingForReconnect extends UpdateState {
  const UpdateWaitingForReconnect();
}

class UpdateDone extends UpdateState {
  const UpdateDone();
}

class UpdateError extends UpdateState {
  const UpdateError(this.message, this.failure);

  /// What the user is told. Most are in their language, but an error nobody
  /// worded is its own text, and it may name a file.
  final String message;

  /// What a report is told.
  final InstallFailure failure;
}

/// The build, or the list of versions it is looked up in, could not be fetched
/// from [host], so nothing was sent to the Flipper.
///
/// Apart from [UpdateError] because it is the one the user can act on from the
/// card - another network, a VPN, a file - and the card keeps it rather than
/// only flashing it past in a toast. Kept for as long as that, it carries the
/// server rather than a sentence, which would stay in the language it was
/// written in. #687.
class UpdateDownloadFailed extends UpdateState {
  const UpdateDownloadFailed(this.host, {this.reinstallOf});

  final String host;

  /// The version on the Flipper, when it was being installed again; null for
  /// an install of anything else. The button fills it in.
  ///
  /// Under NO UPDATE this is what tells a reinstall that failed, which has to
  /// say so, from another build that failed and is no longer the question.
  final String? reinstallOf;
}
