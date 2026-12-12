part of 'reader_key_wizard_page.dart';

/// A sector key as the screen names it: "14A".
String _slotShort(BuildContext context, ReaderSlot slot) =>
    context.l10n.rkwSlotShort('${slot.$1}', slot.$2.letter);

/// The card the Flipper is, at the head of a panel: its UID, and [caption]
/// under it.
class _CardLine extends StatelessWidget {
  const _CardLine({required this.identity, required this.caption});

  final MfcIdentity identity;
  final String caption;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return Column(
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
        Text(caption, style: colors.small),
      ],
    );
  }
}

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
    final hint = colors.small;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 20,
      children: [
        _Heading(
          l10n.rkwHoldStill,
          hint: live == null ? l10n.rkwHoldStillHint : l10n.rkwLiveHint(settle),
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
            final live? when live.found.isNotEmpty =>
              live.found.length / live.cracking.length,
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
              if (live.cracking.isNotEmpty)
                CheckLine(
                  l10n.rkwCheckRecovered(
                    live.found.length,
                    live.cracking.length,
                  ),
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
    required this.deeper,
    required this.onDeeper,
    required this.onTest,
    required this.onCaptureAgain,
  });

  final WizardCaptured state;

  /// How many keys the run has found, summed over its sector keys.
  final int keys;

  /// [ReaderKeyWizard.deeper], and what sets it.
  final bool deeper;
  final ValueChanged<bool> onDeeper;

  final VoidCallback onTest;

  /// Null once the run may capture no more.
  final VoidCallback? onCaptureAgain;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 20,
      children: [
        _Heading(l10n.rkwCapturedTitle(keys), hint: l10n.rkwCapturedHint),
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
        _DeeperOption(value: deeper, onChanged: onDeeper),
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

/// The switch for [ReaderKeyWizard.deeper], saying what the tests will try,
/// with an (i) setting the two side by side.
class _DeeperOption extends StatelessWidget {
  const _DeeperOption({required this.value, required this.onChanged});

  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.appColors;
    return Material(
      color: colors.card,
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => onChanged(!value),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 12, 12),
          child: Row(
            spacing: 12,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Text(
                          l10n.rkwTestDeeper,
                          style: TextStyle(
                            color: colors.textPrimary,
                            fontSize: 14,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        InfoButton(
                          tooltip: l10n.rkwTestDeeperInfo,
                          title: l10n.rkwTestDeeper,
                          lead: const _DeeperModes(),
                          body: l10n.rkwTestDeeperBody,
                          compact: true,
                        ),
                      ],
                    ),
                    Text(
                      value ? l10n.rkwDeeperOn : l10n.rkwDeeperOff,
                      style: TextStyle(
                        color: colors.textMuted,
                        fontSize: 12,
                        height: 1.3,
                      ),
                    ),
                  ],
                ),
              ),
              Switch(
                value: value,
                activeThumbColor: colors.accent,
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                onChanged: onChanged,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The (i)'s Off and On, each tagged as the switch shows it.
class _DeeperModes extends StatelessWidget {
  const _DeeperModes();

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.appColors;
    Widget mode(String tag, String text, {required bool on}) => Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 12,
      children: [
        Container(
          width: 40,
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(vertical: 2),
          decoration: BoxDecoration(
            color: on ? colors.accent : null,
            border: on ? null : Border.all(color: colors.dialogDivider),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Text(
            tag,
            style: TextStyle(
              color: on ? colors.onAccent : colors.dialogMuted,
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        Expanded(
          child: Text(
            text,
            style: TextStyle(color: colors.dialogText, height: 1.4),
          ),
        ),
      ],
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 14,
      children: [
        mode(l10n.rkwModeOff, l10n.rkwDeeperOff, on: false),
        mode(l10n.rkwModeOn, l10n.rkwDeeperOn, on: true),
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
              formatMmss(elapsed),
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
    final title = colors.section;
    final none = TextStyle(color: colors.textMuted, fontSize: 14);
    final found = live.found;
    return InfoPanel(
      status: InfoPanelStatus(
        running ? l10n.rkwScreenEmulating : l10n.rkwScreenStopped,
        live: running,
      ),
      children: [
        _CardLine(
          identity: identity,
          caption: l10n.rkwScreenBlankOf(_typeName(context, identity.type)),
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
                  // A sector key with no failed try has no key to wait for.
                  running: running && live.cracking.contains(slot),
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
              FactTable([
                for (final (:slot, :key) in live.keys)
                  (_slotShort(context, slot), Text(key, style: colors.mono)),
              ]),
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
        SizedBox(width: 64, child: Text(label, style: colors.small)),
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
