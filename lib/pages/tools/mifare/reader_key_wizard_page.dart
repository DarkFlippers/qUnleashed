import 'dart:async';

import 'package:flipperlib/flipperlib.dart';
import 'package:flutter/material.dart';

import '../../../components/dialogs/name.dart';
import '../../../components/name_rule.dart';
import '../../../components/path.dart';
import '../../../services/guarded.dart';
import '../../../services/localization/l10n.dart';
import '../../../services/logging.dart';
import '../../../theme/theme.dart';
import 'card_reader.dart';
import 'mfc_dump.dart';
import 'reader_key_device.dart';
import 'reader_key_wizard.dart';

/// Picks a saved dump: its name and the file's text, or null.
typedef DumpPicker = Future<({String name, String text})?> Function(
  BuildContext context,
);

/// Learn Reader Keys: a card's UID in - typed, a saved dump's or read off the
/// card - and a card the reader opens to out.
class ReaderKeyWizardPage extends StatefulWidget {
  const ReaderKeyWizardPage({
    super.key,
    required this.client,
    this.pickDump,
    this.readerFor,
    this.wizardFor,
  });

  /// The wizard binds whichever Flipper this has in front of the user when
  /// Start is tapped. ADR 0002.
  final FlipperClient client;

  /// Picks a saved dump for its card; without one, only a typed UID.
  final DumpPicker? pickDump;

  /// Reads the card held to the Flipper. A seam for tests; without one the
  /// Flipper in [client] reads.
  final CardReader Function()? readerFor;

  /// Builds the wizard for a card, the page owning and disposing it. A seam
  /// for tests; without one the wizard drives [client].
  final ReaderKeyWizard Function(MfcIdentity identity)? wizardFor;

  @override
  State<ReaderKeyWizardPage> createState() => _ReaderKeyWizardPageState();
}

/// Where the card the wizard emulates comes from.
enum _UidSource { typed, dump, read }

/// A saved dump picked for its card.
typedef _Dump = ({String name, MfcIdentity identity});

/// A card read off the Flipper: its identity, or null for a card that is no
/// MIFARE Classic.
typedef _Card = ({int sak, MfcIdentity? identity});

class _ReaderKeyWizardPageState extends State<ReaderKeyWizardPage> {
  final _uid = TextEditingController();
  _UidSource _source = _UidSource.typed;
  int _uidLength = 4;
  _Dump? _dump;
  _Card? _card;

  /// Waiting for a card to be held to the Flipper.
  CardReader? _reader;
  CardReadError? _readError;

  /// Start found no card in the source shown.
  bool _noCard = false;
  bool _notConnected = false;
  ReaderKeyWizard? _wizard;

  @override
  void dispose() {
    _uid.dispose();
    _reader?.cancel();
    // Stops an emulation still running: the reader would go on talking to it.
    _wizard?.dispose();
    super.dispose();
  }

  void _begin() {
    // Enter and a tap in one frame: a second wizard would emulate unseen.
    if (_wizard != null) return;
    final identity = switch (_source) {
      _UidSource.typed => switch (parseUid(_uid.text, length: _uidLength)) {
        final uid? => MfcIdentity.generated(uid: uid),
        null => null,
      },
      _UidSource.dump => _dump?.identity,
      _UidSource.read => _card?.identity,
    };
    final connected = widget.client.isConnected;
    if (identity == null || !connected) {
      setState(() {
        _noCard = identity == null;
        _notConnected = !connected;
      });
      return;
    }
    final wizard =
        widget.wizardFor?.call(identity) ??
        ReaderKeyWizard(
          device: FlipperReaderKeyDevice(widget.client),
          identity: identity,
        );
    setState(() => _wizard = wizard);
    unawaited(guarded('[ReaderKeyWizard] capture', wizard.startCapture));
  }

