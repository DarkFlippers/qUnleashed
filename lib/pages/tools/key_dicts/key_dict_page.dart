import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../components/clipboard.dart';
import '../../../components/key_cap.dart';
import '../../../components/menu.dart';
import '../../../components/navigation.dart';
import '../../../components/notification.dart';
import '../../../components/selection.dart';
import '../../../components/sensitive_surface.dart';
import '../../../services/guarded.dart';
import '../../../services/key_dicts/key_dict_document.dart';
import '../../../services/localization/l10n.dart';
import '../../../theme/theme.dart';
import 'clean_up_settings.dart';
import 'key_dict_controller.dart';
import 'key_input_sheet.dart';
import 'kinds.dart';

/// What the pages say when reading a list failed; [other] when it was
/// neither the Flipper being busy nor the link being gone.
String readFailedText(L10n l10n, KeyDictFailure? failure, {String? other}) =>
    switch (failure) {
      KeyDictFailure.busy => l10n.keyDictsReadBusy,
      KeyDictFailure.disconnected => l10n.keyDictsReadDisconnected,
      _ => other ?? l10n.keyDictsReadFailed,
    };

/// What the pages say when a save failed.
String notSavedText(L10n l10n, KeyDictFailure? failure) => switch (failure) {
  KeyDictFailure.busy => l10n.keyDictsNotSavedBusy,
  KeyDictFailure.disconnected => l10n.keyDictsNotSavedDisconnected,
  _ => l10n.keyDictsNotSaved,
};

/// One dictionary: the user's list, which can be added to, reordered and
/// deleted from, and the built-in list beside it, read-only.
///
/// On a window wide enough for both, the two lists are side by side, each in
/// a pane with its own heading, and one search in the title bar goes through
/// both. Narrower, they are two tabs.
///
/// Rows of the user's list can be selected, to copy, move or delete several
/// at once. With a mouse and a keyboard - see [hasKeyboard] - that is a file
/// manager's list: a click selects a row, Ctrl (⌘ on a Mac) adds a row to it
/// or takes one out, Shift selects every row from the last one clicked, a
/// right-click opens a menu at the pointer, and Delete deletes. By touch a
/// long press starts it, and a swipe deletes one row.
///
/// The controller belongs to the overview, which read the list to count it and
/// keeps any save still running when this page is left.
class KeyDictPage extends StatefulWidget {
  const KeyDictPage({
    super.key,
    required this.controller,
    required this.cleanUpSettings,
    this.onSystem = false,
    this.onLeave,
  });

  final KeyDictController controller;

  /// What a clean-up takes out, as last chosen. The overview's, shared by
  /// every dictionary.
  final KeyDictCleanUpSettings cleanUpSettings;

  /// Whether it opens on the system dictionary's tab rather than the user's.
  final bool onSystem;

  /// Told of a Back this page does not take for itself, when a page that
  /// builds this one in its place, on the same route, holds Back: the
  /// overview, while a save is out. Null when nothing does. This page holds
  /// Back for it, as one hold on the route, so that one Back does one thing:
  /// Flutter tells every hold on a route of every Back.
  final VoidCallback? onLeave;

  @override
  State<KeyDictPage> createState() => _KeyDictPageState();
}

/// Whether this platform's command key is ⌘ rather than Ctrl.
bool get _commandIsMeta =>
    defaultTargetPlatform == TargetPlatform.macOS ||
    defaultTargetPlatform == TargetPlatform.iOS;

/// [key] with the command modifier: Ctrl+[key], or ⌘[key] on a Mac.
SingleActivator _command(LogicalKeyboardKey key) =>
    SingleActivator(key, control: !_commandIsMeta, meta: _commandIsMeta);

