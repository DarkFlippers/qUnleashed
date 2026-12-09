import 'dart:async';

import 'package:flutter/material.dart';

import '../../../components/clipboard.dart';
import '../../../components/navigation.dart';
import '../../../components/notification.dart';
import '../../../services/guarded.dart';
import '../../../services/key_dicts/key_dict_document.dart';
import '../../../services/localization/l10n.dart';
import '../../../theme/theme.dart';
import 'clean_up_settings.dart';
import 'key_dict_controller.dart';
import 'key_input_sheet.dart';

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
/// The controller belongs to the overview, which read the list to count it and
/// keeps any save still running when this page is left.
class KeyDictPage extends StatefulWidget {
  const KeyDictPage({
    super.key,
    required this.controller,
    required this.cleanUpSettings,
    this.onSystem = false,
  });

  final KeyDictController controller;

  /// What a clean-up takes out, as last chosen. The overview's, shared by
  /// every dictionary.
  final KeyDictCleanUpSettings cleanUpSettings;

  /// Whether it opens on the system dictionary's tab rather than the user's.
  final bool onSystem;

  @override
  State<KeyDictPage> createState() => _KeyDictPageState();
}

class _KeyDictPageState extends State<KeyDictPage> {
  KeyDictController get _controller => widget.controller;
  final _search = TextEditingController();
  String _query = '';

  /// This page's own, so an Undo never outlives it: under the app's, a bar
  /// still up when the page is left would stay up on the page below, and put
  /// back a key from a list nobody is looking at.
  final _messenger = GlobalKey<ScaffoldMessengerState>();

  /// The delete the bar offers to undo, so that the bar goes once its Undo
  /// would do nothing.
  RemovedLine? _undo;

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

  /// Whether the dialog saying the Flipper went is on screen.
  bool _toldDisconnected = false;

  @override
  void initState() {
    super.initState();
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
    _search.dispose();
    super.dispose();
  }

