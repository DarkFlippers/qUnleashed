part of 'reader_key_wizard_page.dart';

/// Sector keys as a sentence lists them: "14A, 0A".
String _slotList(BuildContext context, Iterable<ReaderSlot> slots) =>
    [for (final slot in slots) _slotShort(context, slot)].join(', ');

/// [keys] as a line: "14A FFFFFFFFFFFF  0A A0A1A2A30003".
String _keysLine(BuildContext context, Map<ReaderSlot, String> keys) => [
  for (final MapEntry(key: slot, value: key) in keys.entries)
    '${_slotShort(context, slot)} $key',
].join('  ');

/// Step 3 under way: the Flipper is the card with [state]'s keys, and the
/// user says whether the reader opened, by tap or by key.
class _TestStep extends StatelessWidget {
  const _TestStep({
    required this.state,
    required this.history,
    required this.onOpened,
    required this.onShut,
    required this.onRepeat,
    required this.onStop,
  });

  final WizardTesting state;
  final List<ReaderKeyTested> history;
  final VoidCallback onOpened;
  final VoidCallback onShut;
  final VoidCallback onRepeat;
  final VoidCallback onStop;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.appColors;
    Widget label(String text, String key) => hasKeyboard
        ? Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 10,
            children: [Text(text), KeyCap(key)],
          )
        : Text(text);
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyO): onOpened,
        const SingleActivator(LogicalKeyboardKey.keyN): onShut,
      },
      child: Focus(
        autofocus: true,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 20,
          children: [
            _Heading(
              l10n.rkwTestTitle(state.test.number),
              hint: switch (state) {
                WizardTesting(endedOnFlipper: true) => l10n.rkwTestEnded,
                WizardTesting(readerMissed: true) => l10n.rkwReaderMissed,
                _ => l10n.rkwTestHint,
              },
              hintColor: state.readerMissed && !state.endedOnFlipper
                  ? colors.danger
                  : null,
            ),
            if (state.verdicts != null || state.endedOnFlipper)
              Semantics(
                liveRegion: true,
                child: _Verdicts(
                  state.verdicts ?? const {},
                  ended: state.endedOnFlipper,
                ),
              ),
            Wrap(
              spacing: 12,
              runSpacing: 8,
              children: [
                FilledButton(
                  onPressed: onOpened,
                  child: label(l10n.rkwItOpened, 'O'),
                ),
                OutlinedButton(
                  onPressed: onShut,
                  child: label(l10n.rkwNotOpened, 'N'),
                ),
              ],
            ),
            Wrap(
              spacing: 8,
              children: [
                for (final (icon, text, onPressed) in [
                  (Icons.replay_rounded, l10n.rkwRepeatTest, onRepeat),
                  (Icons.stop_circle_outlined, l10n.rkwStopTesting, onStop),
                ])
                  TextButton.icon(
                    // The app's action look, as the device page's tiles
                    // have it: an accent glyph by a plain label. Accent text
                    // is too faint on the dark ground.
                    style: TextButton.styleFrom(
                      foregroundColor: colors.textPrimary,
                      iconColor: colors.accent,
                    ),
                    onPressed: onPressed,
                    icon: Icon(icon),
                    label: Text(text),
                  ),
              ],
            ),
            if (history.isNotEmpty) _History(history),
          ],
        ),
      ),
    );
  }
}

/// What the reader has made of the test's keys so far, a line each for those
/// it accepted and those it refused, and whether the emulation [ended].
class _Verdicts extends StatelessWidget {
  const _Verdicts(this.verdicts, {this.ended = false});

  final Map<ReaderSlot, ReaderKeyVerdict> verdicts;

  /// On the Flipper, before the answer: nothing more is waited for.
  final bool ended;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    List<ReaderSlot> made(ReaderKeyVerdict verdict) => [
      for (final MapEntry(key: slot, value: made) in verdicts.entries)
        if (made == verdict) slot,
    ];
    final accepted = made(ReaderKeyVerdict.accepted);
    final refused = made(ReaderKeyVerdict.refused);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 10,
      children: [
        if (verdicts.isEmpty && !ended)
          CheckLine(l10n.rkwVerdictWaiting, state: CheckState.busy),
        if (accepted.isNotEmpty)
          CheckLine(
            l10n.rkwVerdictAccepted(_slotList(context, accepted)),
            state: CheckState.done,
          ),
        if (refused.isNotEmpty)
          CheckLine(
            l10n.rkwVerdictRefused(_slotList(context, refused)),
            state: CheckState.failed,
          ),
        if (ended) CheckLine(l10n.rkwVerdictEnded, state: CheckState.stopped),
      ],
    );
  }
}

