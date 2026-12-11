import 'package:flipperlib/flipperlib.dart';
import 'package:flutter/material.dart';

import '../../../components/dialogs/name.dart';
import '../../../components/name_rule.dart';
import '../../../components/path.dart';
import '../../../services/localization/l10n.dart';
import '../../../theme/theme.dart';
import 'mfc_dump.dart';
import 'reader_key_device.dart';
import 'reader_key_wizard.dart';

/// Learn Reader Keys: a UID in, the keys the reader uses out.
class ReaderKeyWizardPage extends StatefulWidget {
  const ReaderKeyWizardPage({super.key, required this.client, this.wizardFor});

  /// The wizard binds whichever Flipper this has in front of the user when
  /// Start is tapped. ADR 0002.
  final FlipperClient client;

  /// Builds the wizard for a UID, the page owning and disposing it. A seam
  /// for tests; without one the wizard drives [client].
  final ReaderKeyWizard Function(List<int> uid, MfcType type)? wizardFor;

  @override
  State<ReaderKeyWizardPage> createState() => _ReaderKeyWizardPageState();
}

class _ReaderKeyWizardPageState extends State<ReaderKeyWizardPage> {
  final _uid = TextEditingController();
  MfcType _type = MfcType.classic1k;
  bool _uidInvalid = false;
  bool _notConnected = false;
  ReaderKeyWizard? _wizard;

  @override
  void dispose() {
    _uid.dispose();
    // Stops an emulation still running: the reader would go on talking to it.
    _wizard?.dispose();
    super.dispose();
  }

  void _begin() {
    // Enter and a tap in one frame: a second wizard would emulate unseen.
    if (_wizard != null) return;
    final uid = parseUid(_uid.text);
    final connected = widget.client.isConnected;
    if (uid == null || !connected) {
      setState(() {
        _uidInvalid = uid == null;
        _notConnected = !connected;
      });
      return;
    }
    final wizard =
        widget.wizardFor?.call(uid, _type) ??
        ReaderKeyWizard(
          device: FlipperReaderKeyDevice(widget.client),
          uid: uid,
          type: _type,
        );
    setState(() => _wizard = wizard);
    wizard.startRound();
  }

  Future<void> _save(ReaderKeyWizard wizard) async {
    final l10n = context.l10n;
    final typed = await QNameDialog.show(
      context,
      title: l10n.rkwSaveTitle,
      rule: NameRule.ofBytes(deviceNameBudgetFor('nfc')),
      initial: wizard.dump.uidHex,
      suffixText: '.nfc',
      confirmLabel: l10n.rkwSave,
    );
    if (typed == null || !mounted) return;
    // Typed with its extension, it would be saved with two.
    final name = typed.toLowerCase().endsWith('.nfc')
        ? typed.substring(0, typed.length - 4)
        : typed;
    final messenger = ScaffoldMessenger.of(context);
    final saved = await wizard.save('/ext/nfc/$name.nfc');
    // Queued behind the last save's, it would show after the user moved on.
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(switch (saved) {
            ReaderKeySave.saved => l10n.rkwSaved('$name.nfc'),
            ReaderKeySave.exists => l10n.rkwSaveExists,
            ReaderKeySave.failed => l10n.rkwErrorStorage,
          }),
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final wizard = _wizard;
    return Scaffold(
      backgroundColor: colors.background,
      appBar: AppBar(
        backgroundColor: colors.accent,
        foregroundColor: colors.onAccent,
        title: Text(context.l10n.toolReaderKeys),
      ),
      body: wizard == null
          ? _UidForm(
              controller: _uid,
              type: _type,
              invalid: _uidInvalid,
              notConnected: _notConnected,
              onType: (type) => setState(() => _type = type),
              onStart: _begin,
            )
          : ListenableBuilder(
              listenable: wizard,
              builder: (context, _) =>
                  _Round(wizard: wizard, onSave: () => _save(wizard)),
            ),
    );
  }
}