  void _onChanged() {
    if (!mounted) return;
    setState(() {});
    final undo = _undo;
    if (undo != null && !_controller.canRestore(undo)) {
      _undo = null;
      _messenger.currentState?.hideCurrentSnackBar();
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
  void _tellDisconnected() {
    if (_toldDisconnected) return;
    final route = ModalRoute.of(context);
    // A page on its way out has nobody to tell.
    if (route != null && !closeAbove(Navigator.of(context), route)) return;
    _toldDisconnected = true;
    unawaited(
      guarded('[KeyDict] say the Flipper went', () async {
        try {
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

  Future<void> _edit(int at, KeyLine line) async {
    final doc = _controller.document;
    if (doc == null) return;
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

  void _delete(KeyLine line) {
    final removed = _controller.remove(line);
    // Gone already, read again or deleted another way: nothing to offer back.
    if (removed == null) return;
    final l10n = context.l10n;
    _undo = removed;
    // Cleared first: one Undo at a time, for the last key to go, rather than a
    // queue of them each waiting out the one before.
    _messenger.currentState
      ?..clearSnackBars()
      ..showSnackBar(
        SnackBar(
          content: Text(
            l10n.keyDictsDeletedKey(
              line.key == null ? line.text.trim() : groupKey(line.key!),
            ),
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

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final l10n = context.l10n;
    final doc = _controller.document;
    final builtIn = _controller.builtIn;

    return ScaffoldMessenger(
      key: _messenger,
      child: DefaultTabController(
        length: 2,
        initialIndex: widget.onSystem ? 1 : 0,
        child: Scaffold(
          backgroundColor: colors.background,
          appBar: AppBar(
            backgroundColor: colors.accent,
            foregroundColor: colors.onAccent,
            title: Text(_controller.kind.title(l10n)),
            actions: [
              _SaveIndicator(controller: _controller),
              if (doc != null && _controller.connected)
                IconButton(
                  tooltip: l10n.keyDictsCleanUp,
                  icon: const Icon(Icons.cleaning_services_outlined),
                  onPressed: () => guarded('[KeyDict] clean up', _cleanUp),
                ),
            ],
            bottom: TabBar(
              labelColor: colors.onAccent,
              unselectedLabelColor: colors.onAccent.withValues(alpha: 0.7),
              indicatorColor: colors.onAccent,
              tabs: [
                Tab(text: l10n.keyDictsTabUser(doc?.entries.length ?? 0)),
                Tab(
                  text: builtIn == null || _controller.builtInMissing
                      ? l10n.keyDictsTabSystem
                      : l10n.keyDictsTabSystemCount(builtIn.length),
                ),
              ],
            ),
          ),
          floatingActionButton: doc == null || !_controller.connected
              ? null
              : FloatingActionButton(
                  tooltip: l10n.keyDictsAdd,
                  backgroundColor: colors.accent,
                  foregroundColor: colors.onAccent,
                  onPressed: () => guarded('[KeyDict] add a key', _add),
                  child: const Icon(Icons.add),
                ),
          body: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                child: TextField(
                  controller: _search,
                  onChanged: (value) =>
                      setState(() => _query = normalizeKeyInput(value)),
                  style: TextStyle(color: colors.textPrimary),
                  decoration: InputDecoration(
                    isDense: true,
                    hintText: l10n.keyDictsSearch,
                    prefixIcon: const Icon(Icons.search, size: 20),
                    suffixIcon: _query.isEmpty
                        ? null
                        : IconButton(
                            tooltip: l10n.commonClear,
                            icon: const Icon(Icons.close, size: 18),
                            onPressed: () => setState(() {
                              _search.clear();
                              _query = '';
                            }),
                          ),
                  ),
                ),
              ),
              Expanded(
                // Built only when shown: the built-in list runs to thousands
                // of keys, and is filtered afresh at every keystroke.
                child: TabBarView(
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
    );
  }

  Widget _yours(BuildContext context) {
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
    // A row is its line object, which every edit carries over: two copies of
    // one key are two rows, and a swiped one never hands its spent Dismissible
    // to the copy that slides up into its place.
    Widget row(int i, {required bool reorderable}) => _EntryRow(
      key: ObjectKey(entries[i]),
      line: entries[i],
      index: i,
      count: entries.length,
      reorderable: reorderable,
      editable: editable,
      duplicate: duplicate[i],
      alsoBuiltIn:
          entries[i].key != null && _controller.isBuiltIn(entries[i].key!),
      onDelete: () => _delete(entries[i]),
      onEdit: () => guarded('[KeyDict] edit a key', () => _edit(i, entries[i])),
      onMove: (to) => _controller.move(i, to),
    );

    if (_query.isNotEmpty) {
      final shown = [
        for (var i = 0; i < entries.length; i++)
          if (_matches(entries[i].key ?? normalizeKeyInput(entries[i].text))) i,
      ];
      if (shown.isEmpty) return _Hint(l10n.keyDictsNoMatch);
      // No drag handles under a filter: a row dropped between two others that
      // are not next to each other in the list has no position to go to.
      return ListView.builder(
        padding: const EdgeInsets.only(bottom: 88),
        itemCount: shown.length,
        itemBuilder: (_, n) => row(shown[n], reorderable: false),
      );
    }

    return ReorderableListView.builder(
      buildDefaultDragHandles: false,
      padding: const EdgeInsets.only(bottom: 88),
      itemCount: entries.length,
      onReorderItem: _controller.move,
      // The same list while the Flipper is away, without its handles: another
      // kind of list in its place would start again from the top, at every
      // drop of the link and every return.
      itemBuilder: (_, i) => row(i, reorderable: editable),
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
    return ListView.builder(
      padding: const EdgeInsets.only(bottom: 88),
      itemCount: shown.length,
      itemBuilder: (_, n) {
        final key = shown[n];
        final mine = yours.contains(key);
        return ListTile(
          dense: true,
          title: _KeyText(groupKey(key)),
          subtitle: mine ? _Tag(l10n.keyDictsInUser) : null,
          trailing: IconButton(
            tooltip: l10n.keyDictsAddToUser,
            icon: const Icon(Icons.playlist_add),
            onPressed:
                mine || _controller.document == null || !_controller.connected
                ? null
                : () => _addBuiltIn(key),
          ),
        );
      },
    );
  }
}

class _EntryRow extends StatelessWidget {
  const _EntryRow({
    super.key,
    required this.line,
    required this.index,
    required this.count,
    required this.reorderable,
    required this.editable,
    required this.duplicate,
    required this.alsoBuiltIn,
    required this.onDelete,
    required this.onEdit,
    required this.onMove,
  });

  final KeyLine line;
  final int index;
  final int count;
  final bool reorderable;

  /// Whether the row can be moved, edited or deleted: not while the Flipper
  /// is away. It can still be copied.
  final bool editable;
  final bool duplicate;
  final bool alsoBuiltIn;
  final VoidCallback onDelete;
  final VoidCallback onEdit;
  final ValueChanged<int> onMove;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final l10n = context.l10n;
    final key = line.key;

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

    return Dismissible(
      key: ObjectKey(line),
      direction: editable ? DismissDirection.endToStart : DismissDirection.none,
      onDismissed: (_) => onDelete(),
      background: Container(
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.symmetric(horizontal: 20),
        color: colors.danger,
        child: Icon(Icons.delete_outline, color: colors.onAccent),
      ),
      child: Material(
        color: colors.background,
        child: ListTile(
          dense: true,
          leading: reorderable
              ? ReorderableDragStartListener(
                  index: index,
                  child: Icon(Icons.drag_handle, color: colors.textMuted),
                )
              : null,
          title: _KeyText(
            key == null ? line.text : groupKey(key),
            problem: key == null,
          ),
          subtitle: subtitle,
          // Nothing to offer on a line that is not a key, while it is not
          // editable.
          trailing: !editable && key == null
              ? null
              : PopupMenuButton<_RowAction>(
                  icon: Icon(Icons.more_vert, color: colors.textMuted),
                  onSelected: (action) {
                    switch (action) {
                      case _RowAction.top:
                        onMove(0);
                      case _RowAction.bottom:
                        onMove(count - 1);
                      case _RowAction.edit:
                        onEdit();
                      case _RowAction.copy:
                        unawaited(
                          guarded(
                            '[KeyDict] copy a key',
                            () => copyTextToClipboard(
                              context,
                              key!,
                              message: l10n.commonCopied,
                            ),
                          ),
                        );
                      case _RowAction.delete:
                        onDelete();
                    }
                  },
                  itemBuilder: (_) => [
                    if (editable && index > 0)
                      PopupMenuItem(
                        value: _RowAction.top,
                        child: Text(l10n.keyDictsMoveTop),
                      ),
                    if (editable && index < count - 1)
                      PopupMenuItem(
                        value: _RowAction.bottom,
                        child: Text(l10n.keyDictsMoveBottom),
                      ),
                    if (editable)
                      PopupMenuItem(
                        value: _RowAction.edit,
                        child: Text(l10n.keyDictsEdit),
                      ),
                    if (key != null)
                      PopupMenuItem(
                        value: _RowAction.copy,
                        child: Text(l10n.commonCopy),
                      ),
                    if (editable)
                      PopupMenuItem(
                        value: _RowAction.delete,
                        child: Text(l10n.commonDelete),
                      ),
                  ],
                ),
        ),
      ),
    );
  }
}

enum _RowAction { top, bottom, edit, copy, delete }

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

/// Says the Flipper went, and closes itself once it is back, if it is on top.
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
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onChanged);
    super.dispose();
  }

  void _onChanged() {
    if (!mounted || !widget.controller.connected) return;
    widget.controller.removeListener(_onChanged);
    // Only from the top: anything opened over it is not this dialog's to
    // close, and then it waits for the user like any other.
    if (isTopRoute(context)) Navigator.of(context).pop();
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
