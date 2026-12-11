import 'dart:async';

import 'package:flipperlib/flipperlib.dart';
import 'package:flutter/material.dart';

import '../../../components/dialogs/name.dart';
import '../../../components/name_rule.dart';
import '../../../components/path.dart';
import '../../../services/guarded.dart';
import '../../../services/localization/l10n.dart';
import '../../../theme/theme.dart';
import 'reader_key_device.dart';
import 'reader_key_wizard.dart';

/// Learn Reader Keys: a UID in, a card the reader opens to out.
class ReaderKeyWizardPage extends StatefulWidget {
  const ReaderKeyWizardPage({super.key, required this.client, this.wizardFor});

  /// The wizard binds whichever Flipper this has in front of the user when
  /// Start is tapped. ADR 0002.
  final FlipperClient client;

  /// Builds the wizard for a UID, the page owning and disposing it. A seam
  /// for tests; without one the wizard drives [client].
  final ReaderKeyWizard Function(List<int> uid)? wizardFor;

  @override
  State<ReaderKeyWizardPage> createState() => _ReaderKeyWizardPageState();
}

class _ReaderKeyWizardPageState extends State<ReaderKeyWizardPage> {
  final _uid = TextEditingController();
  int _uidLength = 4;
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
    final uid = parseUid(_uid.text, length: _uidLength);
    final connected = widget.client.isConnected;
    if (uid == null || !connected) {
      setState(() {
        _uidInvalid = uid == null;
        _notConnected = !connected;
      });
      return;
    }
    final wizard =
        widget.wizardFor?.call(uid) ??
        ReaderKeyWizard(
          device: FlipperReaderKeyDevice(widget.client),
          uid: uid,
        );
    setState(() => _wizard = wizard);
    unawaited(guarded('[ReaderKeyWizard] capture', wizard.startCapture));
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
              length: _uidLength,
              invalid: _uidInvalid,
              notConnected: _notConnected,
              onLength: (length) => setState(() {
                _uidLength = length;
                _uidInvalid = false;
              }),
              onStart: _begin,
            )
          : ListenableBuilder(
              listenable: wizard,
              builder: (context, _) => _Run(
                wizard: wizard,
                onSave: () =>
                    guarded('[ReaderKeyWizard] save', () => _save(wizard)),
              ),
            ),
    );
  }
}