/// The tests answered, the latest first.
class _History extends StatelessWidget {
  const _History(this.history);

  final List<ReaderKeyTested> history;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.appColors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 8,
      children: [
        Text(
          l10n.rkwHistoryTitle,
          style: TextStyle(
            color: colors.textSecondary,
            fontSize: 14,
            fontWeight: FontWeight.w600,
          ),
        ),
        for (final (:test, :opened, :reached) in history.reversed)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            decoration: BoxDecoration(
              color: colors.card,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 12,
              children: [
                Icon(
                  opened ? Icons.check : Icons.close,
                  size: 18,
                  color: opened ? colors.success : colors.danger,
                ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: 4,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              l10n.rkwTestN(test.number),
                              style: TextStyle(
                                color: colors.textPrimary,
                                fontSize: 14,
                              ),
                            ),
                          ),
                          Text(
                            opened
                                ? l10n.rkwHistoryOpened
                                : l10n.rkwHistoryShut,
                            style: colors.small,
                          ),
                        ],
                      ),
                      _ReachedLine(keys: test.keys, reached: reached),
                    ],
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

/// A finished test's keys and the others the reader reached, at the keys
/// the card held there, each a chip in the colour of what the reader made
/// of it.
class _ReachedLine extends StatelessWidget {
  const _ReachedLine({required this.keys, required this.reached});

  final Map<ReaderSlot, String> keys;
  final Map<ReaderSlot, ReaderKeyReached> reached;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.appColors;
    final line = {
      for (final MapEntry(key: slot, value: key) in keys.entries)
        slot: (key: key, verdict: reached[slot]?.verdict),
      for (final MapEntry(key: slot, value: (:key, :verdict))
          in reached.entries)
        if (!keys.containsKey(slot)) slot: (key: key ?? '?', verdict: verdict),
    };
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [
        for (final slot in line.keys.toList()..sort(compareReaderSlots))
          if (line[slot] case (:final key, :final verdict)?)
            Container(
              padding: EdgeInsets.fromLTRB(verdict == null ? 8 : 6, 3, 8, 3),
              decoration: BoxDecoration(
                color: switch (verdict) {
                  ReaderKeyVerdict.accepted => colors.success,
                  ReaderKeyVerdict.refused => colors.danger,
                  null => colors.textMuted,
                }.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(6),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                spacing: 5,
                children: [
                  if (verdict != null)
                    verdict == ReaderKeyVerdict.accepted
                        ? Icon(
                            Icons.check_rounded,
                            size: 14,
                            color: colors.success,
                            semanticLabel: l10n.rkwKeyAccepted,
                          )
                        : Icon(
                            Icons.close_rounded,
                            size: 14,
                            color: colors.danger,
                            semanticLabel: l10n.rkwKeyRefused,
                          ),
                  Text.rich(
                    TextSpan(
                      children: [
                        TextSpan(
                          text: '${_slotShort(context, slot)} ',
                          style: TextStyle(color: colors.textSecondary),
                        ),
                        TextSpan(text: key),
                      ],
                    ),
                    style: TextStyle(
                      fontFamily: 'monospace',
                      color: colors.textPrimary,
                      fontSize: 12.5,
                      height: 1.3,
                    ),
                  ),
                ],
              ),
            ),
      ],
    );
  }
}

/// The card the Flipper is for [test]: each key under test and what the
/// reader made of it, and while [running], the keys that follow.
class _TestScreen extends StatelessWidget {
  const _TestScreen({
    required this.identity,
    required this.test,
    required this.slots,
    required this.verdicts,
    this.status,
    this.next,
    this.opened = false,
  });

  final MfcIdentity identity;
  final ReaderKeyTest test;
  final List<ReaderKeySlot> slots;

  /// Null where the reader is not followed.
  final Map<ReaderSlot, ReaderKeyVerdict>? verdicts;

  /// Whether the test is being emulated, and so the reader followed, is the
  /// status's.
  final InfoPanelStatus? status;

  /// The keys of the test after this one; null when none follows.
  final Map<ReaderSlot, String>? next;

  /// The reader opened to these keys.
  final bool opened;

