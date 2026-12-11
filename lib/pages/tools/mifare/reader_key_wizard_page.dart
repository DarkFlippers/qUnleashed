import 'dart:async';

import 'package:flipperlib/flipperlib.dart';
import 'package:flutter/material.dart';

import '../../../components/dialogs/name.dart';
import '../../../components/flipper_screen.dart';
import '../../../components/name_rule.dart';
import '../../../components/path.dart';
import '../../../components/pulse_rings.dart';
import '../../../components/step_strip.dart';
import '../../../components/two_pane.dart';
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

  /// The card in the source shown; null until there is one.
  MfcIdentity? get _identity => switch (_source) {
    _UidSource.typed => switch (parseUid(_uid.text, length: _uidLength)) {
      final uid? => MfcIdentity.generated(uid: uid),
      null => null,
    },
    _UidSource.dump => _dump?.identity,
    _UidSource.read => _card?.identity,
  };

  void _begin() {
    // Enter and a tap in one frame: a second wizard would emulate unseen.
    if (_wizard != null) return;
    final identity = _identity;
    if (identity == null) return;
    if (!widget.client.isConnected) {
      setState(() => _notConnected = true);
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
    setState(() => _dump = (name: picked.name, identity: identity));
  }

  Future<void> _read() async {
    if (_reader != null) return;
    final reader = widget.readerFor?.call() ?? FlipperCardReader(widget.client);
    setState(() {
      _reader = reader;
      _readError = null;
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
          // The typed UID decides Start and what the screen shows.
          ? ListenableBuilder(
              listenable: _uid,
              builder: (context, _) => _CardStep(
                controller: _uid,
                source: _source,
                length: _uidLength,
                identity: _identity,
                dump: _dump,
                card: _card,
                reading: _reader != null,
                readError: _readError,
                notConnected: _notConnected,
                onSource: (source) => setState(() {
                  // A read left waiting would keep the Flipper's NFC app
                  // open, and the capture could not start.
                  _reader?.cancel();
                  _source = source;
                }),
                onLength: (length) => setState(() => _uidLength = length),
                onPickDump: switch (widget.pickDump) {
                  final pick? => () => guarded(
                    '[ReaderKeyWizard] pick dump',
                    () => _pickDump(pick),
                  ),
                  null => null,
                },
                onRead: () => guarded('[ReaderKeyWizard] read card', _read),
                onCancelRead: () => _reader?.cancel(),
                onStart: _reader == null && _identity != null ? _begin : null,
              ),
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

/// Step 1: the card the Flipper is to be - its UID typed, a saved dump's, or
/// read off a card - beside the blank card the reader will meet.
class _CardStep extends StatelessWidget {
  const _CardStep({
    required this.controller,
    required this.source,
    required this.length,
    required this.identity,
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

  /// The card in [source]; null until there is one.
  final MfcIdentity? identity;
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

  /// Null until there is a card, and while one is read.
  final VoidCallback? onStart;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.appColors;
    final digits = length * 2;
    final hint = TextStyle(color: colors.textSecondary, fontSize: 13);
    return TwoPane(
      header: StepStrip(
        labels: [
          l10n.rkwStepCard,
          l10n.rkwStepCapture,
          l10n.rkwStepTest,
          l10n.rkwStepSave,
        ],
        current: 0,
      ),
      start: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 22,
        children: [
          _Heading(l10n.rkwCardHeading),
          _Labelled(
            label: l10n.rkwUidFrom,
            child: SegmentedButton<_UidSource>(
              segments: [
                ButtonSegment(
                  value: _UidSource.typed,
                  label: Text(l10n.rkwSourceTyped),
                ),
                ButtonSegment(
                  value: _UidSource.read,
                  label: Text(l10n.rkwSourceRead),
                ),
                if (onPickDump != null)
                  ButtonSegment(
                    value: _UidSource.dump,
                    label: Text(l10n.rkwSourceDump),
                  ),
              ],
              selected: {source},
              onSelectionChanged: (s) => onSource(s.single),
            ),
          ),
          ...switch (source) {
            _UidSource.typed => [
              _Labelled(
                label: l10n.rkwUidLengthLabel,
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: SegmentedButton<int>(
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
                ),
              ),
              _UidField(
                controller: controller,
                digits: digits,
                ready: identity != null,
                onSubmitted: onStart,
              ),
            ],
            _UidSource.dump => [_DumpSource(dump: dump, onPick: onPickDump!)],
            _UidSource.read => [
              _ReadSource(
                card: card,
                reading: reading,
                error: readError,
                onRead: onRead,
                onCancel: onCancelRead,
              ),
            ],
          },
          if (notConnected)
            Text(
              l10n.mfErrorNotConnected,
              style: TextStyle(color: colors.danger),
            ),
          Wrap(
            spacing: 16,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              FilledButton(onPressed: onStart, child: Text(l10n.rkwStart)),
              Text(switch (source) {
                _ when identity != null => l10n.rkwStartReady,
                _UidSource.typed => l10n.rkwStartNeedUid(digits),
                _UidSource.dump => l10n.rkwDumpNone,
                _UidSource.read => l10n.rkwReadNone,
              }, style: hint),
            ],
          ),
        ],
      ),
      end: _CardScreen(
        identity: identity,
        waiting: switch (source) {
          _UidSource.typed => l10n.rkwScreenWaitUid(digits),
          _UidSource.dump => l10n.rkwScreenWaitDump,
          _UidSource.read => l10n.rkwScreenWaitCard,
        },
        from: switch (source) {
          _ when identity == null => null,
          _UidSource.typed => null,
          _UidSource.dump => l10n.rkwScreenFromDump(dump!.name),
          _UidSource.read => l10n.rkwScreenFromRead,
        },
      ),
    );
  }
}

/// A step's heading, over its controls.
class _Heading extends StatelessWidget {
  const _Heading(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Text(
    text,
    style: TextStyle(
      color: context.appColors.textPrimary,
      fontSize: 24,
      fontWeight: FontWeight.w800,
      height: 1.25,
    ),
  );
}

/// [child] under a small [label].
class _Labelled extends StatelessWidget {
  const _Labelled({required this.label, required this.child});

  final String label;
  final Widget child;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: 8,
    children: [
      Text(
        label,
        style: TextStyle(color: context.appColors.textSecondary, fontSize: 13),
      ),
      child,
    ],
  );
}

/// The UID typed, counting its hex digits as they come.
class _UidField extends StatelessWidget {
  const _UidField({
    required this.controller,
    required this.digits,
    required this.ready,
    required this.onSubmitted,
  });

  final TextEditingController controller;

  /// How many hex digits the UID takes.
  final int digits;

  /// The UID typed is a card's.
  final bool ready;
  final VoidCallback? onSubmitted;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.appColors;
    final typed = controller.text.replaceAll(RegExp(r'[\s:]'), '').length;
    return TextField(
      controller: controller,
      autocorrect: false,
      textCapitalization: TextCapitalization.characters,
      style: const TextStyle(
        fontFamily: 'monospace',
        fontSize: 20,
        letterSpacing: 3,
      ),
      decoration: InputDecoration(
        labelText: l10n.rkwUidLabel,
        hintText: digits == 8 ? '04A1B2C3' : '04A1B2C3D4E5F6',
        helperText: ready
            ? l10n.rkwUidReady(digits)
            : l10n.rkwUidDigits(typed, digits),
        helperStyle: TextStyle(
          color: ready ? colors.success : colors.textSecondary,
        ),
        // All of them typed and still no card: not hex, or a cascade tag.
        errorText: !ready && typed >= digits
            ? l10n.rkwUidInvalid(digits ~/ 2)
            : null,
      ),
      onSubmitted: (_) => onSubmitted?.call(),
    );
  }
}

/// The saved dump picked, or the button to pick one.
class _DumpSource extends StatelessWidget {
  const _DumpSource({required this.dump, required this.onPick});

  final _Dump? dump;
  final VoidCallback onPick;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.appColors;
    final dump = this.dump;
    if (dump == null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 8,
        children: [
          OutlinedButton.icon(
            onPressed: onPick,
            style: OutlinedButton.styleFrom(
              minimumSize: const Size.fromHeight(56),
            ),
            icon: const Icon(Icons.folder_outlined),
            label: Text(l10n.rkwDumpChoose),
          ),
          Text(
            l10n.rkwDumpChooseHint,
            style: TextStyle(color: colors.textSecondary, fontSize: 12),
          ),
        ],
      );
    }
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
      decoration: BoxDecoration(
        color: colors.card,
        border: Border.all(color: colors.divider),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        spacing: 12,
        children: [
          Icon(Icons.sd_card_outlined, color: colors.textSecondary),
          Expanded(
            child: Text(
              dump.name,
              style: TextStyle(
                color: colors.textPrimary,
                fontSize: 15,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          OutlinedButton(onPressed: onPick, child: Text(l10n.rkwDumpChange)),
        ],
      ),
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
    required this.onRead,
    required this.onCancel,
  });

  final _Card? card;
  final bool reading;
  final CardReadError? error;
  final VoidCallback onRead;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.appColors;
    final danger = TextStyle(color: colors.danger);
    if (reading) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 14,
        children: [
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: colors.card,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Row(
              spacing: 18,
              children: [
                PulseRings(
                  child: Icon(
                    Icons.contactless_outlined,
                    color: colors.textPrimary,
                  ),
                ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: 4,
                    children: [
                      Text(
                        l10n.rkwReading,
                        style: TextStyle(
                          color: colors.textPrimary,
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      Text(
                        l10n.rkwReadHold,
                        style: TextStyle(
                          color: colors.textSecondary,
                          fontSize: 13,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          OutlinedButton(onPressed: onCancel, child: Text(l10n.commonCancel)),
        ],
      );
    }
    final card = this.card;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 14,
      children: [
        if (card == null && error == null)
          Text(
            l10n.rkwReadIntro,
            style: TextStyle(color: colors.textSecondary, fontSize: 15),
          ),
        if (card case (:final sak, :final identity))
          if (identity != null)
            Row(
              spacing: 10,
              children: [
                Icon(Icons.check, size: 18, color: colors.success),
                Expanded(
                  child: Text(
                    l10n.rkwReadDone(_typeName(context, identity.type)),
                  ),
                ),
              ],
            )
          else
            Text(l10n.rkwReadNotClassic(fileHex([sak])), style: danger),
        if (error case final error?)
          Text(switch (error) {
            CardReadError.notConnected => l10n.mfErrorNotConnected,
            CardReadError.busy => l10n.rkwErrorBusy,
            CardReadError.firmware => l10n.rkwReadFirmware,
            CardReadError.failed => l10n.rkwReadFailed,
          }, style: danger),
        OutlinedButton.icon(
          onPressed: onRead,
          icon: const Icon(Icons.contactless_outlined),
          label: Text(card == null ? l10n.rkwReadCard : l10n.rkwReadAgain),
        ),
      ],
    );
  }
}

/// A MIFARE Classic type as people name it.
String _typeName(BuildContext context, MfcType type) =>
    context.l10n.rkwCardType(type == MfcType.mini ? 'Mini' : type.fileName);

/// The blank card the Flipper is, as the reader meets it: [waiting] until
/// there is a card, then its identity, and [from] where it came.
class _CardScreen extends StatelessWidget {
  const _CardScreen({required this.identity, this.waiting = '', this.from});

  final MfcIdentity? identity;
  final String waiting;
  final String? from;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return FlipperScreenPanel(
      caption: l10n.rkwScreenCardCaption,
      children: [
        Text(l10n.rkwScreenBlank, style: const TextStyle(fontSize: 38)),
        const ScreenRule(),
        if (identity case final identity?)
          ScreenFacts([
            (l10n.rkwFactUid, Text(fileHex(identity.uid))),
            (l10n.rkwFactAtqa, Text(fileHex(identity.atqa))),
            (l10n.rkwFactSak, Text(fileHex([identity.sak]))),
            (l10n.rkwFactType, Text(_typeName(context, identity.type))),
            (l10n.rkwFactKeys, Text(l10n.rkwScreenBlankKeys)),
          ])
        else
          Text(waiting, style: const TextStyle(fontSize: 24)),
        if (from case final from?) ...[
          const ScreenRule(),
          Text(from, style: const TextStyle(fontSize: 20)),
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
    final identity = wizard.identity;
    final step = switch (state) {
      WizardCapturing() => 1,
      WizardTesting() || WizardOpened() => 2,
      WizardStuck(why: ReaderKeyStuck.noReader || ReaderKeyStuck.noKeys) => 1,
      WizardStuck() => 2,
      _ => wizard.testing ? 2 : 1,
    };
    final keys = wizard.slots.fold(0, (n, slot) => n + slot.keys.length);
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
    return TwoPane(
      header: StepStrip(
        labels: [
          l10n.rkwStepCardDone(fileHex(identity.uid, separator: '')),
          step > 1 ? l10n.rkwStepCaptureDone(keys) : l10n.rkwStepCapture,
          l10n.rkwStepTest,
          l10n.rkwStepSave,
        ],
        current: step,
      ),
      start: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      ),
      end: _CardScreen(identity: identity),
    );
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
