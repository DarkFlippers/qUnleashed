part of 'reader_key_wizard_page.dart';

/// m:ss.
String _clock(Duration elapsed) =>
    '${elapsed.inMinutes}:${(elapsed.inSeconds % 60).toString().padLeft(2, '0')}';

/// A sector key as the screen names it: "S14 A".
String _slotShort(BuildContext context, ReaderSlot slot) =>
    context.l10n.rkwSlotShort('${slot.$1}', slot.$2.letter);

/// The sector keys with a key found, of those [live] saw tried.
int _found(LiveCaptureView live) =>
    {for (final (:slot, key: _) in live.keys) slot}.length;

/// Step 2 under way: the Flipper is the blank card, and what the reader has
/// done to it so far.
class _CaptureStep extends StatelessWidget {
  const _CaptureStep({required this.state, required this.onStop});

  final WizardCapturing state;
  final VoidCallback onStop;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.appColors;
    final live = state.live;
    final settle = ReaderKeyWizard.liveSettle.inSeconds;
    final hint = TextStyle(color: colors.textSecondary, fontSize: 13);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 20,
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 8,
          children: [
            _Heading(l10n.rkwHoldStill),
            Text(
              live == null ? l10n.rkwHoldStillHint : l10n.rkwLiveHint(settle),
              style: TextStyle(color: colors.textSecondary, height: 1.4),
            ),
          ],
        ),
        _Progress(
          stage: switch (live) {
            null => l10n.rkwStageEmulating,
            LiveCaptureView(:final tries) when tries.isEmpty =>
              l10n.rkwLiveSearching,
            LiveCaptureView(complete: true) => l10n.rkwStageAllFound,
            _ => l10n.rkwLiveListening,
          },
          elapsed: state.elapsed,
          // Unknown until a key is found: an empty bar would read as stuck.
          value: switch (live) {
            LiveCaptureView(complete: true) => 1,
            final live? when _found(live) > 0 =>
              _found(live) / live.tries.length,
            _ => null,
          },
        ),
        if (live != null)
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 10,
            children: [
              if (live.readerAfter case final after?)
                CheckLine(
                  l10n.rkwCheckReaderFound(after.inSeconds),
                  state: CheckState.done,
                )
              else
                CheckLine(l10n.rkwCheckWaitReader, state: CheckState.busy),
              if (live.tries.isNotEmpty)
                CheckLine(
                  l10n.rkwCheckRecovered(_found(live), live.tries.length),
                  state: live.complete ? CheckState.done : CheckState.busy,
                ),
              if (live.complete)
                CheckLine(
                  l10n.rkwCheckSettling(settle),
                  state: CheckState.busy,
                ),
            ],
          ),
        if (live?.quiet ?? false)
          NoticeCard(
            tone: colors.info,
            icon: Icons.wifi_tethering,
            title: l10n.rkwQuietTitle,
            body: l10n.rkwLiveQuiet(ReaderKeyWizard.readerQuietAfter.inSeconds),
          ),
        Wrap(
          spacing: 16,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (live == null)
              FilledButton(onPressed: onStop, child: Text(l10n.rkwDone))
            else ...[
              FilledButton(onPressed: onStop, child: Text(l10n.rkwStopNow)),
              Text(l10n.rkwStopNowHint, style: hint),
            ],
          ],
        ),
      ],
    );
  }
}

/// Step 2 done: what the capture found, the tests waiting for the user.
class _CapturedStep extends StatelessWidget {
  const _CapturedStep({
    required this.state,
    required this.keys,
    required this.onTest,
    required this.onCaptureAgain,
  });

  final WizardCaptured state;

  /// How many keys the run has found.
  final int keys;
  final VoidCallback onTest;

  /// Null once the run may capture no more.
  final VoidCallback? onCaptureAgain;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.appColors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 20,
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 8,
          children: [
            _Heading(l10n.rkwCapturedTitle(keys)),
            Text(
              l10n.rkwCapturedHint,
              style: TextStyle(color: colors.textSecondary, height: 1.4),
            ),
          ],
        ),
        _Progress(
          stage: l10n.rkwStageFinished,
          elapsed: state.elapsed,
          value: 1,
        ),
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 10,
          children: [
            if (state.live?.readerAfter case final after?)
              CheckLine(
                l10n.rkwCheckReaderFound(after.inSeconds),
                state: CheckState.done,
              ),
            if (state.byItself)
              CheckLine(
                l10n.rkwCheckSettled(ReaderKeyWizard.liveSettle.inSeconds),
                state: CheckState.done,
              )
            else
              CheckLine(l10n.rkwCheckStopped, state: CheckState.stopped),
          ],
        ),
        Wrap(
          spacing: 12,
          runSpacing: 8,
          children: [
            FilledButton(onPressed: onTest, child: Text(l10n.rkwStartTesting)),
            if (onCaptureAgain case final again?)
              OutlinedButton(
                onPressed: again,
                child: Text(l10n.rkwCaptureAgain),
              ),
          ],
        ),
      ],
    );
  }
}

/// What a capture is at, how long it has run, and how far it has got: [value]
/// null while there is no telling.
class _Progress extends StatelessWidget {
  const _Progress({
    required this.stage,
    required this.elapsed,
    required this.value,
  });