class _KeyDictPageState extends State<KeyDictPage>
    with ListSelection<KeyDictPage>, SingleTickerProviderStateMixin {
  KeyDictController get _controller => widget.controller;
  final _search = TextEditingController();
  final _searchFocus = FocusNode(debugLabel: 'KeyDictPage search');
  String _query = '';

  late final TabController _tabs;

  /// Where the list's keyboard shortcuts live - Delete above all - so that
  /// they never reach the search field, where those keys edit the text.
  final _listFocus = FocusNode(debugLabel: 'KeyDictPage list');

  /// The selection's id of each line: see [_id].
  final _ids = Expando<String>('KeyDictPage line id');
  int _nextId = 0;

  /// The row a Shift+click selects from: the last one clicked without Shift.
  KeyLine? _anchor;

  /// This page's own, so an Undo never outlives it: under the app's, a bar
  /// still up when the page is left would stay up on the page below, and put
  /// back a key from a list nobody is looking at.
  final _messenger = GlobalKey<ScaffoldMessengerState>();

  /// The user pane's, with two panes: the Undo bar floats in it, over the
  /// rows it puts back, rather than across the window under both.
  final _paneMessenger = GlobalKey<ScaffoldMessengerState>();

  /// The Undo bar up now, and whether in the user pane: a window narrowed
  /// under it takes the pane away, and the bar with it.
  ScaffoldFeatureController<SnackBar, SnackBarClosedReason>? _undoBar;
  bool _undoBarInPane = false;

  void _hideUndoBar() {
    _messenger.currentState?.hideCurrentSnackBar();
    _paneMessenger.currentState?.hideCurrentSnackBar();
  }

  /// The delete the bar offers to undo, so that the bar goes once its Undo
  /// would do nothing. Ctrl+Z undoes it too, while it is still the last edit.
  RemovedLines? _undo;

  /// What the controller last said, so that a change of it is told once: a
  /// save failure for the notice, a link that went.
  ///
  /// Taken in [initState]. A `late` initialiser would be run by the first
  /// read, which is in [_onChanged] after the change: on a second visit, with
  /// nothing else said first, that change would never be told.
  late bool _lastSaveFailed;
  late bool _lastConnected;

  /// Whether a save failed in a way the notice tells. One the link took down
  /// is the dialog's to tell.
  bool get _saveFailed =>
      _controller.save == KeyDictSave.failed &&
      _controller.saveFailure != KeyDictFailure.disconnected;

  /// Whether the dialog saying the Flipper went is on screen, or waits for a
  /// page above this one to be closed.
  bool _toldDisconnected = false;

  @override
  void initState() {
    super.initState();
    _tabs = TabController(
      length: 2,
      vsync: this,
      initialIndex: widget.onSystem ? 1 : 0,
    )..addListener(_onTab);
    _lastSaveFailed = _saveFailed;
    _lastConnected = _controller.connected;
    _controller.addListener(_onChanged);
    // The system list is what the "also in system dictionary" tag is read
    // from, so it is asked for as soon as a dictionary is open, not when its
    // tab is.
    // After the first frame: the read says it has started before its first
    // await, and the overview listening to the same controller cannot be
    // rebuilt while this page is being built.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(
        guarded('[KeyDict] read the built-in list', _controller.loadBuiltIn),
      );
      // Opened while the Flipper is away: the overview keeps its rows while
      // any list has a change waiting, and every row can be opened.
      if (!_controller.connected) _tellDisconnected();
      // Read again under changes while this page was not open - a save the
      // page left running when it was left.
      if (_controller.takeReloadNotice()) _tellReloaded();
    });
  }

  @override
  void dispose() {
    _controller.removeListener(_onChanged);
    _tabs.dispose();
    _search.dispose();
    _searchFocus.dispose();
    _listFocus.dispose();
    super.dispose();
  }

  /// The selection is the user list's, and goes when the other tab is shown:
  /// a bar over the system list would act on rows nobody can see.
  void _onTab() {
    if (_tabs.index != 0) exitSelection();
  }

  /// Whether two panes were up, as of the window's last change: see
  /// [didChangeDependencies].
  bool? _hadTwoPanes;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final twoPanes = _twoPanes;
    if ((_hadTwoPanes ?? false) && !twoPanes) {
      // With two panes there are no tabs on screen: a window narrowed under a
      // selection shows the user list's, not the one a narrower window left.
      if (selectionMode) _tabs.index = 0;
      // The pane's Undo bar goes with the pane: up again under the one list,
      // or a tablet turned upright loses the only Undo touch has.
      final undo = _undo;
      if (_undoBar != null && _undoBarInPane && undo != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && identical(_undo, undo)) _showUndoBar(undo);
        });
      }
    }
    _hadTwoPanes = twoPanes;
  }

  void _onChanged() {
    if (!mounted) return;
    setState(() {});
    // A list read again is lines this page has not seen, none of them
    // selected, and a delete takes the selected lines away: the bar would
    // stay up over nothing.
    if (selectionMode &&
        !(_controller.document?.entries.any(_isSelected) ?? false)) {
      exitSelection();
    }
    final undo = _undo;
    if (undo != null && !_controller.canRestore(undo)) {
      _undo = null;
      _hideUndoBar();
    }
    final saveFailed = _saveFailed;
    final connected = _controller.connected;
    if (saveFailed && !_lastSaveFailed) {
      context.showNotification(
        notSavedText(context.l10n, _controller.saveFailure),
        type: QNotificationType.error,
        duration: const Duration(seconds: 6),
        onTap: () => guarded('[KeyDict] retry the save', _controller.retry),
      );
    }
    if (_controller.takeReloadNotice()) _tellReloaded();
    if (!connected && _lastConnected) _tellDisconnected();
    _lastSaveFailed = saveFailed;
    _lastConnected = connected;
  }

  void _tellReloaded() => context.showNotification(
    context.l10n.keyDictsReloaded,
    duration: const Duration(seconds: 6),
  );

  /// Says the Flipper went, in a dialog that closes itself once it is back.
  ///
  /// The list stays on screen behind it and offers no edit until then: one
  /// made now would sit unsaved with the user believing otherwise, and could
  /// be left behind with the tool. A sheet, menu or dialog open over the list
  /// is closed first, so that nothing begun before the drop is confirmed
  /// after it.
  ///
  /// A page above this one is not this page's to close: a file opened from
  /// another app goes over whatever is open, and may hold text that is not
  /// saved. All of this waits until the user closes it. If the Flipper is back
  /// by then, nothing is said, and a sheet left open under that page stays.
  void _tellDisconnected() {
    if (_toldDisconnected) return;
    _toldDisconnected = true;
    unawaited(
      guarded('[KeyDict] say the Flipper went', () async {
        try {
          while (isUnderPage(context)) {
            await topRoute(Navigator.of(context)).popped;
            // With a sheet of its own open, this page counts as covered until
            // the next frame: only that turns its tickers on again.
            await WidgetsBinding.instance.endOfFrame;
            if (!mounted || _controller.connected) return;
          }
          final route = ModalRoute.of(context);
          // A page on its way out has nobody to tell.
          if (route != null && !closeAbove(Navigator.of(context), route)) {
            return;
          }
          await showDialog<void>(
            context: context,
            builder: (_) => _DisconnectedDialog(controller: _controller),
          );
        } finally {
          _toldDisconnected = false;
        }
      }),
    );
  }

  /// Whether [key] - upper case, without separators, as every key here is -
  /// is one the search finds.
  bool _matches(String key) => _query.isEmpty || key.contains(_query);

  Future<void> _add() async {
    final doc = _controller.document;
    if (doc == null) return;
    final result = await showKeyInputSheet(
      context,
      kind: _controller.kind,
      taken: doc.keys,
      isBuiltIn: _controller.isBuiltIn,
    );
    // A save can find the file changed and reload it while the sheet is
    // open, so what was checked against may no longer be the list.
    if (result == null || _controller.document!.keys.contains(result.key)) {
      return;
    }
    _controller.add(result.key, top: result.top);
  }

  Future<void> _edit(KeyLine line) async {
    final doc = _controller.document;
    if (doc == null) return;
    final at = doc.entries.indexOf(line);
    if (at < 0) return;
    final result = await showKeyInputSheet(
      context,
      kind: _controller.kind,
      initial: line.key ?? line.text.trim(),
      // Its own key is not taken: saving it unchanged is not a duplicate.
      taken: {...doc.keys}..remove(line.key),
      isBuiltIn: _controller.isBuiltIn,
      editing: true,
    );
    // [at] names a row of the list the sheet was opened on. Reloaded under it,
    // the same index is another key, and replacing it would lose that one.
    if (result == null || !identical(_controller.document, doc)) return;
    _controller.replace(at, result.key);
  }

  /// The selection's id for [line]. Its own for as long as the line object
  /// lives, which is across every edit - each carries the line objects over -
  /// and not across a read of the file, which makes new ones. Two copies of a
  /// key are two lines, so two ids.
  String _id(KeyLine line) => _ids[line] ??= '${_nextId++}';

  bool _isSelected(KeyLine line) {
    final id = _ids[line];
    return id != null && isSelected(id);
  }

  /// The selected lines of the list as it is now, top first - those the
  /// search hides included, as the title's count says.
  List<KeyLine> get _selectedLines => [
    if (selectionMode)
      for (final line in _controller.document?.entries ?? const <KeyLine>[])
        if (_isSelected(line)) line,
  ];

  /// Where in [doc]'s entries the rows on screen are: those the search finds.
  List<int> _shownAt(KeyDictDocument doc) => [
    for (final (i, line) in doc.entries.indexed)
      if (_matches(line.key ?? normalizeKeyInput(line.text))) i,
  ];

  /// The selection's ids of the rows on screen.
  List<String> get _shownIds {
    final doc = _controller.document;
    if (doc == null) return const [];
    return [for (final i in _shownAt(doc)) _id(doc.entries[i])];
  }

  /// A click on a row with a mouse: selects it alone, or with Ctrl (⌘ on a
  /// Mac) adds it or takes it out. With Shift, it selects every row on screen
  /// from the last row clicked without Shift to this one.
  void _click(KeyLine line) {
    _listFocus.requestFocus();
    final keyboard = HardwareKeyboard.instance;
    final adding = _commandIsMeta
        ? keyboard.isMetaPressed
        : keyboard.isControlPressed;
    if (keyboard.isShiftPressed && _selectRange(line, adding: adding)) return;
    _anchor = line;
    if (adding) {
      toggleSelect(_id(line));
    } else {
      enterSelection(_id(line));
    }
  }

  /// Selects the rows on screen from [_anchor] to [line], both included: in
  /// place of the selection, or [adding] to it. False when the anchor is not
  /// on screen, for the click to be taken as one without Shift.
  bool _selectRange(KeyLine line, {required bool adding}) {
    final doc = _controller.document;
    final anchor = _anchor;
    if (doc == null || anchor == null) return false;
    final shown = [for (final i in _shownAt(doc)) doc.entries[i]];
    final from = shown.indexOf(anchor);
    final to = shown.indexOf(line);
    if (from < 0 || to < 0) return false;
    if (!adding) exitSelection();
    setAllSelected([
      for (final row in shown.sublist(min(from, to), max(from, to) + 1))
        _id(row),
    ], selected: true);
    return true;
  }

  /// A long press, by touch: starts a selection with the row, or adds it to
  /// the one there is or takes it out.
  void _press(KeyLine line) {
    if (selectionMode) {
      toggleSelect(_id(line));
    } else {
      enterSelection(_id(line));
    }
  }

  /// Selects every row on screen, or none when they all are already.
  void _toggleAll() {
    final ids = _shownIds;
    if (allSelected(ids)) {
      exitSelection();
    } else {
      setAllSelected(ids, selected: true);
    }
  }

  void _selectAll() => setAllSelected(_shownIds, selected: true);

  /// Deletes the selection, from the bar or the keyboard. Not while the
  /// Flipper is away: nothing is saved until it is back.
  void _deleteSelected() {
    final lines = _selectedLines;
    if (lines.isEmpty || !_controller.connected) return;
    _delete(lines);
  }

  /// Puts back what the Undo bar offers, from the keyboard - also once the
  /// bar has gone, but only while the delete is still the last edit: after
  /// another, its own Undo from the bar included, it would put back keys the
  /// user has since moved past, edited or cleaned up.
  void _undoDelete() {
    final undo = _undo;
    if (undo == null || !_controller.isLastEdit(undo)) return;
    _undo = null;
    _hideUndoBar();
    _controller.restore(undo);
  }

  /// Copies the keys of [lines], one a line; a line that is not a key is left
  /// out.
  void _copy(List<KeyLine> lines) {
    final keys = [for (final line in lines) ?line.key];
    if (keys.isEmpty) return;
    unawaited(
      guarded(
        '[KeyDict] copy keys',
        () => copyTextToClipboard(
          context,
          keys.join('\n'),
          message: context.l10n.commonCopied,
        ),
      ),
    );
  }

  /// What a row's menu, or the menu a right-click opens on the selection,
  /// offers for [lines].
  List<PopupMenuEntry<_RowAction>> _menuItems(List<KeyLine> lines) {
    final l10n = context.l10n;
    final entries = _controller.document?.entries ?? const <KeyLine>[];
    // Nothing is saved until the Flipper is back, so no edit is offered.
    final editable = _controller.connected;
    final many = lines.length > 1;
    final at = lines.length == 1 ? entries.indexOf(lines.single) : -1;
    final materialL10n = MaterialLocalizations.of(context);

    PopupMenuItem<_RowAction> item(
      _RowAction action,
      String label, [
      String? shortcut,
    ]) => PopupMenuItem(
      value: action,
      child: shortcut == null || !hasKeyboard
          ? Text(label)
          : Row(
              spacing: 24,
              children: [
                Expanded(child: Text(label)),
                KeyCap(shortcut),
              ],
            ),
    );

    // One row is offered only the moves that move it; several, both.
    return [
      if (editable && (many || at > 0))
        item(_RowAction.top, l10n.keyDictsMoveTop),
      if (editable && (many || (at >= 0 && at < entries.length - 1)))
        item(_RowAction.bottom, l10n.keyDictsMoveBottom),
      if (editable && at >= 0) item(_RowAction.edit, l10n.keyDictsEdit),
      if (lines.any((line) => line.key != null))
        item(
          _RowAction.copy,
          l10n.commonCopy,
          _commandIsMeta ? '⌘C' : '${materialL10n.keyboardKeyControl}+C',
        ),
      if (editable && lines.isNotEmpty)
        item(
          _RowAction.delete,
          l10n.commonDelete,
          _commandIsMeta ? '⌫' : materialL10n.keyboardKeyDelete,
        ),
    ];
  }

  void _run(_RowAction action, List<KeyLine> lines) {
    switch (action) {
      case _RowAction.top:
        _controller.moveToEnd(lines, top: true);
      case _RowAction.bottom:
        _controller.moveToEnd(lines, top: false);
      case _RowAction.edit:
        unawaited(guarded('[KeyDict] edit a key', () => _edit(lines.single)));
      case _RowAction.copy:
        _copy(lines);
      case _RowAction.delete:
        _delete(lines);
    }
  }

  /// The menu a right-click opens at [at], on the selection when [line] is
  /// in it and otherwise on [line] alone, which it selects - as a file
  /// manager does.
  Future<void> _contextMenu(KeyLine line, Offset at) async {
    _listFocus.requestFocus();
    if (!_isSelected(line)) {
      _anchor = line;
      enterSelection(_id(line));
    }
    final lines = _selectedLines;
    final items = _menuItems(lines);
    if (items.isEmpty) return;
    final action = await showPointerMenu(context, at: at, items: items);
    // The lines it was opened on, which a list read again while it was open
    // no longer holds: then an edit finds none of them, and does nothing.
    if (action != null && mounted) _run(action, lines);
  }

  /// The keys the user list takes while it has the keyboard.
  Map<ShortcutActivator, VoidCallback> get _listKeys => {
    const SingleActivator(LogicalKeyboardKey.delete): _deleteSelected,
    const SingleActivator(LogicalKeyboardKey.backspace): _deleteSelected,
    const SingleActivator(LogicalKeyboardKey.escape): exitSelection,
    _command(LogicalKeyboardKey.keyA): _selectAll,
    _command(LogicalKeyboardKey.keyC): () => _copy(_selectedLines),
    _command(LogicalKeyboardKey.keyZ): _undoDelete,
  };

  /// Deletes [lines], as one edit, and offers to undo it.
  void _delete(List<KeyLine> lines) {
    final removed = _controller.remove(lines);
    if (removed == null) return;
    _undo = removed;
    _showUndoBar(removed);
  }

  /// The bar that offers to undo [removed]: in the user pane with two panes,
  /// under the list with one.
  void _showUndoBar(RemovedLines removed) {
    final l10n = context.l10n;
    final gone = removed.lines;
    final String said;
    if (gone.length == 1) {
      final line = gone.single.line;
      said = l10n.keyDictsDeletedKey(
        line.key == null ? line.text.trim() : groupKey(line.key!),
      );
    } else if (_controller.kind == KeyDictKind.t5577) {
      said = l10n.keyDictsDeletedPasswords(gone.length);
    } else {
      said = l10n.keyDictsDeletedKeys(gone.length);
    }
    final inPane = _paneMessenger.currentState;
    // Cleared first: one Undo at a time, for the last delete, rather than a
    // queue of them each waiting out the one before.
    _messenger.currentState?.clearSnackBars();
    inPane?.clearSnackBars();
    final bar = (inPane ?? _messenger.currentState)?.showSnackBar(
      SnackBar(
        content: Text(said),
        behavior: inPane == null ? null : SnackBarBehavior.floating,
        margin: inPane == null ? null : const EdgeInsets.all(12),
        // Over a pane that is the bar's own colour: told apart from it.
        backgroundColor: inPane == null
            ? null
            : context.appColors.dialogBackground,
        shape: inPane == null
            ? null
            : RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
                side: BorderSide(color: context.appColors.divider),
              ),
        duration: const Duration(seconds: 5),
        // A bar with an action stays until it is acted on unless told
        // otherwise - which is right for a screen reader, that has to find
        // the button, and only for one.
        persist: MediaQuery.accessibleNavigationOf(context),
        action: _IconAction(
          icon: Icons.undo_rounded,
          label: l10n.keyDictsUndo,
          onPressed: () => _controller.restore(removed),
        ),
      ),
    );
    _undoBar = bar;
    _undoBarInPane = inPane != null;
    if (bar == null) return;
    unawaited(
      guarded('[KeyDict] see the Undo bar go', () async {
        await bar.closed;
        if (identical(_undoBar, bar)) _undoBar = null;
      }),
    );
  }

  /// Asks what to take out of the user dictionary, takes it, and says how
  /// much of each went.
  Future<void> _cleanUp() async {
    final settings = widget.cleanUpSettings;
    await settings.load();
    if (!mounted) return;
    final choice = await showDialog<({bool duplicates, bool inSystem})>(
      context: context,
      builder: (_) => _CleanUpDialog(
        controller: _controller,
        duplicates: settings.duplicates,
        inSystem: settings.inSystem,
      ),
    );
    if (choice == null || !mounted) return;
    unawaited(
      guarded(
        '[KeyDict] remember the clean-up choice',
        () => settings.remember(
          duplicates: choice.duplicates,
          inSystem: choice.inSystem,
        ),
      ),
    );
    // Planned again rather than taken from the dialog: a save can have read
    // the list again while it was open.
    final removed = _controller.cleanUp(
      duplicates: choice.duplicates,
      inSystem: choice.inSystem,
    );
    if (removed == null) return;
    final l10n = context.l10n;
    final said = [
      if (removed.duplicates.isNotEmpty)
        l10n.keyDictsRemovedDuplicates(removed.duplicates.length),
      if (removed.inSystem.isNotEmpty)
        l10n.keyDictsRemovedInSystem(removed.inSystem.length),
    ];
    context.showNotification(
      said.isEmpty ? l10n.keyDictsNothingToCleanUp : said.join('\n'),
      type: said.isEmpty ? QNotificationType.info : QNotificationType.good,
      duration: const Duration(seconds: 5),
    );
  }

  void _addBuiltIn(String key) {
    _controller.add(key, top: true);
    context.showNotification(
      context.l10n.keyDictsAddedToTop,
      type: QNotificationType.good,
    );
  }

  /// From this width the two lists are side by side rather than two tabs.
  static const _twoPanesFrom = 1000.0;

  /// The widest the two panes, and the title bar's row above them, get: past
  /// it the rest of the window is margin, on either side.
  static const _twoPanesMaxWidth = 1400.0;

  static const _paneGap = 24.0;

  bool get _twoPanes => MediaQuery.sizeOf(context).width >= _twoPanesFrom;

  /// Whether the user list can be added to or cleaned up: read, and with the
  /// Flipper there to save to.
  bool get _canEdit => _controller.document != null && _controller.connected;

  /// The system list's count, for its tab or its pane: none until it is read,
  /// or when it is missing.
  int? get _systemCount =>
      _controller.builtInMissing ? null : _controller.builtIn?.length;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final l10n = context.l10n;
    final doc = _controller.document;
    final selected = _selectedLines;
    final twoPanes = _twoPanes;

    // By touch, Back clears a selection before it leaves the page, as it
    // does in the app's Files. With a mouse a click selects, so a selection
    // is nearly always up, and Back leaves as a file manager's does.
    final holdsBack = selectionMode && !hasKeyboard;
    return PopScope(
      canPop: !holdsBack && widget.onLeave == null,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        exitSelection();
        if (!holdsBack) widget.onLeave?.call();
      },
      child: ScaffoldMessenger(
        key: _messenger,
        child: CallbackShortcuts(
          bindings: {
            _command(LogicalKeyboardKey.keyF): _searchFocus.requestFocus,
          },
          child: Scaffold(
            backgroundColor: colors.background,
            appBar: twoPanes
                ? _wideTitleBar(l10n)
                : AppBar(
                    backgroundColor: colors.accent,
                    foregroundColor: colors.onAccent,
                    leading: selectionMode
                        ? CloseButton(onPressed: exitSelection)
                        : null,
                    title: Text(
                      selectionMode
                          ? l10n.keyDictsSelected(selected.length)
                          : _controller.kind.title(l10n),
                    ),
                    actions: [
                      _SaveIndicator(controller: _controller),
                      if (selectionMode)
                        for (final action in _selectionActions(l10n, selected))
                          IconButton(
                            tooltip: action.label,
                            icon: Icon(action.icon),
                            onPressed: action.onPressed,
                          )
                      else if (_canEdit)
                        IconButton(
                          tooltip: l10n.keyDictsCleanUp,
                          icon: const Icon(Icons.cleaning_services_outlined),
                          onPressed: () =>
                              guarded('[KeyDict] clean up', _cleanUp),
                        ),
                    ],
                    bottom: TabBar(
                      controller: _tabs,
                      labelColor: colors.onAccent,
                      unselectedLabelColor: colors.onAccent.withValues(
                        alpha: 0.7,
                      ),
                      indicatorColor: colors.onAccent,
                      tabs: [
                        Tab(
                          text: l10n.keyDictsTabUser(doc?.entries.length ?? 0),
                        ),
                        Tab(
                          text: switch (_systemCount) {
                            final count? => l10n.keyDictsTabSystemCount(count),
                            null => l10n.keyDictsTabSystem,
                          },
                        ),
                      ],
                    ),
                  ),
            // With two panes, Add is in the user's.
            floatingActionButton: twoPanes || !_canEdit || selectionMode
                ? null
                : FloatingActionButton(
                    // No flight: there is no other to fly to, and a selection
                    // ended just before Back leaves the one going out still
                    // in the tree beside the one coming in, under one tag.
                    heroTag: null,
                    tooltip: l10n.keyDictsAdd,
                    backgroundColor: colors.accent,
                    foregroundColor: colors.onAccent,
                    onPressed: () => guarded('[KeyDict] add a key', _add),
                    child: const Icon(Icons.add),
                  ),
            body: twoPanes
                ? _panes(l10n, selected)
                // A column a key can be read across: stretched to the window,
                // a row's menu sat a screen away from its key.
                : Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: _maxWidth),
                      child: Column(
                        children: [
                          Padding(
                            padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                            child: _searchField(l10n),
                          ),
                          Expanded(
                            // Built only when shown: the built-in list runs to
                            // thousands of keys, and is filtered afresh at every
                            // keystroke.
                            child: TabBarView(
                              controller: _tabs,
                              children: [
                                Builder(builder: _yours),
                                Builder(builder: _builtIn),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
          ),
        ),
      ),
    );
  }

  static const _maxWidth = 600.0;

  /// The search: above the list, or in the title bar when both lists are on
  /// screen, where it goes through both.
  Widget _searchField(L10n l10n, {bool inTitleBar = false}) {
    final colors = context.appColors;
    final ink = inTitleBar ? colors.onAccent : null;
    // A field of its own on the bar's colour, rather than a line under text.
    final border = inTitleBar
        ? OutlineInputBorder(
            borderRadius: BorderRadius.circular(20),
            borderSide: BorderSide.none,
          )
        : null;
    return TextField(
      controller: _search,
      focusNode: _searchFocus,
      onChanged: (value) => setState(() => _query = normalizeKeyInput(value)),
      style: TextStyle(color: ink ?? colors.textPrimary),
      cursorColor: ink,
      decoration: InputDecoration(
        isDense: true,
        hintText: inTitleBar ? l10n.keyDictsSearchBoth : l10n.keyDictsSearch,
        hintStyle: ink == null
            ? null
            : TextStyle(color: ink.withValues(alpha: 0.75)),
        prefixIcon: Icon(Icons.search, size: 20, color: ink),
        suffixIcon: _query.isEmpty
            ? null
            : IconButton(
                tooltip: l10n.commonClear,
                icon: Icon(Icons.close, size: 18, color: ink),
                onPressed: () => setState(() {
                  _search.clear();
                  _query = '';
                }),
              ),
        filled: inTitleBar ? true : null,
        fillColor: inTitleBar ? Colors.black.withValues(alpha: 0.22) : null,
        border: border,
        enabledBorder: border,
        focusedBorder: inTitleBar
            ? border!.copyWith(borderSide: BorderSide(color: ink!, width: 1.5))
            : null,
      ),
    );
  }

  /// The title bar over two panes: its row only as wide as theirs, so that
  /// the title, the search and the save sit over the lists rather than at the
  /// window's edges. The selection's bar is the user pane's heading, so this
  /// one stays as it is.
  PreferredSizeWidget _wideTitleBar(L10n l10n) {
    final colors = context.appColors;
    return AppBar(
      backgroundColor: colors.accent,
      foregroundColor: colors.onAccent,
      automaticallyImplyLeading: false,
      titleSpacing: 0,
      title: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: _twoPanesMaxWidth),
          child: Padding(
            // The buttons' own padding makes up the rest of the gutter.
            padding: const EdgeInsets.symmetric(horizontal: _paneGap - 8),
            child: Row(
              children: [
                if (ModalRoute.of(context)?.impliesAppBarDismissal ?? false)
                  const BackButton(),
                const SizedBox(width: 8),
                Text(_controller.kind.title(l10n)),
                const SizedBox(width: 40),
                Expanded(
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 480),
                      child: _searchField(l10n, inTitleBar: true),
                    ),
                  ),
                ),
                const SizedBox(width: 16),
                _SaveIndicator(controller: _controller),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Both lists, side by side: the user's, which the selection belongs to,
  /// and the system's.
  Widget _panes(L10n l10n, List<KeyLine> selected) => Center(
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: _twoPanesMaxWidth),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(_paneGap, 20, _paneGap, _paneGap),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: _paneGap,
          children: [
            Expanded(
              child: _Pane(
                header: _userHeading(l10n, selected),
                child: ScaffoldMessenger(
                  key: _paneMessenger,
                  child: Scaffold(
                    backgroundColor: Colors.transparent,
                    resizeToAvoidBottomInset: false,
                    body: Builder(builder: _yours),
                  ),
                ),
              ),
            ),
            Expanded(
              child: _Pane(
                header: _systemHeading(l10n),
                child: Builder(builder: _builtIn),
              ),
            ),
          ],
        ),
      ),
    ),
  );

  /// The user pane's heading, with what acts on the list beside it - or,
  /// while rows are selected, the selection's bar in its place.
  Widget _userHeading(L10n l10n, List<KeyLine> selected) {
    final colors = context.appColors;
    if (selectionMode) {
      return ColoredBox(
        color: Color.alphaBlend(
          colors.accent.withValues(alpha: 0.2),
          colors.card,
        ),
        child: Padding(
          padding: const EdgeInsetsDirectional.only(start: 8, end: 12),
          child: Row(
            children: [
              CloseButton(onPressed: exitSelection),
              const SizedBox(width: 4),
              Expanded(
                child: _PaneTitle(l10n.keyDictsSelected(selected.length)),
              ),
              for (final action in _selectionActions(l10n, selected))
                _paneAction(action.icon, action.label, action.onPressed),
            ],
          ),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsetsDirectional.only(start: 20, end: 12),
      child: Row(
        children: [
          Expanded(
            child: _PaneTitle(
              l10n.keyDictsUserPane,
              count: _controller.document?.entries.length,
            ),
          ),
          if (_canEdit) ...[
            _paneAction(
              Icons.cleaning_services_outlined,
              l10n.keyDictsCleanUp,
              () => guarded('[KeyDict] clean up', _cleanUp),
            ),
            const SizedBox(width: 8),
            FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: colors.accent,
                foregroundColor: colors.onAccent,
              ),
              onPressed: () => guarded('[KeyDict] add a key', _add),
              icon: const Icon(Icons.add),
              label: Text(l10n.keyDictsAdd),
            ),
          ],
        ],
      ),
    );
  }

  Widget _systemHeading(L10n l10n) => Padding(
    padding: const EdgeInsetsDirectional.symmetric(horizontal: 20),
    child: _PaneTitle(l10n.keyDictsSystemPane, count: _systemCount),
  );

  /// A button in a pane's heading, its label beside its icon: there is room
  /// for both there.
  Widget _paneAction(IconData icon, String label, VoidCallback? onPressed) =>
      TextButton.icon(
        style: TextButton.styleFrom(
          foregroundColor: context.appColors.textPrimary,
        ),
        onPressed: onPressed,
        icon: Icon(icon, size: 20),
        label: Text(label),
      );

  /// What the selection's bar offers for [selected]: All, or None once every
  /// row on screen is selected; Copy, enabled when one of them is a key; and
  /// Delete, enabled while the Flipper is there to save to. As icons over one
  /// list, labelled in the user pane's heading.
  List<({IconData icon, String label, VoidCallback? onPressed})>
  _selectionActions(L10n l10n, List<KeyLine> selected) {
    final all = allSelected(_shownIds);
    return [
      (
        icon: all ? Icons.deselect_rounded : Icons.select_all_rounded,
        label: all ? l10n.selectNone : l10n.selectAll,
        onPressed: _toggleAll,
      ),
      (
        icon: Icons.copy_rounded,
        label: l10n.commonCopy,
        onPressed: selected.any((line) => line.key != null)
            ? () => _copy(selected)
            : null,
      ),
      (
        icon: Icons.delete_outline,
        label: l10n.commonDelete,
        onPressed: _controller.connected ? _deleteSelected : null,
      ),
    ];
  }

  /// The user list with the keys it takes while it has the keyboard: taken
  /// from the start with a keyboard, and by any click on a row. Around every
  /// state of it - empty, or a search that matches nothing, too - so that a
  /// delete that leaves no row on screen does not take Ctrl+Z with them.
  Widget _yours(BuildContext context) => CallbackShortcuts(
    bindings: _listKeys,
    child: Focus(
      focusNode: _listFocus,
      autofocus: hasKeyboard,
      child: _userList(context),
    ),
  );

  Widget _userList(BuildContext context) {
    final l10n = context.l10n;
    final doc = _controller.document;

    switch (_controller.load) {
      case KeyDictLoad.loading:
        if (doc == null) {
          return const Center(child: CircularProgressIndicator());
        }
      case KeyDictLoad.failed:
        return _Failure(
          text: readFailedText(l10n, _controller.loadFailure),
          onRetry: () => guarded('[KeyDict] read again', _controller.reload),
        );
      case KeyDictLoad.ready:
        break;
    }
    if (doc == null) return const SizedBox.shrink();

    final entries = doc.entries;
    if (entries.isEmpty) return _Hint(l10n.keyDictsEmpty);

    // Nothing is saved until the Flipper is back, so no edit is offered.
    final editable = _controller.connected;
    // The Flipper tries a lower copy of a key too, and for nothing: wherever
    // the first did not open a sector, the same key will not either.
    final duplicate = doc.repeats;
    // What the rows stand on: a pane's card, or the page.
    final surface = _twoPanes
        ? context.appColors.card
        : context.appColors.background;
    // A row is its line object, which every edit carries over: two copies of
    // one key are two rows, and a swiped one never hands its spent Dismissible
    // to the copy that slides up into its place.
    Widget row(int i, {required bool reorderable}) {
      final line = entries[i];
      return _EntryRow(
        key: ObjectKey(line),
        line: line,
        surface: surface,
        index: i,
        reorderable: reorderable,
        duplicate: duplicate[i],
        alsoBuiltIn: line.key != null && _controller.isBuiltIn(line.key!),
        selectionMode: selectionMode,
        selected: _isSelected(line),
        // A mouse has right-click and Delete, and a drag with it is not
        // expected to throw a row away; and while rows are being picked a
        // swipe would delete one the selection may not hold.
        swipe: editable && !selectionMode && !hasKeyboard,
        onSwiped: () => _delete([line]),
        onTap: hasKeyboard
            ? () => _click(line)
            : selectionMode
            ? () => toggleSelect(_id(line))
            : null,
        onLongPress: hasKeyboard ? null : () => _press(line),
        onSecondaryTapDown: (details) => unawaited(
          guarded(
            '[KeyDict] open the row menu',
            () => _contextMenu(line, details.globalPosition),
          ),
        ),
        // Nothing to offer on a line that is not a key while it is not
        // editable; and while selecting, the bar and the right-click menu
        // act on the selection, which a row's own menu would not.
        menu: selectionMode || (!editable && line.key == null)
            ? null
            : () => _menuItems([line]),
        onAction: (action) => _run(action, [line]),
      );
    }

    if (_query.isNotEmpty) {
      final shown = _shownAt(doc);
      if (shown.isEmpty) return _Hint(l10n.keyDictsNoMatch);
      // No drag handles under a filter: a row dropped between two others that
      // are not next to each other in the list has no position to go to.
      return SensitiveSurfaceBox(
        child: ListView.builder(
          padding: const EdgeInsets.only(bottom: 88),
          itemCount: shown.length,
          itemBuilder: (_, n) => row(shown[n], reorderable: false),
        ),
      );
    }

    // Masked whole, as every list of keys here is: one line of text at a time,
    // a mask is only as good as its position.
    return SensitiveSurfaceBox(
      child: ReorderableListView.builder(
        buildDefaultDragHandles: false,
        padding: const EdgeInsets.only(bottom: 88),
        itemCount: entries.length,
        onReorderItem: _controller.move,
        // The same list while the Flipper is away, without its handles:
        // another kind of list in its place would start again from the top,
        // at every drop of the link and every return.
        itemBuilder: (_, i) => row(i, reorderable: editable),
      ),
    );
  }

  Widget _builtIn(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.appColors;
    final keys = _controller.builtIn;
    if (_controller.builtInFailure case final failure?) {
      return _Failure(
        text: readFailedText(l10n, failure, other: l10n.keyDictsSystemFailed),
        onRetry: () => guarded(
          '[KeyDict] read the built-in list again',
          _controller.loadBuiltIn,
        ),
      );
    }
    if (keys == null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const CircularProgressIndicator(),
              const SizedBox(height: 16),
              Text(
                l10n.keyDictsSystemLoading,
                textAlign: TextAlign.center,
                style: TextStyle(color: colors.textMuted),
              ),
            ],
          ),
        ),
      );
    }
    if (_controller.builtInMissing) {
      return _Hint(l10n.keyDictsSystemMissing);
    }

    final yours = _controller.document?.keys ?? const <String>{};
    final shown = [
      for (final key in keys)
        if (_matches(key)) key,
    ];
    if (shown.isEmpty) return _Hint(l10n.keyDictsNoMatch);
    return SensitiveSurfaceBox(
      child: ListView.builder(
        padding: const EdgeInsets.only(bottom: 88),
        itemCount: shown.length,
        itemBuilder: (_, n) {
          final key = shown[n];
          final mine = yours.contains(key);
          return _Hovered(
            builder: (context, hovered) => ListTile(
              dense: true,
              title: _KeyText(groupKey(key)),
              subtitle: mine ? _Tag(l10n.keyDictsInUser) : null,
              trailing: _showOnHover(
                hovered,
                IconButton(
                  tooltip: l10n.keyDictsAddToUser,
                  icon: const Icon(Icons.playlist_add),
                  onPressed:
                      mine ||
                          _controller.document == null ||
                          !_controller.connected
                      ? null
                      : () => _addBuiltIn(key),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _EntryRow extends StatelessWidget {
  const _EntryRow({
    super.key,
    required this.line,
    required this.surface,
    required this.index,
    required this.reorderable,
    required this.duplicate,
    required this.alsoBuiltIn,
    required this.selectionMode,
    required this.selected,
    required this.swipe,
    required this.onSwiped,
    required this.onTap,
    required this.onLongPress,
    required this.onSecondaryTapDown,
    required this.menu,
    required this.onAction,
  });

  final KeyLine line;

  /// What the row stands on: a pane's card, or the page.
  final Color surface;
  final int index;
  final bool reorderable;
  final bool duplicate;
  final bool alsoBuiltIn;
  final bool selectionMode;
  final bool selected;

  /// Whether a swipe deletes the row: by touch, while it is editable and no
  /// rows are being picked.
  final bool swipe;

  /// The delete a swipe makes, apart from [swipe]: the row is told its swipe
  /// is done half a second after the finger left, as it was built by then,
  /// and a link that went meanwhile must not take the delete with it.
  final VoidCallback onSwiped;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final GestureTapDownCallback onSecondaryTapDown;

  /// What the row's own menu offers; no menu when null.
  final List<PopupMenuEntry<_RowAction>> Function()? menu;
  final PopupMenuItemSelected<_RowAction> onAction;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final l10n = context.l10n;
    final key = line.key;
    final menu = this.menu;

    final Widget? subtitle;
    if (line.kind == KeyLineKind.problem) {
      subtitle = Text(switch (line.problem) {
        KeyLineProblem.skipped => l10n.keyDictsSkipped,
        _ when line.flipperReads != null => l10n.keyDictsMisreadAs(
          groupKey(line.flipperReads!),
        ),
        _ => l10n.keyDictsMisread,
      }, style: TextStyle(color: colors.danger, fontSize: 12));
    } else if (duplicate || alsoBuiltIn) {
      subtitle = Wrap(
        spacing: 6,
        children: [
          if (duplicate) _Tag(l10n.keyDictsDuplicate, warn: true),
          if (alsoBuiltIn) _Tag(l10n.keyDictsAlsoSystem),
        ],
      );
    } else {
      subtitle = null;
    }

    // By touch a selection is ticks, in place of the handles: a row is picked
    // by a tap then, not moved. A mouse keeps the handles, and the tint says
    // what is selected, as in a file manager.
    final Widget? leading;
    if (selectionMode && !hasKeyboard) {
      leading = Icon(
        selected
            ? Icons.check_circle_rounded
            : Icons.radio_button_unchecked_rounded,
        color: selected ? colors.accent : colors.textMuted,
      );
    } else if (reorderable) {
      leading = ReorderableDragStartListener(
        index: index,
        child: Icon(Icons.drag_handle, color: colors.textMuted),
      );
    } else {
      leading = null;
    }

    return Dismissible(
      key: ObjectKey(line),
      direction: swipe ? DismissDirection.endToStart : DismissDirection.none,
      onDismissed: (_) => onSwiped(),
      background: Container(
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.symmetric(horizontal: 20),
        color: colors.danger,
        child: Icon(Icons.delete_outline, color: colors.onAccent),
      ),
      child: GestureDetector(
        onSecondaryTapDown: onSecondaryTapDown,
        child: Material(
          color: surface,
          child: _Hovered(
            builder: (context, hovered) => ListTile(
              dense: true,
              selected: selected,
              selectedTileColor: colors.accent.withValues(alpha: 0.12),
              onTap: onTap,
              onLongPress: onLongPress,
              leading: leading,
              title: _KeyText(
                key == null ? line.text : groupKey(key),
                problem: key == null,
              ),
              subtitle: subtitle,
              trailing: menu == null
                  ? null
                  : _showOnHover(
                      hovered,
                      PopupMenuButton<_RowAction>(
                        icon: Icon(Icons.more_vert, color: colors.textMuted),
                        onSelected: onAction,
                        itemBuilder: (_) => menu(),
                      ),
                    ),
            ),
          ),
        ),
      ),
    );
  }
}

enum _RowAction { top, bottom, edit, copy, delete }

/// Builds a row with whether the pointer is over it or the keyboard is in
/// it: see [_showOnHover].
class _Hovered extends StatefulWidget {
  const _Hovered({required this.builder});

  final Widget Function(BuildContext context, bool hovered) builder;

  @override
  State<_Hovered> createState() => _HoveredState();
}

class _HoveredState extends State<_Hovered> {
  var _pointer = false;
  var _focus = false;

  @override
  Widget build(BuildContext context) => MouseRegion(
    onEnter: (_) => setState(() => _pointer = true),
    onExit: (_) => setState(() => _pointer = false),
    child: Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onFocusChange: (focused) => setState(() => _focus = focused),
      child: widget.builder(context, _pointer || _focus),
    ),
  );
}

/// A row's own button, shown with a mouse only on the row it points at, or
/// the one the keyboard is in: on every row, a column of them was most of
/// what a desktop list showed. Always by touch, which has no pointer. Hidden,
/// it still takes a click and is still read aloud.
Widget _showOnHover(bool hovered, Widget button) => hasKeyboard
    ? Opacity(
        opacity: hovered ? 1 : 0,
        alwaysIncludeSemantics: true,
        child: button,
      )
    : button;

/// One list on a window wide enough for two: a card, with its heading - or,
/// for the user's, the selection's bar - above the rows.
class _Pane extends StatelessWidget {
  const _Pane({required this.header, required this.child});

  final Widget header;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return Material(
      color: colors.card,
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(height: 56, child: header),
          Divider(height: 1, thickness: 1, color: colors.divider),
          Expanded(child: child),
        ],
      ),
    );
  }
}

/// A pane's title, and how many keys its list holds once that is known.
class _PaneTitle extends StatelessWidget {
  const _PaneTitle(this.title, {this.count});

  final String title;
  final int? count;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return Row(
      spacing: 10,
      children: [
        Flexible(
          child: Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: colors.textPrimary,
              fontSize: 16,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        if (count != null)
          Text(
            '$count',
            style: TextStyle(color: colors.textSecondary, fontSize: 14),
          ),
      ],
    );
  }
}

/// Where the user dictionary stands against the Flipper, as one icon in the
/// title bar.
///
/// Always the same size, so nothing moves when it changes: a status line
/// above the list that came and went pushed the whole list down at the first
/// edit of every visit. Its text is the tooltip. A failure is also told when
/// it happens - in a notice that retries when tapped, or, for a dropped link,
/// by the dialog [_KeyDictPageState._tellDisconnected] opens - and tapping
/// the failure icon retries.
class _SaveIndicator extends StatelessWidget {
  const _SaveIndicator({required this.controller});

  final KeyDictController controller;

  static const _slot = 48.0;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;

    Widget slot(String message, Widget child) => Tooltip(
      message: message,
      child: SizedBox.square(
        dimension: _slot,
        child: Center(child: child),
      ),
    );

    if (!controller.connected) {
      return slot(l10n.keyDictsDisconnectedTitle, const Icon(Icons.link_off));
    }
    if (controller.load != KeyDictLoad.ready) {
      return const SizedBox.square(dimension: _slot);
    }
    return switch (controller.save) {
      KeyDictSave.pending || KeyDictSave.saving => slot(
        l10n.keyDictsSaving,
        SizedBox.square(
          dimension: 18,
          child: CircularProgressIndicator(
            strokeWidth: 2,
            color: context.appColors.onAccent,
          ),
        ),
      ),
      KeyDictSave.failed => SizedBox.square(
        dimension: _slot,
        child: IconButton(
          tooltip: notSavedText(l10n, controller.saveFailure),
          icon: const Icon(Icons.sync_problem),
          onPressed: () =>
              guarded('[KeyDict] retry the save', controller.retry),
        ),
      ),
      // Not "saved": what was saved is the Flipper's list, without the
      // changes made here.
      KeyDictSave.saved when controller.reloadedAfterChange => slot(
        l10n.keyDictsReloaded,
        Icon(Icons.history, color: context.appColors.onAccent),
      ),
      KeyDictSave.saved when controller.edited => slot(
        l10n.keyDictsSaved,
        const Icon(Icons.cloud_done_outlined),
      ),
      KeyDictSave.saved => const SizedBox.square(dimension: _slot),
    };
  }
}

/// Says the Flipper went, and closes itself once it is back.
class _DisconnectedDialog extends StatefulWidget {
  const _DisconnectedDialog({required this.controller});

  final KeyDictController controller;

  @override
  State<_DisconnectedDialog> createState() => _DisconnectedDialogState();
}

class _DisconnectedDialogState extends State<_DisconnectedDialog> {
  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onChanged);
    // In the background no frame is drawn, and the Flipper can be back before
    // this dialog is built.
    WidgetsBinding.instance.addPostFrameCallback((_) => _onChanged());
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onChanged);
    super.dispose();
  }

  void _onChanged() {
    if (!mounted || !widget.controller.connected) return;
    final route = ModalRoute.of(context);
    if (route == null || !route.isActive) return;
    if (route.isCurrent) {
      Navigator.of(context).pop();
    } else {
      // What was opened over it is not this dialog's to close.
      Navigator.of(context).removeRoute(route);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final l10n = context.l10n;
    return AlertDialog(
      icon: Icon(Icons.link_off, color: colors.danger),
      title: Text(
        l10n.keyDictsDisconnectedTitle,
        style: TextStyle(color: colors.dialogText),
      ),
      content: Text(
        l10n.keyDictsDisconnectedMessage,
        style: TextStyle(color: colors.dialogMuted, height: 1.4),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.commonOk),
        ),
      ],
    );
  }
}