/// 4 or 7 bytes of hex, spaces and colons allowed between them; null
/// otherwise, or for the cascade tag 0x88 where a reader reads it as one
/// (`nfc_data_generator.c` never makes such a UID).
@visibleForTesting
List<int>? parseUid(String text) {
  final hex = text.replaceAll(RegExp(r'[\s:]'), '');
  if (!RegExp(r'^([0-9a-fA-F]{8}|[0-9a-fA-F]{14})$').hasMatch(hex)) {
    return null;
  }
  final uid = [
    for (var i = 0; i < hex.length; i += 2)
      int.parse(hex.substring(i, i + 2), radix: 16),
  ];
  if (uid[0] == 0x88 || (uid.length == 7 && uid[3] == 0x88)) return null;
  return uid;
}

class _UidForm extends StatelessWidget {
  const _UidForm({
    required this.controller,
    required this.type,
    required this.invalid,
    required this.notConnected,
    required this.onType,
    required this.onStart,
  });

  final TextEditingController controller;
  final MfcType type;
  final bool invalid;
  final bool notConnected;
  final ValueChanged<MfcType> onType;
  final VoidCallback onStart;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.appColors;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text(l10n.rkwIntro, style: TextStyle(color: colors.textSecondary)),
        const SizedBox(height: 16),
        TextField(
          controller: controller,
          autocorrect: false,
          textCapitalization: TextCapitalization.characters,
          decoration: InputDecoration(
            labelText: l10n.rkwUidLabel,
            helperText: l10n.rkwUidHint,
            errorText: invalid ? l10n.rkwUidInvalid : null,
          ),
          onSubmitted: (_) => onStart(),
        ),
        const SizedBox(height: 16),
        Text(l10n.rkwTypeLabel, style: TextStyle(color: colors.textSecondary)),
        const SizedBox(height: 8),
        SegmentedButton<MfcType>(
          segments: const [
            ButtonSegment(value: MfcType.classic1k, label: Text('1K')),
            ButtonSegment(value: MfcType.classic4k, label: Text('4K')),
          ],
          selected: {type},
          onSelectionChanged: (s) => onType(s.single),
        ),
        const SizedBox(height: 24),
        if (notConnected) ...[
          Text(
            l10n.mfErrorNotConnected,
            style: TextStyle(color: colors.danger),
          ),
          const SizedBox(height: 8),
        ],
        FilledButton(onPressed: onStart, child: Text(l10n.rkwStart)),
      ],
    );
  }
}

class _Round extends StatelessWidget {
  const _Round({required this.wizard, required this.onSave});

