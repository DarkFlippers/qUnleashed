import 'package:flutter/material.dart';

import '../../../../components/filelist/sync_progress_bar.dart';
import '../../../../services/localization/l10n.dart';
import '../../../../theme/theme.dart';
import '../controller.dart';

/// How far the transfer [files] is running has come, with its cancel button.
/// Built again by whoever listens to [files].
class TransferBar extends StatelessWidget {
  const TransferBar({super.key, required this.files, required this.label});

  final FileManagerController files;
  final String label;

  @override
  Widget build(BuildContext context) {
    final cancelling = files.cancelRequested;
    return SyncProgressBar(
      icon: files.transferIsUpload
          ? Icons.upload_rounded
          : Icons.download_rounded,
      label: cancelling ? context.l10n.fmCancelling : label,
      progress: files.transferProgress,
      color: context.appColors.accent,
      onCancel: cancelling ? null : files.cancelTransfer,
    );
  }
}
