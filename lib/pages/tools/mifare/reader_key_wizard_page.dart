import 'dart:async';
import 'dart:math' show Random;

import 'package:flipperlib/flipperlib.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../components/fit_text.dart';
import '../../../components/cardlist.dart';
import '../../../components/check_line.dart';
import '../../../components/format.dart';
import '../../../components/hex_input/hex_cells_view.dart';
import '../../../components/hex_input/hex_input_controller.dart';
import '../../../components/hex_input/hex_pad.dart';
import '../../../components/hex_slots.dart';
import '../../../components/icon.dart';
import '../../../components/info_button.dart';
import '../../../components/info_panel.dart';
import '../../../components/key_cap.dart';
import '../../../components/name_rule.dart';
import '../../../components/notice.dart';
import '../../../components/path.dart';
import '../../../components/pulse_rings.dart';
import '../../../components/sensitive_surface.dart';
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

part 'reader_key_capture_step.dart';
part 'reader_key_save_step.dart';
part 'reader_key_test_step.dart';

/// Picks a saved dump: its name and the file's text, or null.
typedef DumpPicker = Future<({String name, String text})?> Function(
  BuildContext context,
);

/// Classic for registration: a card's UID in - typed, a saved dump's or read
/// off the card - and a card the reader opens to out.
class ReaderKeyWizardPage extends StatefulWidget {
  const ReaderKeyWizardPage({
    super.key,
    required this.client,
    this.pickDump,
    this.readerFor,
    this.wizardFor,
    this.random,
  });

  /// The wizard binds whichever Flipper this has in front of the user when
  /// Start is tapped. ADR 0002.
  final FlipperClient client;

  /// Picks a saved dump for its card; without one, the Dump source is not
  /// offered.
  final DumpPicker? pickDump;

  /// Reads the card held to the Flipper. A seam for tests; without one the
  /// Flipper in [client] reads.
  final CardReader Function()? readerFor;

  /// Builds the wizard for a card, the page owning and disposing it. A seam
  /// for tests; without one the wizard drives [client].
  final ReaderKeyWizard Function(MfcIdentity identity)? wizardFor;

  /// Rolls the die's UIDs. A seam for tests; without one, a [Random] of the
  /// page's own.
  final Random? random;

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
  /// The UID typed on a desktop.
  final _uid = TextEditingController();

  /// The UID typed on Android and iOS, on the hex pad.
  late final _uidCells = HexInputController(
    _uidLength * 2,
    area: '[ReaderKeyWizard]',
    focusLabel: 'uid cells',
  )..addListener(_uidTyped);

  /// The hex pad is up at the bottom of the page. A tap on a cell puts it
  /// there; Back, a tap on the page, another source or the UID's last digit
  /// going in, typed or rolled, put it away.
  bool _padOpen = false;

  /// Only the last digit going in, typed or rolled, puts the pad away: a
  /// full UID reopened for a fix keeps it.
  bool _uidComplete = false;

  _UidSource _source = _UidSource.typed;
  int _uidLength = 4;

