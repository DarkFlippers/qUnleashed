import 'dart:async';

import 'package:flutter/material.dart';

import '../../../components/clipboard.dart';
import '../../../components/notification.dart';
import '../../../services/guarded.dart';
import '../../../services/key_dicts/key_dict_document.dart';
import '../../../services/localization/l10n.dart';
import '../../../theme/theme.dart';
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
  const KeyDictPage({super.key, required this.controller});

  final KeyDictController controller;

  @override
  State<KeyDictPage> createState() => _KeyDictPageState();
}

class _KeyDictPageState extends State<KeyDictPage> {
  KeyDictController get _controller => widget.controller;
  final _search = TextEditingController();
  String _query = '';

  @override
  void initState() {
    super.initState();
    _controller.addListener(_onChanged);
    // The built-in list is what the "also built-in" tag is read from, so it
    // is asked for as soon as a dictionary is open, not when its tab is.
    // After the first frame: the read says it has started before its first
    // await, and the overview listening to the same controller cannot be
    // rebuilt while this page is being built.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(
        guarded('[KeyDict] read the built-in list', _controller.loadBuiltIn),
      );
    });
  }

  @override
  void dispose() {
    _controller.removeListener(_onChanged);
    _search.dispose();
    super.dispose();
  }

  void _onChanged() {
    if (mounted) setState(() {});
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

  void _delete(int at) {
    final removed = _controller.remove(at);
    if (removed == null) return;
    final line = removed.line;
    context.showNotification(
      context.l10n.keyDictsDeleted(
        line.key == null ? line.text.trim() : groupKey(line.key!),
      ),
      duration: const Duration(seconds: 5),
      onTap: () => _controller.restore(removed),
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

    return DefaultTabController(
      length: 2,
      child: Scaffold(
        backgroundColor: colors.background,
        appBar: AppBar(
          backgroundColor: colors.accent,
          foregroundColor: colors.onAccent,
          title: Text(_controller.kind.title(l10n)),
          bottom: TabBar(
            labelColor: colors.onAccent,
            unselectedLabelColor: colors.onAccent.withValues(alpha: 0.7),
            indicatorColor: colors.onAccent,
            tabs: [
              Tab(text: l10n.keyDictsTabYours(doc?.entries.length ?? 0)),
              Tab(
                text: builtIn == null || _controller.builtInMissing
                    ? l10n.keyDictsTabBuiltIn
                    : l10n.keyDictsTabBuiltInCount(builtIn.length),
              ),
            ],
          ),
        ),
        floatingActionButton: doc == null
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
            _SaveStatus(controller: _controller),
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
    if (entries.isEmpty) return _Hint(l10n.keyDictsEmpty, centred: true);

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
      duplicate: duplicate[i],
      alsoBuiltIn:
          entries[i].key != null && _controller.isBuiltIn(entries[i].key!),
      onDelete: () => _delete(i),
      onEdit: () => guarded('[KeyDict] edit a key', () => _edit(i, entries[i])),
      onMove: (to) => _controller.move(i, to),
    );

    if (_query.isNotEmpty) {
      final shown = [
        for (var i = 0; i < entries.length; i++)
          if (_matches(entries[i].key ?? normalizeKeyInput(entries[i].text))) i,
      ];
      if (shown.isEmpty) return _Hint(l10n.keyDictsNoMatch, centred: true);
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
      header: _Hint(l10n.keyDictsYoursHint),
      itemCount: entries.length,
      onReorderItem: _controller.move,
      itemBuilder: (_, i) => row(i, reorderable: true),
    );
  }

  Widget _builtIn(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.appColors;
    final keys = _controller.builtIn;
    if (_controller.builtInFailure case final failure?) {
      return _Failure(
        text: readFailedText(l10n, failure, other: l10n.keyDictsBuiltInFailed),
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
                l10n.keyDictsBuiltInLoading,
                textAlign: TextAlign.center,
                style: TextStyle(color: colors.textMuted),
              ),
            ],
          ),
        ),
      );
    }
    if (_controller.builtInMissing) {
      return _Hint(l10n.keyDictsBuiltInMissing, centred: true);
    }

    final yours = _controller.document?.keys ?? const <String>{};
    final shown = [
      for (final key in keys)
        if (_matches(key)) key,
    ];
    if (shown.isEmpty) return _Hint(l10n.keyDictsNoMatch, centred: true);
    return ListView.builder(
      padding: const EdgeInsets.only(bottom: 88),
      itemCount: shown.length + 1,
      itemBuilder: (_, n) {
        if (n == 0) return _Hint(l10n.keyDictsBuiltInHint);
        final key = shown[n - 1];
        final mine = yours.contains(key);
        return ListTile(
          dense: true,
          title: _KeyText(groupKey(key)),
          subtitle: mine ? _Tag(l10n.keyDictsInYours) : null,
          trailing: IconButton(
            tooltip: l10n.keyDictsAddToYours,
            icon: const Icon(Icons.playlist_add),
            onPressed: mine || _controller.document == null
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
          if (alsoBuiltIn) _Tag(l10n.keyDictsAlsoBuiltIn),
        ],
      );
    } else {
      subtitle = null;
    }

    return Dismissible(
      key: ObjectKey(line),
      direction: DismissDirection.endToStart,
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
          trailing: PopupMenuButton<_RowAction>(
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
              if (index > 0)
                PopupMenuItem(
                  value: _RowAction.top,
                  child: Text(l10n.keyDictsMoveTop),
                ),
              if (index < count - 1)
                PopupMenuItem(
                  value: _RowAction.bottom,
                  child: Text(l10n.keyDictsMoveBottom),
                ),
              PopupMenuItem(
                value: _RowAction.edit,
                child: Text(l10n.keyDictsEdit),
              ),
              if (key != null)
                PopupMenuItem(
                  value: _RowAction.copy,
                  child: Text(l10n.commonCopy),
                ),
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

/// Where the user's list stands against the Flipper, in one line.
class _SaveStatus extends StatelessWidget {
  const _SaveStatus({required this.controller});

  final KeyDictController controller;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final l10n = context.l10n;

    final String text;
    var color = colors.textMuted;
    var busy = false;
    VoidCallback? retry;
    if (controller.load != KeyDictLoad.ready) return const SizedBox.shrink();
    switch (controller.save) {
      case KeyDictSave.pending || KeyDictSave.saving:
        text = l10n.keyDictsSaving;
        busy = true;
      case KeyDictSave.failed:
        text = notSavedText(l10n, controller.saveFailure);
        color = colors.danger;
        retry = () => guarded('[KeyDict] retry the save', controller.retry);
      case KeyDictSave.saved:
        if (controller.reloadedAfterChange) {
          text = l10n.keyDictsReloaded;
          color = colors.info;
        } else if (controller.edited) {
          text = l10n.keyDictsSaved;
        } else {
          return const SizedBox.shrink();
        }
    }

    return Container(
      width: double.infinity,
      color: colors.card,
      padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
      child: Row(
        children: [
          if (busy) ...[
            const SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            const SizedBox(width: 10),
          ],
          Expanded(
            child: Text(text, style: TextStyle(color: color, fontSize: 13)),
          ),
          if (retry != null)
            TextButton(onPressed: retry, child: Text(l10n.commonRetry)),
        ],
      ),
    );
  }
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
  const _Hint(this.text, {this.centred = false});

  final String text;
  final bool centred;

  @override
  Widget build(BuildContext context) {
    final child = Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      child: Text(
        text,
        textAlign: centred ? TextAlign.center : TextAlign.start,
        style: TextStyle(color: context.appColors.textMuted, fontSize: 12.5),
      ),
    );
    return centred ? Center(child: child) : child;
  }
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
