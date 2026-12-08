import 'dart:convert';

import 'package:flutter/material.dart';

import '../../../components/cardlist.dart';
import '../../../components/clipboard.dart';
import '../../../services/localization/l10n.dart';
import '../../../theme/theme.dart';
import 'build_failure.dart';

/// A failed build, explained: what kind of failure it was, what the compiler
/// said in full, and - folded away - what ran.
class FliblerBuildFailureCard extends StatefulWidget {
  const FliblerBuildFailureCard({
    super.key,
    required this.failure,
    required this.onOpenConsole,
  });

  final FliblerBuildFailure failure;
  final VoidCallback onOpenConsole;

  @override
  State<FliblerBuildFailureCard> createState() =>
      _FliblerBuildFailureCardState();
}

class _FliblerBuildFailureCardState extends State<FliblerBuildFailureCard> {
  bool _details = false;

  /// Shared by the output's scroll view and its scrollbar. Without it the
  /// scrollbar falls back to the route's primary controller, which on desktop
  /// this view never attaches to: scrolling the output trips an assert in
  /// debug, and a press on the thumb throws in release.
  final ScrollController _outputScroll = ScrollController();

  @override
  void dispose() {
    _outputScroll.dispose();
    super.dispose();
  }

  /// Tall enough for a compiler's first few errors with their context, short
  /// enough that the actions under it stay on screen.
  static const double _outputHeight = 260;

  @override
  void didUpdateWidget(FliblerBuildFailureCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    // A new failure starts folded, as the first one did.
    if (oldWidget.failure != widget.failure) _details = false;
  }

  @override
  Widget build(BuildContext context) {
    final failure = widget.failure;
    final l10n = context.l10n;
    return GroupedCardList<int>(
      title: l10n.fliblerFailureTitle,
      items: const [0],
      cardPadding: const EdgeInsets.all(12),
      itemBuilder: (context, _) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _headline(context),
          if (failure.output case final output?) ...[
            const SizedBox(height: 10),
            _terminal(context, output, maxHeight: _outputHeight),
          ],
          if (failure.diagnostics case final diagnostics?) ...[
            const SizedBox(height: 6),
            _detailsToggle(context),
            if (_details) _terminal(context, diagnostics),
          ],
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            children: [
              _action(
                context,
                icon: Icons.copy_all_outlined,
                label: l10n.commonCopy,
                onPressed: () async {
                  await copyTextToClipboard(context, failure.report);
                },
              ),
              _action(
                context,
                icon: Icons.terminal,
                label: l10n.fliblerFailureOpenConsole,
                onPressed: widget.onOpenConsole,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _headline(BuildContext context) {
    final colors = context.appColors;
    final l10n = context.l10n;
    final (title, hint) = switch (widget.failure.kind) {
      FliblerFailureKind.compile => (
        l10n.fliblerFailureCompile,
        l10n.fliblerFailureCompileHint,
      ),
      FliblerFailureKind.environment => (
        l10n.fliblerFailureEnvironment,
        l10n.fliblerFailureEnvironmentHint,
      ),
      FliblerFailureKind.other => (l10n.fliblerFailureOther, null),
    };
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(Icons.error_outline, color: colors.danger, size: 22),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: TextStyle(
                  color: colors.textPrimary,
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 3),
              SelectableText(
                widget.failure.message,
                style: TextStyle(color: colors.danger, fontSize: 12.5),
              ),
              if (hint != null) ...[
                const SizedBox(height: 6),
                Text(
                  hint,
                  style: TextStyle(color: colors.textSecondary, fontSize: 12.5),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  /// Text from the toolchain, monospace on the console's terminal background,
  /// a line coloured by gcc's own marker for it: an error red, a warning
  /// amber.
  Widget _terminal(BuildContext context, String text, {double? maxHeight}) {
    final colors = context.appColors;
    final base = TextStyle(
      color: colors.terminalText,
      fontSize: 11.5,
      height: 1.45,
      fontFamily: 'monospace',
    );
    final body = SelectableText.rich(
      TextSpan(
        children: [
          for (final (index, line)
              in const LineSplitter().convert(text).indexed)
            TextSpan(
              text: index == 0 ? line : '\n$line',
              style: base.copyWith(color: _lineColor(line, colors)),
            ),
        ],
      ),
      style: base,
    );
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.terminalBackground,
        borderRadius: BorderRadius.circular(8),
      ),
      child: maxHeight == null
          ? Padding(padding: const EdgeInsets.all(10), child: body)
          : ConstrainedBox(
              constraints: BoxConstraints(maxHeight: maxHeight),
              child: Scrollbar(
                controller: _outputScroll,
                child: SingleChildScrollView(
                  controller: _outputScroll,
                  padding: const EdgeInsets.all(10),
                  child: body,
                ),
              ),
            ),
    );
  }

  Widget _detailsToggle(BuildContext context) {
    final colors = context.appColors;
    return InkWell(
      onTap: () => setState(() => _details = !_details),
      borderRadius: BorderRadius.circular(6),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          children: [
            Icon(
              _details ? Icons.expand_more : Icons.chevron_right,
              color: colors.textSecondary,
              size: 20,
            ),
            const SizedBox(width: 4),
            Text(
              context.l10n.fliblerFailureDetails,
              style: TextStyle(color: colors.textSecondary, fontSize: 13),
            ),
          ],
        ),
      ),
    );
  }

  Widget _action(
    BuildContext context, {
    required IconData icon,
    required String label,
    required VoidCallback onPressed,
  }) {
    final colors = context.appColors;
    return TextButton.icon(
      style: TextButton.styleFrom(foregroundColor: colors.accent),
      icon: Icon(icon, size: 18),
      label: Text(label),
      onPressed: onPressed,
    );
  }

  /// gcc's own markers, `file:line:col: error:` and the rest. `fatal error:`
  /// ends in `error:` too, so it reads red without a case of its own.
  static Color _lineColor(String line, QAppColors colors) {
    if (line.contains('error:')) return colors.danger;
    if (line.contains('warning:')) return Colors.amber.shade600;
    if (line.contains('note:')) return colors.textMuted;
    return colors.terminalText;
  }
}