  /// A UID is no secret: plain [Random] will do.
  late final _random = widget.random ?? Random();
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
    _uidCells.dispose();
    _reader?.cancel();
    // Stops an emulation still running: the reader would go on talking to it.
    _wizard?.dispose();
    super.dispose();
  }

  bool get _onPad => HexPad.replacesKeyboard(context);

  /// The card in the source shown; null until there is one.
  MfcIdentity? get _identity => switch (_source) {
    _UidSource.typed => switch (parseUid(
      _onPad ? _uidCells.value ?? '' : _uid.text,
      length: _uidLength,
    )) {
      final uid? => MfcIdentity.generated(uid: uid),
      null => null,
    },
    _UidSource.dump => _dump?.identity,
    _UidSource.read => _card?.identity,
  };

  /// The UID's last digit puts the pad away, so that Start is in view.
  void _uidTyped() {
    final complete = _uidCells.value != null;
    if (complete && !_uidComplete && _padOpen) {
      setState(() => _padOpen = false);
    }
    _uidComplete = complete;
  }

  /// Puts a random UID in, one a real tag could have. On the pad it counts
  /// as the last digit going in: it puts the pad away unless the UID was
  /// already whole.
  void _rollUid() {
    final hex = fileHex(
      MfcIdentity.randomUid(_uidLength, _random),
      separator: '',
    );
    if (_onPad) {
      _uidCells.fill(hex);
    } else {
      _uid.value = TextEditingValue(
        text: hex,
        selection: TextSelection.collapsed(offset: hex.length),
      );
    }
  }

  void _openPad() {
    if (!_padOpen) setState(() => _padOpen = true);
  }

  void _closePad() {
    if (_padOpen) setState(() => _padOpen = false);
  }

  void _begin() {
    // Enter and a tap in one frame: a second wizard would emulate unseen.
    if (_wizard != null) return;
    // A read still closing holds the Flipper's NFC app, and Enter does not
    // wait for Start to be offered.
    if (_reader != null) return;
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
      LogService.warn('[ReaderKeyWizard] "${picked.name}.nfc": no card, $e');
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

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final wizard = _wizard;
    final platform = Theme.of(context).platform;
    // Only a cell opens it, and another source closes it.
    final padUp = wizard == null && _padOpen;
    // Android's Back puts the pad away before it leaves the page, as it does
    // a keyboard; the app bar's arrow still leaves, and so does iOS's swipe.
    final backClosesPad = padUp && platform == TargetPlatform.android;
    final navigator = Navigator.of(context);
    return PopScope(
      canPop: !backClosesPad,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _closePad();
      },
      child: Scaffold(
        backgroundColor: colors.background,
        appBar: AppBar(
          backgroundColor: colors.accent,
          foregroundColor: colors.onAccent,
          leading: backClosesPad && navigator.canPop()
              ? BackButton(onPressed: navigator.pop)
              : null,
          title: FitText.line(child: Text(context.l10n.toolReaderKeys)),
        ),
        body: wizard == null
            ? Column(
                children: [
                  Expanded(
                    // A tap on the page puts the pad away; one on a control,
                    // a cell among them, is the control's.
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: padUp ? _closePad : null,
                      child: _cardStep(),
                    ),
                  ),
                  if (padUp) HexPadDock(controller: _uidCells),
                ],
              )
            : ListenableBuilder(
                listenable: wizard,
                builder: (context, _) => _Run(wizard: wizard),
              ),
      ),
    );
  }

  /// Step 1, rebuilt as the UID is typed: it decides Start and what the
  /// screen shows.
  Widget _cardStep() => ListenableBuilder(
    listenable: Listenable.merge([_uid, _uidCells]),
    builder: (context, _) => _CardStep(
      controller: _uid,
      uidCells: _onPad ? _uidCells : null,
      onOpenPad: _openPad,
      onRollUid: _rollUid,
      // Read at the key press, not at the last build: a hardware Enter can
      // come in the frame of the UID's last digit.
      onSubmitUid: _begin,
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
        _padOpen = false;
      }),
      onLength: (length) {
        setState(() => _uidLength = length);
        _uidCells.resize(length * 2);
      },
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
  );
}

final _uidSeparators = RegExp(r'[\s:]');

/// [text] without the spaces and colons a UID is typed or pasted with.
String _uidDigits(String text) => text.replaceAll(_uidSeparators, '');

/// [length] bytes of hex, spaces and colons allowed between them; null
/// otherwise, or for a UID with a cascade tag.
@visibleForTesting
List<int>? parseUid(String text, {required int length}) {
  final uid = compactHexBytes(_uidDigits(text));
  if (uid == null || uid.length != length) return null;
  return MfcIdentity.hasCascadeTag(uid) ? null : uid;
}

/// Why [text] is no card's UID of [digits] hex digits, once that many are
/// typed: not hex, too long, or a cascade tag. Null while it is typed, and
/// for a card's.
String? _uidRefusal(L10n l10n, String text, int digits) {
  final hex = _uidDigits(text);
  if (hex.length < digits) return null;
  final uid = compactHexBytes(hex);
  if (uid == null || uid.length * 2 != digits) {
    return l10n.rkwUidInvalid(digits ~/ 2);
  }
  return MfcIdentity.hasCascadeTag(uid) ? l10n.rkwUidCascade : null;
}