  Future<void> _pickDump(DumpPicker pick) async {
    final picked = await pick(context);
    if (picked == null || !mounted) return;
    final MfcIdentity identity;
    try {
      identity = MfcIdentity.parse(picked.text);
    } on FormatException catch (e) {
      LogService.warn('[ReaderKeyWizard] ${picked.name}: no card, $e');
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(content: Text(context.l10n.rkwDumpUnreadable(picked.name))),
        );
      return;
    }
    setState(() {
      _dump = (name: picked.name, identity: identity);
      _noCard = false;
    });
  }

  Future<void> _read() async {
    if (_reader != null) return;
    final reader = widget.readerFor?.call() ?? FlipperCardReader(widget.client);
    setState(() {
      _reader = reader;
      _readError = null;
      _noCard = false;
      _notConnected = false;
    });
    HeldCard? card;
    CardReadError? error;
    try {
      card = await reader.read();
    } on CardReadException catch (e) {
      error = e.error;
    } finally {
      // However the read ended: left set, Start would stay off.
      if (mounted) {
        setState(() {
          _reader = null;
          _readError = error;
          // A cancelled read keeps the card read before it.
          if (card case (:final uid, :final atqa, :final sak)) {
            _card = (
              sak: sak,
              identity: MfcIdentity.held(uid: uid, atqa: atqa, sak: sak),
            );
          }
        });
      }
    }
  }

  Future<void> _save(ReaderKeyWizard wizard, MfcDump dump) async {
    final l10n = context.l10n;
    final typed = await QNameDialog.show(
      context,
      title: l10n.rkwSaveTitle,
      rule: NameRule.ofBytes(deviceNameBudgetFor('nfc')),
      initial: dump.uidHex,
      suffixText: '.nfc',
      confirmLabel: l10n.rkwSave,
    );
    if (typed == null || !mounted) return;
    // Typed with its extension, it would be saved with two.
    final name = typed.toLowerCase().endsWith('.nfc')
        ? typed.substring(0, typed.length - 4)
        : typed;
    final messenger = ScaffoldMessenger.of(context);
    final saved = await wizard.save('/ext/nfc/$name.nfc', dump);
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
              source: _source,
              length: _uidLength,
              noCard: _noCard,
              dump: _dump,
              card: _card,
              reading: _reader != null,
              readError: _readError,
              notConnected: _notConnected,
              onSource: (source) => setState(() {
                // A read left waiting would keep the Flipper's NFC app open,
                // and the capture could not start.
                _reader?.cancel();
                _source = source;
                _noCard = false;
              }),
              onLength: (length) => setState(() {
                _uidLength = length;
                _noCard = false;
              }),
              onPickDump: switch (widget.pickDump) {
                final pick? => () => guarded(
                  '[ReaderKeyWizard] pick dump',
                  () => _pickDump(pick),
                ),
                null => null,
              },
              onRead: () => guarded('[ReaderKeyWizard] read card', _read),
              onCancelRead: () => _reader?.cancel(),
              onStart: _reader == null ? _begin : null,
            )
          : ListenableBuilder(
              listenable: wizard,
              builder: (context, _) => _Run(
                wizard: wizard,
                onSave: (dump) => guarded(
                  '[ReaderKeyWizard] save',
                  () => _save(wizard, dump),
                ),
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
  final uid = compactHexBytes(text.replaceAll(RegExp(r'[\s:]'), ''));
  if (uid == null || uid.length != length) return null;
  if (uid[0] == 0x88 || (uid.length == 7 && uid[3] == 0x88)) return null;
  return uid;
}

class _UidForm extends StatelessWidget {
  const _UidForm({
    required this.controller,
    required this.source,
    required this.length,
    required this.noCard,
    required this.dump,
    required this.card,
    required this.reading,
    required this.readError,
    required this.notConnected,
    required this.onSource,
    required this.onLength,
    required this.onPickDump,
    required this.onRead,
    required this.onCancelRead,
    required this.onStart,
  });

  final TextEditingController controller;
  final _UidSource source;
  final int length;

  /// Start found no card in [source].
  final bool noCard;
  final _Dump? dump;
  final _Card? card;
  final bool reading;
  final CardReadError? readError;
  final bool notConnected;
  final ValueChanged<_UidSource> onSource;
  final ValueChanged<int> onLength;

  /// Null where there is no dump to pick from.
  final VoidCallback? onPickDump;
  final VoidCallback onRead;
  final VoidCallback onCancelRead;

  /// Null while a card is read.
  final VoidCallback? onStart;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.appColors;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text(l10n.rkwIntro, style: TextStyle(color: colors.textSecondary)),
        const SizedBox(height: 16),
        SegmentedButton<_UidSource>(
          segments: [
            ButtonSegment(
              value: _UidSource.typed,
              label: Text(l10n.rkwSourceTyped),
            ),
            if (onPickDump != null)
              ButtonSegment(
                value: _UidSource.dump,
                label: Text(l10n.rkwSourceDump),
              ),
            ButtonSegment(
              value: _UidSource.read,
              label: Text(l10n.rkwSourceRead),
            ),
          ],
          selected: {source},
          onSelectionChanged: (s) => onSource(s.single),
        ),
        const SizedBox(height: 16),
        if (source == _UidSource.typed) ...[
          Text(
            l10n.rkwUidLengthLabel,
            style: TextStyle(color: colors.textSecondary),
          ),
          const SizedBox(height: 8),
          SegmentedButton<int>(
            segments: [
              for (final bytes in const [4, 7])
                ButtonSegment(
                  value: bytes,
                  label: Text(l10n.rkwUidBytes(bytes)),
                ),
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
              errorText: noCard ? l10n.rkwUidInvalid(length) : null,
            ),
            onSubmitted: (_) => onStart?.call(),
          ),
        ] else if (source == _UidSource.dump) ...[
          if (dump case (:final name, :final identity)) ...[
            Text(name, style: TextStyle(color: colors.textPrimary)),
            const SizedBox(height: 4),
            _CardIdentity(identity, hint: l10n.rkwDumpIdentityHint),
            const SizedBox(height: 12),
          ],
          OutlinedButton(
            onPressed: onPickDump,
            child: Text(l10n.rkwDumpChoose),
          ),
          if (noCard) ...[
            const SizedBox(height: 8),
            Text(l10n.rkwDumpNone, style: TextStyle(color: colors.danger)),
          ],
        ] else
          _ReadSource(
            card: card,
            reading: reading,
            error: readError,
            noCard: noCard,
            onRead: onRead,
            onCancel: onCancelRead,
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

/// The card read off the Flipper, the read waiting for one, or what went
/// wrong.
class _ReadSource extends StatelessWidget {
  const _ReadSource({
    required this.card,
    required this.reading,
    required this.error,
    required this.noCard,
    required this.onRead,
    required this.onCancel,
  });

  final _Card? card;
  final bool reading;
  final CardReadError? error;

  /// Start found no card read.
  final bool noCard;
  final VoidCallback onRead;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final danger = TextStyle(color: context.appColors.danger);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (card case (:final sak, :final identity)) ...[
          if (identity != null)
            _CardIdentity(identity, hint: l10n.rkwReadIdentityHint)
          else
            Text(l10n.rkwReadNotClassic(fileHex([sak])), style: danger),
          const SizedBox(height: 12),
        ],
        if (reading) ...[
          _Spinning(l10n.rkwReadHold),
          const SizedBox(height: 8),
          OutlinedButton(onPressed: onCancel, child: Text(l10n.commonCancel)),
        ] else
          OutlinedButton(onPressed: onRead, child: Text(l10n.rkwReadCard)),
        if (error case final error?) ...[
          const SizedBox(height: 8),
          Text(switch (error) {
            CardReadError.notConnected => l10n.mfErrorNotConnected,
            CardReadError.busy => l10n.rkwErrorBusy,
            CardReadError.firmware => l10n.rkwReadFirmware,
            CardReadError.failed => l10n.rkwReadFailed,
          }, style: danger),
        ] else if (noCard && card == null) ...[
          const SizedBox(height: 8),
          Text(l10n.rkwReadNone, style: danger),
        ],
      ],
    );
  }
}