  final String stage;
  final Duration elapsed;
  final double? value;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 8,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                stage,
                style: TextStyle(
                  color: colors.textPrimary,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            Text(
              _clock(elapsed),
              style: TextStyle(
                color: colors.textSecondary,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
        LinearProgressIndicator(
          value: value,
          minHeight: 8,
          borderRadius: BorderRadius.circular(4),
          color: value == 1 ? colors.success : colors.accent,
          backgroundColor: colors.divider,
        ),
      ],
    );
  }
}

/// The capture as the Flipper reports it: the card, each sector key the
/// reader tried and how often, and the keys found in the order tried.
class _CaptureScreen extends StatelessWidget {
  const _CaptureScreen({
    required this.identity,
    required this.live,
    required this.running,
  });

  final MfcIdentity identity;
  final LiveCaptureView live;

  /// Still emulating.
  final bool running;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.appColors;
    final title = TextStyle(
      color: colors.textPrimary,
      fontSize: 14,
      fontWeight: FontWeight.w600,
    );
    final none = TextStyle(color: colors.textMuted, fontSize: 14);
    final found = {for (final (:slot, key: _) in live.keys) slot};
    return InfoPanel(
      status: InfoPanelStatus(
        running ? l10n.rkwScreenEmulating : l10n.rkwScreenStopped,
        live: running,
      ),
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 4,
          children: [
            Text(
              fileHex(identity.uid),
              style: TextStyle(
                fontFamily: 'monospace',
                fontSize: 20,
                fontWeight: FontWeight.w600,
                color: colors.textPrimary,
              ),
            ),
            Text(
              l10n.rkwScreenBlankOf(_typeName(context, identity.type)),
              style: TextStyle(color: colors.textSecondary, fontSize: 13),
            ),
          ],
        ),
        InfoPanel.divider(context),
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 10,
          children: [
            Text(l10n.rkwScreenTries, style: title),
            if (live.tries.isEmpty)
              Text(l10n.rkwScreenNone, style: none)
            else
              for (final MapEntry(key: slot, value: count)
                  in live.tries.entries)
                _TriesRow(
                  label: _slotShort(context, slot),
                  count: count,
                  found: found.contains(slot),
                  running: running,
                ),
          ],
        ),
        InfoPanel.divider(context),
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 10,
          children: [
            Text(l10n.rkwLiveKeysTitle, style: title),
            if (live.keys.isEmpty)
              Text(l10n.rkwLiveNoKeys, style: none)
            else
              _FoundKeys(live.keys),
          ],
        ),
      ],
    );
  }
}

/// The keys found, numbered in the order the reader tried them: the order
/// the tests take them in, last first.
class _FoundKeys extends StatelessWidget {
  const _FoundKeys(this.keys);

  final List<({ReaderSlot slot, String key})> keys;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final muted = TextStyle(
      color: colors.textMuted,
      fontSize: 13,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final label = TextStyle(color: colors.textSecondary, fontSize: 13);
    final key = TextStyle(
      fontFamily: 'monospace',
      fontSize: 15,
      color: colors.textPrimary,
    );
    return Table(
      columnWidths: const {
        0: IntrinsicColumnWidth(),
        1: IntrinsicColumnWidth(),
      },
      defaultVerticalAlignment: TableCellVerticalAlignment.baseline,
      textBaseline: TextBaseline.alphabetic,
      children: [
        for (final (i, (:slot, key: hex)) in keys.indexed)
          TableRow(
            children: [
              Padding(
                padding: const EdgeInsets.only(right: 14, bottom: 8),
                child: Text('${i + 1}', style: muted),
              ),
              Padding(
                padding: const EdgeInsets.only(right: 20, bottom: 8),
                child: Text(_slotShort(context, slot), style: label),
              ),
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(hex, style: key),
              ),
            ],
          ),
      ],
    );
  }
}

/// One sector key's tries, a pip each, green and checked once its key is
/// found; while it is not and the capture runs, an empty pip for the next.
class _TriesRow extends StatelessWidget {
  const _TriesRow({
    required this.label,
    required this.count,
    required this.found,
    required this.running,
  });

  /// The pips drawn at most: the count says the rest.
  static const _shown = 12;

  final String label;
  final int count;
  final bool found;
  final bool running;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final ink = found ? colors.success : colors.textSecondary;
    Widget pip({required bool filled}) => Container(
      width: 6,
      height: 16,
      decoration: BoxDecoration(
        color: filled ? ink : null,
        borderRadius: BorderRadius.circular(2),
        border: filled ? null : Border.all(color: colors.textMuted, width: 1.5),
      ),
    );
    return Row(
      children: [
        SizedBox(
          width: 64,
          child: Text(
            label,
            style: TextStyle(color: colors.textSecondary, fontSize: 13),
          ),
        ),
        Expanded(
          child: Wrap(
            spacing: 4,
            runSpacing: 4,
            children: [
              for (var i = 0; i < count && i < _shown; i++) pip(filled: true),
              if (running && !found) pip(filled: false),
            ],
          ),
        ),
        Text(
          '$count',
          style: TextStyle(
            color: colors.textPrimary,
            fontSize: 14,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        SizedBox(
          width: 28,
          child: found
              ? Icon(Icons.check, size: 18, color: colors.success)
              : null,
        ),
      ],
    );
  }
}