/// Step 1: the card the Flipper is to be - its UID typed, a saved dump's, or
/// read off a card - beside the blank card the reader will meet.
class _CardStep extends StatelessWidget {
  const _CardStep({
    required this.controller,
    required this.uidCells,
    required this.onOpenPad,
    required this.onRollUid,
    required this.onSubmitUid,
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

  /// The UID typed on a desktop.
  final TextEditingController controller;

  /// The UID typed on the hex pad, on Android and iOS; null on a desktop,
  /// which types it into [controller].
  final HexInputController? uidCells;
  final VoidCallback onOpenPad;

  /// Puts a random UID in.
  final VoidCallback onRollUid;

  /// Starts with the UID typed on the pad, if it is a card's.
  final VoidCallback onSubmitUid;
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

  /// Null where the page has no [DumpPicker].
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
    final hint = colors.small;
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
                  label: FitText.words(
                    alignment: Alignment.center,
                    child: Text(
                      l10n.rkwSourceTyped,
                      textAlign: TextAlign.center,
                    ),
                  ),
                ),
                ButtonSegment(
                  value: _UidSource.read,
                  label: FitText.words(
                    alignment: Alignment.center,
                    child: Text(
                      l10n.rkwSourceRead,
                      textAlign: TextAlign.center,
                    ),
                  ),
                ),
                if (onPickDump != null)
                  ButtonSegment(
                    value: _UidSource.dump,
                    label: FitText.words(
                      alignment: Alignment.center,
                      child: Text(
                        l10n.rkwSourceDump,
                        textAlign: TextAlign.center,
                      ),
                    ),
                  ),
              ],
              selected: {source},
              onSelectionChanged: (s) => onSource(s.single),
              // A third of a phone has no room for the tick as well: "Enter
              // UID" would take two lines. The fill says which is chosen.
              showSelectedIcon: false,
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
                    // As the source's above it.
                    showSelectedIcon: false,
                  ),
                ),
              ),
              if (uidCells case final cells?)
                _UidCells(
                  controller: cells,
                  digits: digits,
                  ready: identity != null,
                  onTap: onOpenPad,
                  onRoll: onRollUid,
                  onSubmitted: onSubmitUid,
                )
              else
                _UidField(
                  controller: controller,
                  digits: digits,
                  ready: identity != null,
                  onRoll: onRollUid,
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
        typed: uidCells?.cells.typed ?? _uidDigits(controller.text),
        slots: source == _UidSource.typed ? length : null,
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

/// A step's heading, over its controls, with [hint] under it.
class _Heading extends StatelessWidget {
  const _Heading(this.text, {this.hint, this.hintColor});

  final String text;
  final String? hint;

  /// The hint's ink; the secondary one if null.
  final Color? hintColor;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final heading = Text(
      text,
      style: TextStyle(
        color: colors.textPrimary,
        fontSize: 24,
        fontWeight: FontWeight.w800,
        height: 1.25,
      ),
    );
    final hint = this.hint;
    if (hint == null) return heading;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 8,
      children: [
        heading,
        Text(hint, style: colors.hint.copyWith(color: hintColor)),
      ],
    );
  }
}

/// The run's text, styled in one place.
extension _Styles on QAppColors {
  /// Labels and captions.
  TextStyle get small => TextStyle(color: textSecondary, fontSize: 13);

  /// What matters least: notes, what comes next.
  TextStyle get note => TextStyle(color: textMuted, fontSize: 13);

  /// A key.
  TextStyle get mono =>
      TextStyle(fontFamily: 'monospace', fontSize: 15, color: textPrimary);

  /// A section's title on a panel.
  TextStyle get section =>
      TextStyle(color: textPrimary, fontSize: 14, fontWeight: FontWeight.w600);

  /// A step's hint under its heading.
  TextStyle get hint => TextStyle(color: textSecondary, height: 1.4);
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
    required this.onRoll,
    required this.onSubmitted,
  });

  final TextEditingController controller;

  /// How many hex digits the UID takes.
  final int digits;

  /// The UID typed is a card's.
  final bool ready;
  final VoidCallback onRoll;
  final VoidCallback? onSubmitted;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.appColors;
    final typed = _uidDigits(controller.text).length;
    return TextField(
      controller: controller,
      autocorrect: false,
      enableSuggestions: false,
      enableIMEPersonalizedLearning: false,
      textCapitalization: TextCapitalization.characters,
      style: const TextStyle(
        fontFamily: 'monospace',
        fontSize: 20,
        letterSpacing: 3,
      ),
      decoration: InputDecoration(
        labelText: l10n.rkwUidLabel,
        hintText: digits == 8 ? '04A1B2C3' : '04A1B2C3D4E5F6',
        suffixIcon: _RollUid(onRoll: onRoll),
        helperText: ready
            ? l10n.rkwUidReady(digits)
            : l10n.rkwUidDigits(typed, digits),
        helperStyle: TextStyle(
          color: ready ? colors.success : colors.textSecondary,
        ),
        errorText: _uidRefusal(l10n, controller.text, digits),
        errorMaxLines: 3,
      ),
      onSubmitted: (_) => onSubmitted?.call(),
    );
  }
}