/// What the reader has done so far in a capture the Flipper reports live.
class _LiveView extends StatelessWidget {
  const _LiveView(this.live);

  final LiveCaptureView live;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.appColors;
    final muted = TextStyle(color: colors.textSecondary);
    final mono = TextStyle(fontFamily: 'monospace', color: colors.textPrimary);
    String slotName(ReaderSlot slot) =>
        l10n.rkwSlotTitle('${slot.$1}', slot.$2.letter);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Spinning(switch (live) {
          LiveCaptureView(complete: true) => l10n.rkwLiveSettling(
            ReaderKeyWizard.liveSettle.inSeconds,
          ),
          LiveCaptureView(:final tries) when tries.isEmpty =>
            l10n.rkwLiveSearching,
          _ => l10n.rkwLiveListening,
        }),
        if (live.quiet) ...[
          const SizedBox(height: 8),
          Text(
            l10n.rkwLiveQuiet(ReaderKeyWizard.readerQuietAfter.inSeconds),
            style: TextStyle(color: colors.danger),
          ),
        ],
        if (live.tries.isNotEmpty) ...[
          const SizedBox(height: 16),
          for (final MapEntry(key: sector, value: count) in live.tries.entries)
            Row(
              children: [
                Expanded(child: Text(slotName(sector))),
                Text(l10n.rkwLiveTries(count), style: muted),
              ],
            ),
          const SizedBox(height: 16),
          Text(
            l10n.rkwLiveKeysTitle,
            style: TextStyle(
              color: colors.textPrimary,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 4),
          if (live.keys.isEmpty)
            Text(l10n.rkwLiveNoKeys, style: muted)
          else
            for (final (:slot, :key) in live.keys)
              Row(
                children: [
                  Expanded(child: Text(slotName(slot), style: muted)),
                  Text(key, style: mono),
                ],
              ),
        ],
      ],
    );
  }
}