/// Asks what a clean-up takes out of the user dictionary, with how many of
/// each it would be. Answers the choice, or null when cancelled.
///
/// Follows the controller, so that the count of keys also in the system
/// dictionary arrives with that dictionary if it is still being read.
class _CleanUpDialog extends StatefulWidget {
  const _CleanUpDialog({
    required this.controller,
    required this.duplicates,
    required this.inSystem,
  });

  final KeyDictController controller;
  final bool duplicates;
  final bool inSystem;

  @override
  State<_CleanUpDialog> createState() => _CleanUpDialogState();
}

class _CleanUpDialogState extends State<_CleanUpDialog> {
  late bool _duplicates = widget.duplicates;
  late bool _inSystem = widget.inSystem;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.controller,
    builder: (context, _) {
      final colors = context.appColors;
      final l10n = context.l10n;
      final controller = widget.controller;
      final systemRead = controller.builtIn != null;
      final systemFailure = controller.builtInFailure;
      // Each count is what its box takes with the other as it stands: a
      // ticked box says what will go, an empty one what ticking it adds.
      // Duplicates are taken ahead of system keys, so with only the system
      // box ticked, the lower copies of a system key are going already and
      // are not counted again.
      final both = controller.planCleanUp(duplicates: true, inSystem: true);
      final system = controller
          .planCleanUp(duplicates: false, inSystem: true)
          .inSystem;
      final duplicates =
          (_duplicates || !_inSystem
                  ? both.duplicates
                  : both.duplicates.difference(system))
              .length;
      final inSystem = (_duplicates ? both.inSystem : system).length;
      // No system key is known until the system dictionary is read.
      final any =
          (_duplicates && duplicates > 0) || (_inSystem && inSystem > 0);

      Widget option({
        required bool value,
        required ValueChanged<bool>? onChanged,
        required String title,
        required String hint,
        required int? count,
      }) => CheckboxListTile(
        value: value,
        onChanged: onChanged == null ? null : (v) => onChanged(v ?? false),
        controlAffinity: ListTileControlAffinity.leading,
        contentPadding: EdgeInsets.zero,
        title: Text(title, style: TextStyle(color: colors.dialogText)),
        subtitle: Text(hint, style: TextStyle(color: colors.dialogMuted)),
        secondary: count == null
            ? null
            : Text('$count', style: TextStyle(color: colors.dialogText)),
      );

      return AlertDialog(
        title: Text(
          l10n.keyDictsCleanUpTitle,
          style: TextStyle(color: colors.dialogText),
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            option(
              value: _duplicates,
              onChanged: (v) => setState(() => _duplicates = v),
              title: l10n.keyDictsCleanUpDuplicates,
              hint: l10n.keyDictsCleanUpDuplicatesHint,
              count: duplicates,
            ),
            option(
              value: _inSystem,
              onChanged: systemRead
                  ? (v) => setState(() => _inSystem = v)
                  : null,
              title: l10n.keyDictsCleanUpInSystem,
              hint: switch (systemFailure) {
                _ when systemRead => l10n.keyDictsCleanUpInSystemHint,
                final failure? => readFailedText(
                  l10n,
                  failure,
                  other: l10n.keyDictsSystemFailed,
                ),
                null => l10n.keyDictsCleanUpInSystemWaiting,
              },
              count: systemRead ? inSystem : null,
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(l10n.commonCancel),
          ),
          TextButton(
            onPressed: any
                ? () =>
                      Navigator.of(context)
                          .pop((duplicates: _duplicates, inSystem: _inSystem))
                : null,
            child: Text(l10n.keyDictsCleanUp),
          ),
        ],
      );
    },
  );
}