/// The UID typed on the hex pad: a cell for each digit, in pairs as its
/// bytes, counting them as they come.
class _UidCells extends StatelessWidget {
  const _UidCells({
    required this.controller,
    required this.digits,
    required this.ready,
    required this.onTap,
    required this.onRoll,
    required this.onSubmitted,
  });

  final HexInputController controller;

  /// How many hex digits the UID takes.
  final int digits;

  /// The UID typed is a card's.
  final bool ready;
  final VoidCallback onTap;
  final VoidCallback onRoll;
  final VoidCallback? onSubmitted;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.appColors;
    final filled = controller.cells.filled;
    final error = switch (controller.pasteMiss) {
      HexPasteMiss.noValue => l10n.rkwUidClipboardNoUid(digits ~/ 2),
      HexPasteMiss.unreadable => l10n.keyDictsClipboardUnreadable,
      null => _uidRefusal(l10n, controller.cells.typed, digits),
    };
    final cells = HexCellsKeyboard(
      controller: controller,
      onSubmit: onSubmitted,
      child: HexCellsView(
        controller: controller,
        label: l10n.rkwUidLabel,
        group: 2,
        fill: colors.card,
        onTap: () {
          onTap();
          // The pad comes up over the bottom of the page, where the cells may
          // be.
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!context.mounted) return;
            unawaited(
              guarded(
                '[ReaderKeyWizard] show the UID',
                () => Scrollable.ensureVisible(
                  context,
                  duration: const Duration(milliseconds: 200),
                  alignmentPolicy:
                      ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
                ),
              ),
            );
          });
        },
      ),
    );
    return _Labelled(
      label: l10n.rkwUidLabel,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 6,
        children: [
          // The die at the cells' end, where a desktop's field has it, and
          // outside the cells' keys: Enter on the die rolls, rather than
          // starting with the UID it was about to replace.
          Row(
            spacing: 4,
            children: [
              Expanded(child: cells),
              _RollUid(onRoll: onRoll),
            ],
          ),
          Text(
            error ??
                (ready
                    ? l10n.rkwUidReady(digits)
                    : l10n.rkwUidDigits(filled, digits)),
            style: TextStyle(
              color: error != null
                  ? colors.danger
                  : ready
                  ? colors.success
                  : colors.textSecondary,
              fontSize: 12,
            ),
          ),
        ],
      ),
    );
  }
}

/// The die at the UID's end: a tap puts a random UID in.
class _RollUid extends StatelessWidget {
  const _RollUid({required this.onRoll});

  final VoidCallback onRoll;

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: context.l10n.rkwUidRandom,
    onPressed: onRoll,
    // The die is 13 cells across: at 26 each cell is two points, as the
    // 14-cell NFC and RFID icons are at 28 in Key Dictionaries.
    icon: QIcon(
      asset: 'assets/ic/action/dice.svg',
      color: context.appColors.textPrimary,
      size: 26,
    ),
  );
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
            child: SensitiveText(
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
                      Text(l10n.rkwReadHold, style: colors.small),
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

/// Every key of [MfcDump.blankOf]'s card.
const _blankKey = 'FFFFFFFFFFFF';

/// The blank card the Flipper is, as the reader meets it: its UID filling
/// [slots] as it is typed and [waiting] until there is a card, then its
/// identity, and [from] where it came.
class _CardScreen extends StatelessWidget {
  const _CardScreen({
    required this.identity,
    this.typed = '',
    this.slots,
    this.waiting = '',
    this.from,
    this.status,
  });

  final MfcIdentity? identity;

  /// The UID's hex digits typed so far, while there is no card.
  final String typed;

  /// How many bytes the UID typed takes; null where it is not typed.
  final int? slots;
  final String waiting;
  final String? from;

  /// What the Flipper is doing as this card.
  final InfoPanelStatus? status;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.appColors;
    final identity = this.identity;
    final mono = colors.mono;
    return InfoPanel(
      caption: l10n.rkwScreenCardCaption,
      status: status,
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 6,
          children: [
            if (identity != null)
              HexSlots(digits: identity.uidHex, bytes: identity.uid.length)
            else if (slots case final slots?)
              HexSlots(digits: typed, bytes: slots),
            Text(
              identity == null
                  ? waiting
                  : l10n.rkwScreenBlankOf(_typeName(context, identity.type)),
              style: TextStyle(
                color: identity == null
                    ? colors.textMuted
                    : colors.textSecondary,
                fontSize: 15,
              ),
            ),
          ],
        ),
        if (identity != null) ...[
          InfoPanel.divider(context),
          FactTable([
            (l10n.rkwFactAtqa, Text(fileHex(identity.atqa), style: mono)),
            (l10n.rkwFactSak, Text(fileHex([identity.sak]), style: mono)),
            (
              l10n.rkwFactKeys,
              Text(
                l10n.rkwScreenBlankKeys(_blankKey),
                style: TextStyle(color: colors.textPrimary, fontSize: 15),
              ),
            ),
          ]),
        ],
        if (from case final from?) ...[
          InfoPanel.divider(context),
          Text(from, style: colors.note),
        ],
      ],
    );
  }
}