  final ReaderKeyWizard wizard;
  final VoidCallback onSave;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.appColors;
    final save = FilledButton(onPressed: onSave, child: Text(l10n.rkwSave));
    final children = switch (wizard.state) {
      // Idle lasts until the first round's first frame: it starts at once.
      WizardIdle() || WizardBusy() => [
        Row(
          children: [
            const SizedBox.square(
              dimension: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(switch (wizard.state) {
                WizardBusy(finishing: true) => l10n.rkwWorking,
                _ => l10n.rkwStarting,
              }),
            ),
          ],
        ),
      ],
      WizardEmulating() => [
        Text(
          l10n.rkwHoldStill,
          style: TextStyle(
            color: colors.textPrimary,
            fontSize: 20,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 8),
        Text(
          l10n.rkwHoldStillHint,
          style: TextStyle(color: colors.textSecondary),
        ),
        const SizedBox(height: 24),
        FilledButton(onPressed: wizard.finishRound, child: Text(l10n.rkwDone)),
      ],
      WizardRoundDone(:final slots) => [
        if (slots.isEmpty) Text(l10n.rkwNoReader),
        for (final slot in slots) _SlotCard(wizard: wizard, slot: slot),
        const SizedBox(height: 16),
        OutlinedButton(
          onPressed: wizard.startRound,
          child: Text(l10n.rkwAnotherRound),
        ),
        const SizedBox(height: 8),
        save,
      ],
      WizardFailed(:final error) => [
        Text(switch (error) {
          ReaderKeyWizardError.busy => l10n.rkwErrorBusy,
          ReaderKeyWizardError.emulate => l10n.rkwErrorEmulate,
          ReaderKeyWizardError.storage => l10n.rkwErrorStorage,
          ReaderKeyWizardError.noAuthSummary => l10n.rkwErrorNoSummary,
          ReaderKeyWizardError.authSummaryCutShort => l10n.rkwErrorCutShort,
          ReaderKeyWizardError.authSummaryUnreadable => l10n.rkwErrorUnreadable,
          ReaderKeyWizardError.stopUnconfirmed => l10n.rkwErrorStop,
          ReaderKeyWizardError.shadowUnreadable => l10n.rkwErrorShadow,
          ReaderKeyWizardError.engineUnavailable => l10n.rkwErrorEngine,
        }, style: TextStyle(color: colors.danger)),
        const SizedBox(height: 16),
        if (error.retryable) ...[
          FilledButton(onPressed: wizard.retry, child: Text(l10n.commonRetry)),
          const SizedBox(height: 8),
        ],
        // What was learnt so far is not lost to a failed round.
        save,
      ],
    };
    return ListView(padding: const EdgeInsets.all(16), children: children);
  }
}

class _SlotCard extends StatelessWidget {
  const _SlotCard({required this.wizard, required this.slot});

  final ReaderKeyWizard wizard;
  final ReaderKeySlot slot;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.appColors;
    // Least refused first; not the one just emulated: "Emulate again" retries
    // that, and with one key cracked it would come round again.
    final next = slot.candidates.where((k) => k != slot.dumpKey).firstOrNull;
    final other = slot.otherKeys.firstOrNull;
    List<Widget> offer(String said, String key) => [
      // Outside the button: a recorded screen shows a button's text.
      Text(said),
      Align(
        alignment: AlignmentDirectional.centerStart,
        child: FilledButton.tonal(
          onPressed: () {
            wizard.useKey(slot.sector, slot.keyType, key);
            wizard.startRound();
          },
          child: Text(l10n.rkwTryThisKey),
        ),
      ),
    ];
    final lines = <Widget>[
      if (slot.dumpKey case final key?)
        Text(key, style: const TextStyle(fontFamily: 'monospace')),
      if (slot.opened)
        Text(l10n.rkwOpened, style: TextStyle(color: colors.success))
      else if (slot.nestedOnly) ...[
        Text(l10n.rkwNestedOnly, style: TextStyle(color: colors.textMuted)),
        if (other != null && !slot.readerWroteKey)
          ...offer(l10n.rkwOtherKey(other), other),
      ] else ...[
        Text(l10n.rkwRefused(slot.auth.failed + slot.auth.nestedFailed)),
        if (slot.crackFailed)
          Text(l10n.rkwCrackFailed, style: TextStyle(color: colors.danger)),
        // What the reader wrote is its own key: nothing to try over it.
        if (!slot.readerWroteKey) ...[
          if (next != null)
            ...offer(l10n.rkwNextKey(next), next)
          else if (other != null)
            ...offer(l10n.rkwOtherKey(other), other)
          else
            Text(
              l10n.rkwNoCandidate,
              style: TextStyle(color: colors.textMuted),
            ),
        ],
      ],
      if (slot.readerWroteKey) Text(l10n.rkwReaderWrote),
    ];
    return Card(
      margin: const EdgeInsets.only(top: 12),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 4,
          children: [
            Text(
              l10n.rkwSlotTitle('${slot.sector}', slot.keyType.letter),
              style: TextStyle(
                color: colors.textPrimary,
                fontWeight: FontWeight.w700,
              ),
            ),
            ...lines,
          ],
        ),
      ),
    );
  }
}