/// [length] bytes of hex, spaces and colons allowed between them; null
/// otherwise, or for the cascade tag 0x88 where a reader reads it as one
/// (`nfc_data_generator.c` never makes such a UID).
@visibleForTesting
List<int>? parseUid(String text, {required int length}) {
  final hex = text.replaceAll(RegExp(r'[\s:]'), '');
  if (hex.length != length * 2 || !RegExp(r'^[0-9a-fA-F]+$').hasMatch(hex)) {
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
    required this.length,
    required this.invalid,
    required this.notConnected,
    required this.onLength,
    required this.onStart,
  });

  final TextEditingController controller;
  final int length;
  final bool invalid;
  final bool notConnected;
  final ValueChanged<int> onLength;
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
        Text(
          l10n.rkwUidLengthLabel,
          style: TextStyle(color: colors.textSecondary),
        ),
        const SizedBox(height: 8),
        SegmentedButton<int>(
          segments: [
            for (final bytes in const [4, 7])
              ButtonSegment(value: bytes, label: Text(l10n.rkwUidBytes(bytes))),
          ],
          selected: {length},
          onSelectionChanged: (s) => onLength(s.single),
        ),
        const SizedBox(height: 16),
        TextField(
          controller: controller,
          autocorrect: false,
          textCapitalization: TextCapitalization.characters,
          decoration: InputDecoration(
            labelText: l10n.rkwUidLabel,
            helperText: l10n.rkwUidHint(
              length,
              length == 4 ? '04A1B2C3' : '04A1B2C3D4E5F6',
            ),
            errorText: invalid ? l10n.rkwUidInvalid(length) : null,
          ),
          onSubmitted: (_) => onStart(),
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

class _Run extends StatelessWidget {
  const _Run({required this.wizard, required this.onSave});

  final ReaderKeyWizard wizard;
  final VoidCallback onSave;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.appColors;
    final heading = TextStyle(
      color: colors.textPrimary,
      fontSize: 20,
      fontWeight: FontWeight.w700,
    );
    final hint = TextStyle(color: colors.textSecondary);
    VoidCallback run(String what, Future<void> Function() task) =>
        () => guarded('[ReaderKeyWizard] $what', task);
    final captureAgain = OutlinedButton(
      onPressed: run('capture', wizard.startCapture),
      child: Text(l10n.rkwCaptureAgain),
    );
    final state = wizard.state;
    final children = switch (state) {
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
              child: Text(switch (state) {
                WizardBusy(finishing: true) => l10n.rkwWorking,
                _ => l10n.rkwStarting,
              }),
            ),
          ],
        ),
      ],
      WizardCapturing() => [
        Text(l10n.rkwHoldStill, style: heading),
        const SizedBox(height: 8),
        Text(l10n.rkwHoldStillHint, style: hint),
        const SizedBox(height: 24),
        FilledButton(
          onPressed: run('finish', wizard.finishCapture),
          child: Text(l10n.rkwDone),
        ),
      ],
      WizardTesting(:final test, :final readerMissed) => [
        Text(l10n.rkwTestTitle(test.number), style: heading),
        const SizedBox(height: 8),
        if (readerMissed)
          Text(l10n.rkwReaderMissed, style: TextStyle(color: colors.danger))
        else
          Text(l10n.rkwTestHint, style: hint),
        const SizedBox(height: 24),
        FilledButton(
          onPressed: run('opened', () => wizard.answer(opened: true)),
          child: Text(l10n.rkwItOpened),
        ),
        const SizedBox(height: 8),
        OutlinedButton(
          onPressed: run('not opened', () => wizard.answer(opened: false)),
          child: Text(l10n.rkwNotOpened),
        ),
        _Keys(slots: wizard.slots, test: test),
      ],
      WizardOpened(:final test, :final more) => [
        Text(l10n.rkwOpenedTitle, style: heading),
        if (!more) ...[
          const SizedBox(height: 8),
          Text(l10n.rkwNoMoreTests, style: hint),
        ],
        const SizedBox(height: 24),
        FilledButton(onPressed: onSave, child: Text(l10n.rkwSave)),
        const SizedBox(height: 8),
        if (more)
          OutlinedButton(
            onPressed: run('keep testing', wizard.keepTesting),
            child: Text(l10n.rkwKeepTesting),
          )
        else
          captureAgain,
        _Keys(slots: wizard.slots, test: test),
      ],
      WizardStuck(:final why) => [
        Text(switch (why) {
          ReaderKeyStuck.noReader => l10n.rkwNoReader,
          ReaderKeyStuck.noKeys => l10n.rkwNoCandidate,
          ReaderKeyStuck.allTested => l10n.rkwAllTested(wizard.testsRun),
          ReaderKeyStuck.tooMany => l10n.rkwTooMany(wizard.testsRun),
        }),
        const SizedBox(height: 24),
        // Capturing again would not reset the count.
        if (why != ReaderKeyStuck.tooMany) captureAgain,
        _Keys(slots: wizard.slots),
      ],
      WizardFailed(:final error) => [
        Text(switch (error) {
          ReaderKeyWizardError.busy => l10n.rkwErrorBusy,
          ReaderKeyWizardError.emulate => l10n.rkwErrorEmulate,
          ReaderKeyWizardError.storage => l10n.rkwErrorStorage,
          ReaderKeyWizardError.firmware => l10n.rkwErrorFirmware,
          ReaderKeyWizardError.noEmulationLog => l10n.rkwErrorNoLog,
          ReaderKeyWizardError.emulationLogCutShort => l10n.rkwErrorCutShort,
          ReaderKeyWizardError.emulationLogUnreadable =>
            l10n.rkwErrorUnreadable,
          ReaderKeyWizardError.stopUnconfirmed => l10n.rkwErrorStop,
          ReaderKeyWizardError.shadowUnreadable => l10n.rkwErrorShadow,
          ReaderKeyWizardError.engineUnavailable => l10n.rkwErrorEngine,
        }, style: TextStyle(color: colors.danger)),
        const SizedBox(height: 16),
        if (error.retryable)
          FilledButton(
            onPressed: run('retry', wizard.retry),
            child: Text(l10n.commonRetry),
          ),
      ],
    };
    return ListView(padding: const EdgeInsets.all(16), children: children);
  }
}

/// The keys to test per sector key, [test]'s marked, the blank card's too
/// when [test] leaves the sector key at it.
class _Keys extends StatelessWidget {
  const _Keys({required this.slots, this.test});

  final List<ReaderKeySlot> slots;
  final ReaderKeyTest? test;

  @override
  Widget build(BuildContext context) {
    if (slots.isEmpty) return const SizedBox.shrink();
    final l10n = context.l10n;
    final colors = context.appColors;
    final mono = TextStyle(fontFamily: 'monospace', color: colors.textPrimary);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 24),
        Text(l10n.rkwKeysTitle, style: TextStyle(color: colors.textSecondary)),
        for (final slot in slots)
          Card(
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
                  if (slot.nestedOnly)
                    Text(
                      l10n.rkwNestedOnly,
                      style: TextStyle(color: colors.textMuted),
                    ),
                  if (slot.crackFailed)
                    Text(
                      l10n.rkwCrackFailed,
                      style: TextStyle(color: colors.danger),
                    ),
                  if (slot.keys.isEmpty)
                    Text(
                      l10n.rkwSlotNoKeys,
                      style: TextStyle(color: colors.textMuted),
                    ),
                  for (final key in [
                    ...slot.keys,
                    if (test?.keys[slot.slot] case final blank?
                        when !slot.keys.contains(blank))
                      blank,
                  ])
                    if (test?.keys[slot.slot] == key)
                      Text(
                        '$key  · ${l10n.rkwTesting}',
                        style: mono.copyWith(
                          color: colors.accent,
                          fontWeight: FontWeight.w700,
                        ),
                      )
                    else
                      Text(key, style: mono),
                ],
              ),
            ),
          ),
      ],
    );
  }
}