class _Run extends StatelessWidget {
  const _Run({required this.wizard});

  final ReaderKeyWizard wizard;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    // Sorted afresh each read.
    final slots = wizard.slots;
    final colors = context.appColors;
    VoidCallback run(String what, Future<void> Function() task) =>
        () => guarded('[ReaderKeyWizard] $what', task);
    final captureAgain = (
      label: l10n.rkwCaptureAgain,
      onPressed: run('capture', wizard.startCapture),
    );
    final testDeeper = (
      label: l10n.rkwTestDeeper,
      onPressed: run('test deeper', wizard.testDeeper),
    );
    final state = wizard.state;
    final identity = wizard.identity;
    final step = switch (state) {
      WizardCapturing() => 1,
      WizardTesting() => 2,
      WizardOpened() => 3,
      WizardStuck(why: ReaderKeyStuck.noReader || ReaderKeyStuck.noKeys) => 1,
      WizardStuck() => 2,
      _ => wizard.test == null ? 1 : 2,
    };
    final keys = slots.fold(0, (n, slot) => n + slot.keys.length);
    final children = switch (state) {
      // Idle never reaches a frame: Start begins the round at once.
      WizardIdle() || WizardBusy() => [
        CheckLine(switch (state) {
          WizardBusy(finishing: true) => l10n.rkwWorking,
          _ => l10n.rkwStarting,
        }, state: CheckState.busy),
      ],
      WizardCapturing() => [
        _CaptureStep(state: state, onStop: run('finish', wizard.finishCapture)),
      ],
      WizardCaptured() => [
        _CapturedStep(
          state: state,
          keys: keys,
          deeper: wizard.deeper,
          onDeeper: (value) => wizard.deeper = value,
          onTest: run('test', wizard.startTesting),
          onCaptureAgain: wizard.canCapture
              ? run('capture', wizard.startCapture)
              : null,
        ),
      ],
      WizardTesting() => [
        _TestStep(
          state: state,
          history: wizard.history,
          onOpened: run('opened', () => wizard.answer(opened: true)),
          onShut: run('not opened', () => wizard.answer(opened: false)),
          onRepeat: run('repeat', wizard.repeatTest),
          onStop: run('stop testing', wizard.stopTesting),
        ),
      ],
      WizardStopped(:final test) => [
        _Heading(
          l10n.rkwStoppedTitle,
          hint: l10n.rkwStoppedHint(wizard.testsRun, test.number),
        ),
        const SizedBox(height: 24),
        Wrap(
          spacing: 12,
          runSpacing: 8,
          children: [
            FilledButton(
              onPressed: run('keep testing', wizard.keepTesting),
              child: Text(l10n.rkwKeepTesting),
            ),
            if (wizard.canCapture)
              OutlinedButton(
                onPressed: captureAgain.onPressed,
                child: Text(captureAgain.label),
              ),
          ],
        ),
        if (wizard.history.isNotEmpty) ...[
          const SizedBox(height: 24),
          _History(wizard.history),
        ],
      ],
      WizardOpened(:final test, :final more) => [
        _OpenedStep(
          state: state,
          history: wizard.history,
          savedTo: wizard.savedTo(test),
          onSave: (path) => wizard.save(path, state),
          next: more
              ? (
                  label: l10n.rkwKeepTesting,
                  onPressed: run('keep testing', wizard.keepTesting),
                )
              : wizard.canTestDeeper
              ? testDeeper
              : wizard.canCapture
              ? captureAgain
              : null,
        ),
      ],
      WizardStuck(:final why) => [
        Text(switch (why) {
          ReaderKeyStuck.noReader => l10n.rkwNoReader,
          ReaderKeyStuck.noKeys => l10n.rkwNoCandidate,
          ReaderKeyStuck.allTested => l10n.rkwAllTested(wizard.testsRun),
          ReaderKeyStuck.tooMany => l10n.rkwTooMany(wizard.testsRun),
        }),
        const SizedBox(height: 24),
        Wrap(
          spacing: 12,
          runSpacing: 8,
          children: [
            if (wizard.canTestDeeper)
              FilledButton(
                onPressed: testDeeper.onPressed,
                child: Text(testDeeper.label),
              ),
            if (wizard.canCapture)
              OutlinedButton(
                onPressed: captureAgain.onPressed,
                child: Text(captureAgain.label),
              ),
          ],
        ),
        if (wizard.history.isNotEmpty) ...[
          const SizedBox(height: 24),
          _History(wizard.history),
        ],
      ],
      WizardFailed(:final error) => [
        // Heard as it comes: a round fails while nothing is being touched.
        Semantics(
          liveRegion: true,
          child: Text(switch (error) {
            ReaderKeyWizardError.busy => l10n.rkwErrorBusy,
            ReaderKeyWizardError.emulate => l10n.rkwErrorEmulate,
            ReaderKeyWizardError.storage => l10n.rkwErrorStorage,
            ReaderKeyWizardError.firmware => l10n.rkwErrorFirmware,
            ReaderKeyWizardError.noEmulationLog => l10n.rkwErrorNoLog,
            ReaderKeyWizardError.emulationLogCutShort => l10n.rkwErrorCutShort,
            ReaderKeyWizardError.emulationLogUnreadable =>
              l10n.rkwErrorUnreadable,
            ReaderKeyWizardError.stopUnconfirmed => l10n.rkwErrorStop,
            ReaderKeyWizardError.linkLost => l10n.rkwErrorLinkLost,
            ReaderKeyWizardError.shadowUnreadable => l10n.rkwErrorShadow,
            ReaderKeyWizardError.engineUnavailable => l10n.rkwErrorEngine,
          }, style: TextStyle(color: colors.danger)),
        ),
        const SizedBox(height: 16),
        if (error.retryable)
          FilledButton(
            onPressed: run('retry', wizard.retry),
            child: Text(l10n.commonRetry),
          ),
      ],
    };
    final captured = state is WizardCaptured;
    final test = wizard.test;
    final saved = state is WizardOpened && wizard.savedTo(state.test) != null;
    return TwoPane(
      header: StepStrip(
        labels: [
          l10n.rkwStepCardDone(identity.uidHex),
          step > 1 || captured
              ? l10n.rkwStepCaptureDone(keys)
              : l10n.rkwStepCapture,
          switch (state) {
            WizardOpened(:final test) => l10n.rkwStepOpened(test.number),
            WizardStopped(:final test) => l10n.rkwStepStopped(test.number),
            _ when test != null => l10n.rkwTestN(test.number),
            _ => l10n.rkwStepTest,
          },
          saved ? l10n.rkwStepSaved : l10n.rkwStepSave,
        ],
        current: step,
        currentDone: captured || saved,
      ),
      start: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      ),
      end: switch (state) {
        WizardCapturing(:final live?) || WizardCaptured(:final live?) =>
          _CaptureScreen(identity: identity, live: live, running: !captured),
        WizardTesting(
          :final test,
          :final verdicts,
          :final next,
          :final endedOnFlipper,
        ) =>
          _TestScreen(
            identity: identity,
            test: test,
            slots: slots,
            verdicts: verdicts,
            status: endedOnFlipper
                ? InfoPanelStatus(l10n.rkwScreenStopped, live: false)
                : InfoPanelStatus(l10n.rkwScreenEmulating, live: true),
            next: next,
          ),
        WizardOpened(:final test, :final verdicts) => _TestScreen(
          identity: identity,
          test: test,
          slots: slots,
          verdicts: verdicts,
          status: InfoPanelStatus(l10n.rkwScreenStopped, live: false),
          opened: true,
        ),
        // Between tests: the last as it ended, or the next as it starts.
        WizardBusy(:final finishing) when test != null => _TestScreen(
          identity: identity,
          test: test,
          slots: slots,
          verdicts: finishing ? wizard.lastVerdicts : null,
        ),
        WizardStuck() || WizardStopped() || WizardFailed()
            when slots.isNotEmpty =>
          _SlotsScreen(identity: identity, slots: slots),
        _ => _CardScreen(
          identity: identity,
          status: state is WizardCapturing
              ? InfoPanelStatus(l10n.rkwScreenEmulating, live: true)
              : null,
        ),
      },
    );
  }
}