/// A spinner beside [text], for work the user waits on.
class _Spinning extends StatelessWidget {
  const _Spinning(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      const SizedBox.square(
        dimension: 20,
        child: CircularProgressIndicator(strokeWidth: 2),
      ),
      const SizedBox(width: 12),
      Expanded(child: Text(text)),
    ],
  );
}

/// What the capture copies of a card, and [hint] on where it came from.
class _CardIdentity extends StatelessWidget {
  const _CardIdentity(this.identity, {required this.hint});

  final MfcIdentity identity;
  final String hint;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          context.l10n.rkwCardIdentity(
            fileHex(identity.uid),
            fileHex(identity.atqa),
            fileHex([identity.sak]),
            identity.type.fileName,
          ),
          style: TextStyle(color: colors.textSecondary),
        ),
        const SizedBox(height: 4),
        Text(hint, style: TextStyle(color: colors.textMuted, fontSize: 12)),
      ],
    );
  }
}

class _Run extends StatelessWidget {
  const _Run({required this.wizard, required this.onSave});

  final ReaderKeyWizard wizard;

  /// Saves the card the reader opened to.
  final ValueChanged<MfcDump> onSave;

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
        _Spinning(switch (state) {
          WizardBusy(finishing: true) => l10n.rkwWorking,
          _ => l10n.rkwStarting,
        }),
      ],
      WizardCapturing(:final live) => [
        Text(l10n.rkwHoldStill, style: heading),
        const SizedBox(height: 8),
        Text(
          live == null
              ? l10n.rkwHoldStillHint
              : l10n.rkwLiveHint(ReaderKeyWizard.liveSettle.inSeconds),
          style: hint,
        ),
        if (live != null) ...[const SizedBox(height: 16), _LiveView(live)],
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
      WizardOpened(:final test, :final dump, :final more) => [
        Text(l10n.rkwOpenedTitle, style: heading),
        if (!more) ...[
          const SizedBox(height: 8),
          Text(l10n.rkwNoMoreTests, style: hint),
        ],
        const SizedBox(height: 24),
        FilledButton(onPressed: () => onSave(dump), child: Text(l10n.rkwSave)),
        const SizedBox(height: 8),
        if (more)
          OutlinedButton(
            onPressed: run('keep testing', wizard.keepTesting),
            child: Text(l10n.rkwKeepTesting),
          )
        else if (wizard.canCapture)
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
        if (wizard.canCapture) captureAgain,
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
                  for (final key in {...slot.keys, ?test?.keys[slot.slot]})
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