  @override
  Widget build(BuildContext context) {
    final running = status?.live ?? false;
    final l10n = context.l10n;
    final colors = context.appColors;
    final bySlot = {for (final slot in slots) slot.slot: slot};
    final next = this.next;
    return InfoPanel(
      status: status,
      children: [
        _CardLine(
          identity: identity,
          caption: _typeName(context, identity.type),
        ),
        InfoPanel.divider(context),
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 14,
          children: [
            Text(
              opened ? l10n.rkwScreenOpenedKeys : l10n.rkwScreenTestKeys,
              style: colors.section,
            ),
            for (final MapEntry(key: slot, value: key) in test.keys.entries)
              _TestRow(
                slot: slot,
                hex: key,
                info: bySlot[slot],
                verdict: verdicts?[slot],
                followed: verdicts != null,
                running: running,
              ),
          ],
        ),
        if (running) ...[
          InfoPanel.divider(context),
          Text(
            next == null
                ? l10n.rkwNextNone
                : l10n.rkwNextIfShut(
                    _keysLine(context, {
                      for (final MapEntry(key: slot, value: key)
                          in next.entries)
                        if (test.keys[slot] != key) slot: key,
                    }),
                  ),
            style: colors.note,
          ),
        ],
      ],
    );
  }
}

/// One sector key under test: its key, which of its candidates that is, and
/// what the reader made of it.
class _TestRow extends StatelessWidget {
  const _TestRow({
    required this.slot,
    required this.hex,
    required this.info,
    required this.verdict,
    required this.followed,
    required this.running,
  });

  final ReaderSlot slot;
  final String hex;
  final ReaderKeySlot? info;
  final ReaderKeyVerdict? verdict;
  final bool followed;
  final bool running;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.appColors;
    final note = colors.note;
    final candidates = info?.candidates ?? const <String>[];
    return Row(
      crossAxisAlignment: CrossAxisAlignment.baseline,
      textBaseline: TextBaseline.alphabetic,
      children: [
        SizedBox(
          width: 64,
          child: Text(_slotShort(context, slot), style: colors.small),
        ),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 2,
            children: [
              Wrap(
                spacing: 10,
                crossAxisAlignment: WrapCrossAlignment.end,
                children: [
                  Text(hex, style: colors.mono),
                  if (candidates.contains(hex))
                    Text(
                      l10n.rkwKeyOf(
                        candidates.indexOf(hex) + 1,
                        candidates.length,
                      ),
                      style: note,
                    ),
                ],
              ),
              if (info?.nestedOnly ?? false)
                Text(l10n.rkwNestedOnly, style: note),
              if (info?.crackFailed ?? false)
                Text(
                  l10n.rkwCrackFailed,
                  style: note.copyWith(color: colors.danger),
                ),
            ],
          ),
        ),
        if (followed)
          switch (verdict) {
            ReaderKeyVerdict.accepted => StatusLight(
              l10n.rkwSlotAccepted,
              color: colors.success,
              textColor: colors.success,
            ),
            ReaderKeyVerdict.refused => StatusLight(
              l10n.rkwSlotRefused,
              color: colors.danger,
              textColor: colors.danger,
            ),
            null when running => StatusLight(
              l10n.rkwSlotWaiting,
              color: colors.textMuted,
              textColor: colors.textSecondary,
              blinking: true,
            ),
            null => StatusLight(
              l10n.rkwSlotNotTried,
              color: colors.textMuted,
              textColor: colors.textMuted,
            ),
          },
      ],
    );
  }
}

/// What the run learnt of each sector key the reader tried: its keys, or why
/// there are none.
class _SlotsScreen extends StatelessWidget {
  const _SlotsScreen({required this.identity, required this.slots});

  final MfcIdentity identity;
  final List<ReaderKeySlot> slots;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.appColors;
    final note = colors.note;
    final mono = colors.mono;
    return InfoPanel(
      children: [
        _CardLine(
          identity: identity,
          caption: _typeName(context, identity.type),
        ),
        InfoPanel.divider(context),
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 10,
          children: [
            Text(l10n.rkwScreenSlotsTitle, style: colors.section),
            FactTable([
              for (final slot in slots)
                (
                  _slotShort(context, slot.slot),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: 2,
                    children: [
                      if (slot.keys.isEmpty)
                        Text(l10n.rkwSlotNoKeys, style: note)
                      else
                        for (final key in slot.keys) Text(key, style: mono),
                      if (slot.nestedOnly)
                        Text(l10n.rkwNestedOnly, style: note),
                      if (slot.crackFailed)
                        Text(
                          l10n.rkwCrackFailed,
                          style: note.copyWith(color: colors.danger),
                        ),
                    ],
                  ),
                ),
            ]),
          ],
        ),
      ],
    );
  }
}