class _KeyText extends StatelessWidget {
  const _KeyText(this.text, {this.problem = false});

  final String text;
  final bool problem;

  @override
  Widget build(BuildContext context) => Text(
    text,
    style: TextStyle(
      fontFamily: 'monospace',
      fontFamilyFallback: const ['Courier New', 'monospace'],
      fontSize: 14.5,
      color: problem
          ? context.appColors.textSecondary
          : context.appColors.textPrimary,
    ),
  );
}

class _Tag extends StatelessWidget {
  const _Tag(this.text, {this.warn = false});

  final String text;
  final bool warn;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final color = warn ? colors.danger : colors.info;
    return Text(text, style: TextStyle(color: color, fontSize: 12));
  }
}

class _Hint extends StatelessWidget {
  const _Hint(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      child: Text(
        text,
        textAlign: TextAlign.center,
        style: TextStyle(color: context.appColors.textMuted, fontSize: 12.5),
      ),
    ),
  );
}

class _Failure extends StatelessWidget {
  const _Failure({required this.text, required this.onRetry});

  final String text;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            text,
            textAlign: TextAlign.center,
            style: TextStyle(color: context.appColors.textMuted),
          ),
          const SizedBox(height: 12),
          FilledButton(
            onPressed: onRetry,
            child: Text(context.l10n.commonRetry),
          ),
        ],
      ),
    ),
  );
}

/// A [SnackBarAction] with an icon before its label, which Material's own
/// does not take. A subclass rather than a button in the bar's content, so
/// the bar still places it as its action - measuring only the label when it
/// decides whether the action fits beside the message.
class _IconAction extends SnackBarAction {
  const _IconAction({
    required this.icon,
    required super.label,
    required super.onPressed,
  });

  final IconData icon;

  @override
  State<_IconAction> createState() => _IconActionState();
}

class _IconActionState extends State<_IconAction> {
  @override
  Widget build(BuildContext context) {
    return TextButton.icon(
      // The theme's action colour, as Material's own action takes: the bar
      // wraps its action in a button theme of its own, which is the scheme's
      // secondary - a blue - in light mode.
      style: TextButton.styleFrom(
        foregroundColor: SnackBarTheme.of(context).actionTextColor,
      ),
      // A second press as the bar slides out is harmless: Undo puts a line
      // back only once, and the hide reaches only this bar - the next one
      // shows once it is gone.
      onPressed: () {
        widget.onPressed();
        ScaffoldMessenger.of(context)
            .hideCurrentSnackBar(reason: SnackBarClosedReason.action);
      },
      icon: Icon(widget.icon),
      label: Text(widget.label),
    );
  }
}
