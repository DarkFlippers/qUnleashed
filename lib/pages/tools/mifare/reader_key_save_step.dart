part of 'reader_key_wizard_page.dart';

const _nfcFolder = '/ext/nfc/';

/// The budget leaves room for the `.nfc` the path adds.
final _cardNameRule = NameRule.ofBytes(deviceNameBudgetFor('nfc'));

String _cardPath(String name) => '$_nfcFolder$name.nfc';

/// The name a card saved at [path] goes by on the Flipper.
String _cardNameOf(String path) =>
    path.substring(_nfcFolder.length, path.length - '.nfc'.length);

/// [typed] as a card's name: trimmed, and without the `.nfc` the path adds,
/// which would otherwise be there twice.
String _cardName(String typed) {
  final name = typed.trim();
  return name.toLowerCase().endsWith('.nfc')
      ? name.substring(0, name.length - '.nfc'.length)
      : name;
}

/// The test the reader opened on: its card named and saved here, then where
/// it went, with a rename.
class _OpenedStep extends StatefulWidget {
  const _OpenedStep({
    required this.state,
    required this.history,
    required this.savedTo,
    required this.onSave,
    required this.next,
  });

  final WizardOpened state;
  final List<ReaderKeyTested> history;

  /// Where the card is saved; null until it is.
  final String? savedTo;

  /// Saves the card to a path; saved already, moves it there.
  final Future<ReaderKeySave> Function(String path) onSave;

  /// Keep testing, or capture again once no test is left.
  final ({String label, VoidCallback onPressed})? next;

  @override
  State<_OpenedStep> createState() => _OpenedStepState();
}

class _OpenedStepState extends State<_OpenedStep> {
  late final _name = TextEditingController(text: widget.state.dump.uidHex);
  bool _saving = false;
  bool _renaming = false;

  /// Why the last save wrote nothing; null when it did, or before one.
  ReaderKeySave? _refused;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  /// The name typed, if a card can be saved under it.
  String? get _valid {
    final name = _cardName(_name.text);
    return _cardNameRule.check(name) == null ? name : null;
  }

  Future<void> _save() async {
    final name = _valid;
    // Two taps in one frame: the button is not yet off for the second.
    if (_saving || name == null) return;
    setState(() {
      _saving = true;
      _refused = null;
    });
    final saved = await widget.onSave(_cardPath(name));
    if (!mounted) return;
    setState(() {
      _saving = false;
      if (saved == ReaderKeySave.saved) {
        _renaming = false;
      } else {
        _refused = saved;
      }
    });
  }

  void _rename(String path) => setState(() {
    _renaming = true;
    _refused = null;
    _name.text = _cardNameOf(path);
  });

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.appColors;
    final secondary = TextStyle(color: colors.textSecondary, height: 1.4);
    final mono = TextStyle(
      fontFamily: 'monospace',
      fontSize: 12,
      color: colors.textSecondary,
    );
    final history = widget.history;
    if (widget.savedTo case final path? when !_renaming) {
      final name = _cardNameOf(path);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 20,
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 8,
            children: [
              Icon(Icons.check_circle, color: colors.success, size: 48),
              Semantics(liveRegion: true, child: _Heading(l10n.rkwSaved(name))),
              Text(l10n.rkwSavedHint(name), style: secondary),
              Text(path, style: mono),
            ],
          ),
          Wrap(
            spacing: 12,
            runSpacing: 8,
            children: [
              FilledButton(
                onPressed: () => Navigator.maybePop(context),
                child: Text(l10n.rkwSavedDone),
              ),
              OutlinedButton(
                onPressed: () => _rename(path),
                child: Text(l10n.rkwRename),
              ),
            ],
          ),
          if (history.isNotEmpty) _History(history),
        ],
      );
    }
    final name = _cardName(_name.text);
    final valid = _valid != null;
    final save = valid && !_saving
        ? () => guarded('[ReaderKeyWizard] save', _save)
        : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 20,
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 8,
          children: [
            _Heading(l10n.rkwOpenedHeading(widget.state.test.number)),
            Text(
              widget.state.more ? l10n.rkwOpenedHint : l10n.rkwNoMoreTests,
              style: secondary,
            ),
          ],
        ),
        TextField(
          controller: _name,
          readOnly: _saving,
          autocorrect: false,
          // No maxLength: it cuts a pasted name short unseen; the rule says.
          onChanged: (_) => setState(() => _refused = null),
          onSubmitted: (_) => save?.call(),
          decoration: InputDecoration(
            labelText: l10n.rkwCardNameLabel,
            suffixText: '.nfc',
            helperText: name.isEmpty ? null : _cardPath(name),
            helperStyle: mono,
            // An empty name is refused by the button alone: an error on a
            // field just cleared reads as a complaint about the typing.
            errorText: name.isEmpty
                ? null
                : _cardNameRule.describe(l10n, name) ??
                      switch (_refused) {
                        ReaderKeySave.exists => l10n.rkwSaveExists,
                        ReaderKeySave.failed => l10n.rkwErrorStorage,
                        ReaderKeySave.saved || null => null,
                      },
            errorMaxLines: 3,
          ),
        ),
        Wrap(
          spacing: 12,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            FilledButton(
              onPressed: save,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                spacing: 10,
                children: [
                  if (_saving)
                    const SizedBox.square(
                      dimension: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  Text(_renaming ? l10n.rkwRename : l10n.rkwSave),
                ],
              ),
            ),
            if (_renaming)
              OutlinedButton(
                onPressed: _saving
                    ? null
                    : () => setState(() {
                        _renaming = false;
                        _refused = null;
                      }),
                child: Text(l10n.commonCancel),
              )
            else if (widget.next case (:final label, :final onPressed))
              // Off while a save runs: moved on, its outcome would go unseen.
              OutlinedButton(
                onPressed: _saving ? null : onPressed,
                child: Text(label),
              ),
          ],
        ),
        if (history.isNotEmpty) _History(history),
      ],
    );
  }
}
