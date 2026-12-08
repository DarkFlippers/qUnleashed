import 'package:flutter/material.dart';

import '../../../components/cardlist.dart';
import '../../../services/assembler/controller.dart';
import '../../../services/localization/l10n.dart';
import '../../../theme/theme.dart';
import '../widgets/progress_panel.dart';

/// What this computer still needs before Flibler can build - the SDK and the
/// toolchain, each with its state - and one button that installs whatever is
/// missing, so that a first build does not find them one failure at a time.
///
/// Shown only while something is missing, or being installed from here.
/// Nothing while [AssemblerController.status] is null, which it is until a
/// read of it has succeeded; a read that fails later keeps the state before
/// it, so this shows that state rather than nothing.
class FliblerSetupCard extends StatelessWidget {
  const FliblerSetupCard({
    super.key,
    required this.assembler,
    required this.onInstall,
    required this.onOpenConsole,
  });

  final AssemblerController assembler;

  /// Installs what is missing: [AssemblerController.installMissing], and
  /// whatever the page says once it is done.
  final VoidCallback onInstall;
  final VoidCallback onOpenConsole;

  /// What each part downloads, as fliblerSdkSize and fliblerToolchainDownload
  /// say on the settings page: change them together. Without an SDK the
  /// toolchain is judged against ufbt's fallback version, so the sum can be
  /// off by the toolchain either way.
  static const int sdkMegabytes = 22;
  static const int toolchainMegabytes = 340;

  @override
  Widget build(BuildContext context) {
    final status = assembler.status;
    if (status == null || (status.isReady && !assembler.settingUp)) {
      return const SizedBox.shrink();
    }
    final l10n = context.l10n;
    final toolchain = status.toolchain;
    final megabytes =
        (status.sdkDeployed ? 0 : sdkMegabytes) +
        (toolchain.isUpToDate ? 0 : toolchainMegabytes);
    return Padding(
      padding: const EdgeInsets.only(bottom: 18),
      child: GroupedCardList<int>(
        title: l10n.fliblerGroupThisComputer,
        items: const [0],
        cardPadding: const EdgeInsets.all(12),
        itemBuilder: (context, _) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _Part(
              label: 'SDK',
              ready: status.sdkDeployed,
              value: status.sdkDeployed
                  ? '${status.version ?? '—'} · ${status.target ?? '—'}'
                  : l10n.fliblerNotInstalled,
            ),
            const SizedBox(height: 8),
            _Part(
              label: l10n.fliblerStatusToolchain,
              ready: toolchain.isUpToDate,
              value: toolchain.isUpToDate
                  ? 'v${toolchain.installedVersion}'
                  : toolchain.isDeployed
                  // A folder without its VERSION file is v?, not vnull.
                  ? 'v${toolchain.installedVersion ?? '?'} → v${toolchain.version}'
                  : l10n.fliblerNotInstalled,
            ),
            const SizedBox(height: 12),
            if (assembler.settingUp)
              _Running(assembler: assembler)
            else ...[
              _Note(
                assembler.setupFailed
                    ? l10n.fliblerSetupFailed
                    : l10n.fliblerSetupHint(megabytes),
                failed: assembler.setupFailed,
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton(
                    // Not while a build, or a download started from the
                    // settings, holds the assembler.
                    onPressed: assembler.busy ? null : onInstall,
                    child: Text(
                      assembler.setupFailed
                          ? l10n.commonRetry
                          : l10n.fliblerSetupInstall,
                    ),
                  ),
                  if (assembler.setupFailed)
                    TextButton.icon(
                      icon: const Icon(Icons.terminal, size: 18),
                      label: Text(l10n.fliblerFailureOpenConsole),
                      onPressed: onOpenConsole,
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// One part, its state, and a mark: ready, or what stops a build.
class _Part extends StatelessWidget {
  const _Part({required this.label, required this.ready, required this.value});

  final String label;
  final bool ready;
  final String value;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return Row(
      children: [
        Icon(
          ready ? Icons.check_circle : Icons.error_outline,
          size: 18,
          color: ready ? colors.success : colors.danger,
        ),
        const SizedBox(width: 8),
        Text(
          label,
          style: TextStyle(
            color: colors.textPrimary,
            fontSize: 14,
            fontWeight: FontWeight.w500,
          ),
        ),
        const SizedBox(width: 12),
        // The value takes the rest of the row, so it sits at the right edge
        // rather than halfway across it.
        Expanded(
          child: Text(
            value,
            textAlign: TextAlign.end,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: ready ? colors.success : colors.danger,
              fontSize: 12.5,
            ),
          ),
        ),
      ],
    );
  }
}

class _Note extends StatelessWidget {
  const _Note(this.text, {required this.failed});

  final String text;
  final bool failed;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return Text(
      text,
      style: TextStyle(
        color: failed ? colors.danger : colors.textSecondary,
        fontSize: 12.5,
        height: 1.3,
      ),
    );
  }
}

/// Which part is downloading, and how far it has got. Empty, with a bar that
/// does not fill, in the moment between the two.
class _Running extends StatelessWidget {
  const _Running({required this.assembler});

  final AssemblerController assembler;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final fraction = assembler.progress?.fraction;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                AssemblerProgressPanel.jobLabel(assembler.job),
                style: TextStyle(color: colors.textSecondary, fontSize: 12.5),
              ),
            ),
            if (fraction != null)
              Text(
                '${(fraction * 100).toStringAsFixed(0)}%',
                style: TextStyle(
                  color: colors.accent,
                  fontSize: 12,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
          ],
        ),
        const SizedBox(height: 8),
        ClipRRect(
          borderRadius: BorderRadius.circular(2),
          child: LinearProgressIndicator(
            value: fraction,
            minHeight: 4,
            backgroundColor: colors.accent.withValues(alpha: 0.15),
          ),
        ),
      ],
    );
  }
}
