import 'dart:async';

import 'package:flipperlib/flipperlib.dart';
import 'package:flutter/material.dart';

import '../../../components/cardlist.dart';
import '../../../components/dialogs/confirm.dart';
import '../../../components/dialogs/connection.dart';
import '../../../components/icon.dart';
import '../../../components/navigation.dart';
import '../../../components/path.dart' show dirname;
import '../../../services/guarded.dart';
import '../../../services/key_dicts/built_in_cache.dart';
import '../../../services/key_dicts/key_dict_device.dart';
import '../../../services/localization/l10n.dart';
import '../../../services/logging.dart';
import '../../../services/storage/key_dict_storage.dart' show keyDictFileOf;
import '../../../theme/theme.dart';
import 'clean_up_settings.dart';
import 'key_dict_controller.dart';
import 'key_dict_page.dart';
import 'kinds.dart';

/// The Flipper's key dictionaries, one row each, with the size of the user's
/// own list.
///
/// Owns a controller per dictionary for as long as it is open, and hands it to
/// the page it opens. Reading every user list here is what counts them, so the
/// page opens on what was already read rather than reading it again - and a
/// save still running when that page is left goes on here rather than being
/// dropped with it.
///
/// With [open], one dictionary's page is all it shows once that dictionary
/// is read - before, or with no Flipper, the overview's messages under its
/// title: what Files opens a dictionary file in. Leaving that page leaves
/// this, after the same wait for its save.
class KeyDictsPage extends StatefulWidget {
  const KeyDictsPage({
    super.key,
    required this.client,
    this.open,
    this.device,
    this.cache,
    this.cleanUpSettings,
  });

  /// The user or the system file of a dictionary, to show alone - on the tab
  /// of the file it is. A path that is neither shows the overview.
  final String? open;

  /// The Flipper the dictionaries are on. Every request is bound to the
  /// session that was current when the list was read, so a save cannot land
  /// on a Flipper switched to afterwards. ADR 0002.
  final FlipperClient client;

  /// The device, for a test. Production builds one over [client].
  @visibleForTesting
  final KeyDictDevice? device;

  /// Where built-in lists are kept, for a test.
  @visibleForTesting
  final BuiltInDictCache? cache;

  /// What a clean-up takes out, for a test. Production builds one, read when
  /// a clean-up is first asked for.
  @visibleForTesting
  final KeyDictCleanUpSettings? cleanUpSettings;

  @override
  State<KeyDictsPage> createState() => _KeyDictsPageState();
}

class _KeyDictsPageState extends State<KeyDictsPage> {
  late final BuiltInDictCache _cache =
      widget.cache ?? const FileBuiltInDictCache();
  late final KeyDictCleanUpSettings _cleanUp =
      widget.cleanUpSettings ?? KeyDictCleanUpSettings();

  /// The dictionary [KeyDictsPage.open] names, and whether it named its
  /// system file - by [keyDictFileOf], the matcher Files opened it by.
  late final _opened = switch (widget.open) {
    final path? => keyDictFileOf(path),
    null => null,
  };
  late final KeyDictKind? _only = KeyDictKind.values
      .where((kind) => kind.paths == _opened?.paths)
      .firstOrNull;
  late final bool _onSystem = _opened?.system ?? false;

  /// The dictionaries this Flipper has, in [KeyDictKind] order. Null until the
  /// folders have been listed.
  Map<KeyDictKind, KeyDictController>? _controllers;
  bool _listing = false;

  /// Why the folders could not be listed: only [KeyDictFailure.disconnected]
  /// is told apart, the rest is [KeyDictFailure.other].
  KeyDictFailure? _listFailure;

  /// The Flipper the dictionaries were listed on; null until one was there.
  KeyDictDevice? _device;

  /// Whether [_device] could be reached, as of the last listing or change of
  /// the link. While false, the page says no Flipper is connected in place of
  /// the rows - unless a list has a change still to save.
  bool _connected = false;

  /// Whether the link came back while a listing was out, to be looked at
  /// once it is over: the listing may fail for that very drop, and the event
  /// that would have listed again has gone by.
  bool _listWhenDone = false;

  StreamSubscription<FlipperConnectionState>? _link;

  /// Whether a dictionary's page is open over this one: its controller is in
  /// use, so the list is not replaced under it.
  bool _inside = false;

  bool _leaving = false;

  /// Whether the leave dialog is open, so that it is never shown twice.
  bool _asking = false;

  @override
  void initState() {
    super.initState();
    _link = widget.client.connectionStream.listen(_onLink);
    unawaited(guarded('[KeyDict] list the dictionaries', _list));
  }

  @override
  void dispose() {
    unawaited(guarded('[KeyDict] stop following the link', _link!.cancel));
    _disposeControllers();
    super.dispose();
  }

  /// Follows the link. Every list hears of it, so that a save or read the
  /// link took runs again once the same Flipper answers. Once a Flipper
  /// answers, the dictionaries are listed afresh if none was listed yet, if
  /// they were listed on another Flipper, or if the last listing failed -
  /// not when that would drop a change, and not while a dictionary's page is
  /// open over this one: [_open] lists when that page closes.
  void _onLink(FlipperConnectionState state) {
    if (!mounted) return;
    final ready = state.rpcReady;
    for (final controller in _all) {
      controller.linkChanged(rpcReady: ready);
    }
    setState(() => _connected = _device?.isAlive ?? false);
    if (!ready) return;
    if (_listing) {
      _listWhenDone = true;
    } else if (!_connected || _listFailure != null) {
      unawaited(guarded('[KeyDict] list the dictionaries once back', _list));
    }
  }

  Future<void> _open(KeyDictController controller) async {
    _inside = true;
    try {
      await pushPage<void>(
        context,
        (_) => KeyDictPage(controller: controller, cleanUpSettings: _cleanUp),
      );
    } finally {
      _inside = false;
    }
    // What the link did while the page was open, and was held off for it.
    if (mounted && !(_device?.isAlive ?? false)) await _list();
  }

  /// The dictionaries' controllers; none before the first listing.
  Iterable<KeyDictController> get _all =>
      _controllers?.values ?? const <KeyDictController>[];

  void _disposeControllers() {
    for (final controller in _all) {
      controller.removeListener(_onChanged);
      controller.dispose();
    }
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  /// Whether any list has a change the Flipper does not hold yet.
  bool get _unsettled => _all.any((c) => c.save != KeyDictSave.saved);

  bool get _anyFailed => _all.any((c) => c.save == KeyDictSave.failed);

  /// Lists the folders the dictionaries live in, then reads each user list.
  ///
  /// A dictionary is shown when either of its files is on the card: the
  /// built-in file says this firmware tries that list at all, and a user file
  /// on its own is still keys somebody kept.
  Future<void> _list() async {
    if (_listing || _unsettled || _inside) return;
    // A fresh device each time, so a refresh after connecting another
    // Flipper binds to that one rather than failing against the old session.
    final device = widget.device ?? FlipperKeyDictDevice(widget.client);
    // Nothing to list on: said as it is, rather than as a link that was lost.
    if (!device.isAlive) {
      setState(() => _connected = false);
      return;
    }
    setState(() {
      _listing = true;
      _listFailure = null;
      _device = device;
      _connected = true;
    });
    try {
      final kinds = [
        for (final kind in KeyDictKind.values)
          if (_only == null || kind == _only) kind,
      ];
      final folders = [
        ...{for (final kind in kinds) dirname(kind.paths.user)},
      ];
      // Both at once, and both listened to: awaited one after the other, the
      // second's failure would have nobody to catch it once the first threw.
      // Failing at the first error, so that it is classified while the link
      // that caused it is still the one in question.
      final listed = await Future.wait([
        for (final f in folders) device.files(f),
      ], eagerError: true);
      final present = {
        for (var i = 0; i < folders.length; i++) folders[i]: listed[i] ?? {},
      };
      // Matched as Files matches them, without case: on the card's FAT a
      // name in capitals is the same file.
      final available = [
        for (final kind in kinds)
          if (present[dirname(kind.paths.user)]!.any(
            (name) =>
                keyDictFileOf('${dirname(kind.paths.user)}/$name')?.paths ==
                kind.paths,
          ))
            kind,
      ];
      // The rows cannot be opened while this runs, so nothing can have been
      // edited since the check at the top; checked again all the same, because
      // replacing a controller with an edit not on the Flipper drops the edit.
      if (!mounted || _unsettled) return;
      _disposeControllers();
      final controllers = {
        for (final kind in available)
          kind: KeyDictController(kind: kind, device: device, cache: _cache)
            ..addListener(_onChanged),
      };
      setState(() => _controllers = controllers);
      await Future.wait([
        for (final MapEntry(key: kind, value: controller)
            in controllers.entries)
          controller.reload(listing: present[dirname(kind.paths.user)]),
      ]);
    } catch (e) {
      LogService.caught('[KeyDict] listing the dictionary folders failed: $e');
      final failure = !device.isAlive || device.isLinkDrop(e)
          ? KeyDictFailure.disconnected
          : KeyDictFailure.other;
      if (mounted) setState(() => _listFailure = failure);
    } finally {
      if (mounted) setState(() => _listing = false);
      if (_listWhenDone) {
        _listWhenDone = false;
        if (mounted && (_listFailure != null || !device.isAlive)) {
          unawaited(
            guarded('[KeyDict] list the dictionaries once back', _list),
          );
        }
      }
    }
  }

  /// Leaving waits for every save to land or fail, here, where a failure can
  /// be seen - a save let go with the page would fail with nobody told - and
  /// asks before leaving one that failed behind.
  ///
  /// A second Back while the saves are still out asks at once: on a stalled
  /// link the wait can run to minutes, the upload's own timeout.
  Future<void> _leave() async {
    final navigator = Navigator.of(context);
    // Closed by its route, not by whatever is on top: a dictionary shown
    // alone can open a dialog of its own - the link going says so in one -
    // while the saves are waited for.
    final route = ModalRoute.of(context);
    void close() {
      if (route != null && closeAbove(navigator, route)) navigator.pop();
    }

    if (_leaving) {
      if (await _confirmLeave()) close();
      return;
    }
    setState(() => _leaving = true);
    try {
      await Future.wait([for (final controller in _all) controller.settle()]);
    } finally {
      if (mounted) setState(() => _leaving = false);
    }
    // Not once the route is on its way out, which the other Back can have
    // started while this one waited: a question asked now would stand over
    // whatever is left. An open dialog is the one that decides.
    if (!mounted || !(route?.isActive ?? false) || _asking) return;
    if (_anyFailed && !await _confirmLeave()) return;
    close();
  }

  /// Asks whether to leave changes the Flipper does not hold. False when the
  /// question is already on screen.
  Future<bool> _confirmLeave() async {
    if (_asking) return false;
    _asking = true;
    try {
      final l10n = context.l10n;
      return await QConfirmDialog.show(
        context,
        title: l10n.keyDictsLeaveTitle,
        message: l10n.keyDictsLeaveMessage,
        confirmLabel: l10n.keyDictsLeave,
        cancelLabel: l10n.keyDictsStay,
      );
    } finally {
      _asking = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final controllers = _controllers;
    final only = _only;
    final shown = only == null ? null : controllers?[only];

    return PopScope(
      canPop: !_unsettled && !_leaving,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) unawaited(guarded('[KeyDict] leave the tool', _leave));
      },
      // Kept up when the link goes, as the page is when opened from the rows:
      // it says so itself, and stops taking edits. Keyed by its controller: a
      // listing on another Flipper hands it a new one, and the page's state
      // follows the one it was built with.
      child: shown != null
          ? KeyDictPage(
              key: ObjectKey(shown),
              controller: shown,
              cleanUpSettings: _cleanUp,
              onSystem: _onSystem,
            )
          : _overview(context, controllers),
    );
  }

  /// The rows, or what is said in their place.
  Widget _overview(
    BuildContext context,
    Map<KeyDictKind, KeyDictController>? controllers,
  ) {
    final colors = context.appColors;
    final l10n = context.l10n;
    return Scaffold(
      backgroundColor: colors.background,
      appBar: AppBar(
        backgroundColor: colors.accent,
        foregroundColor: colors.onAccent,
        title: Text(_only?.title(l10n) ?? l10n.keyDictsTitle),
        actions: [
          const _InfoButton(),
          IconButton(
            tooltip: l10n.commonRefresh,
            onPressed: _listing || _unsettled
                ? null
                : () => guarded('[KeyDict] refresh', _list),
            // Also while leaving waits for the saves: the one sign that
            // Back is doing something.
            icon: _listing || _leaving
                ? SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: colors.onAccent,
                    ),
                  )
                : const Icon(Icons.refresh),
          ),
        ],
      ),
      body: RefreshIndicator(
        // `guarded`, as the other pull-to-refresh pages do: RefreshIndicator
        // does not catch a rejected onRefresh (#23).
        onRefresh: () => guarded('[KeyDict] pull to refresh', _list),
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.symmetric(vertical: 12),
          children: [
            // While any list has a change still to save, every row
            // stays, and that list's row says the save waits for the
            // Flipper once the save has failed.
            if (!_connected && !_unsettled)
              _Message(
                l10n.keyDictsNotConnected,
                hint: l10n.keyDictsNotConnectedHint,
                action: l10n.commonConnect,
                onAction: () => guarded(
                  '[KeyDict] connect a Flipper',
                  () => promptConnectDevice(context),
                ),
              )
            else if (_listFailure case final failure?)
              _Message(
                failure == KeyDictFailure.disconnected
                    ? l10n.keyDictsReadDisconnected
                    : l10n.keyDictsListFailed,
                action: l10n.commonRetry,
                onAction: _unsettled
                    ? null
                    : () => guarded('[KeyDict] list again', _list),
              )
            else if (controllers == null)
              const Padding(
                padding: EdgeInsets.all(24),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (controllers.isEmpty)
              _Message(l10n.keyDictsNoneOnFlipper)
            else
              for (final category in {
                for (final kind in KeyDictKind.values) kind.category,
              })
                if (controllers.keys.any((k) => k.category == category)) ...[
                  GroupedCardList<KeyDictKind>(
                    title: category.title,
                    items: [
                      for (final kind in controllers.keys)
                        if (kind.category == category) kind,
                    ],
                    // Not while listing: the controller a row opens with is
                    // about to be replaced.
                    onTap: (kind) => _listing || _leaving
                        ? null
                        : () => guarded(
                            '[KeyDict] open ${kind.name}',
                            () => _open(controllers[kind]!),
                          ),
                    itemBuilder: (context, kind) =>
                        _DictRow(kind: kind, controller: controllers[kind]!),
                  ),
                  const SizedBox(height: 16),
                ],
          ],
        ),
      ),
    );
  }
}

/// The title-bar button that explains the two parts of a dictionary.
class _InfoButton extends StatelessWidget {
  const _InfoButton();

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return IconButton(
      tooltip: l10n.keyDictsInfo,
      icon: const Icon(Icons.info_outline),
      onPressed: () {
        final colors = context.appColors;
        unawaited(
          guarded(
            '[KeyDict] explain the dictionaries',
            () => showDialog<void>(
              context: context,
              builder: (dialog) => AlertDialog(
                title: Text(
                  l10n.keyDictsInfoTitle,
                  style: TextStyle(color: colors.dialogText),
                ),
                content: Text(
                  l10n.keyDictsInfoBody,
                  style: TextStyle(color: colors.dialogMuted, height: 1.4),
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.of(dialog).pop(),
                    child: Text(l10n.commonGotIt),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _DictRow extends StatelessWidget {
  const _DictRow({required this.kind, required this.controller});

  final KeyDictKind kind;
  final KeyDictController controller;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final l10n = context.l10n;
    final doc = controller.document;
    var failed = true;
    final String status;
    if (controller.save == KeyDictSave.failed) {
      // Retried from the dictionary's own page, by its title-bar icon - or
      // by itself once the Flipper is back, after a dropped link.
      status = notSavedText(l10n, controller.saveFailure);
    } else if (controller.load == KeyDictLoad.failed) {
      status = readFailedText(l10n, controller.loadFailure);
    } else if (controller.reloadedAfterChange) {
      // A save that ran on after its page was left, and found the file
      // changed: here is where the user is when that happens.
      status = l10n.keyDictsReloaded;
    } else {
      failed = false;
      final unit = kind.unit(l10n);
      status = doc == null
          ? unit
          : '$unit · ${l10n.keyDictsUserCount(doc.entries.length)}';
    }

    return Row(
      children: [
        QIcon(asset: kind.category.asset, color: kind.category.color, size: 28),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                kind.title(l10n),
                style: TextStyle(
                  color: colors.textPrimary,
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                status,
                style: TextStyle(
                  color: failed ? colors.danger : colors.textMuted,
                  fontSize: 12.5,
                ),
              ),
            ],
          ),
        ),
        if (controller.load == KeyDictLoad.loading ||
            controller.save == KeyDictSave.saving)
          const SizedBox(
            width: 16,
            height: 16,
            child: CircularProgressIndicator(strokeWidth: 2),
          )
        else
          Icon(Icons.chevron_right, color: colors.textMuted),
      ],
    );
  }
}

class _Message extends StatelessWidget {
  const _Message(this.text, {this.hint, this.action, this.onAction});

  final String text;

  /// A smaller line under [text].
  final String? hint;

  /// The label of a button under them, shown when [onAction] is set.
  final String? action;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        children: [
          Text(
            text,
            textAlign: TextAlign.center,
            style: TextStyle(color: colors.textMuted),
          ),
          if (hint case final hint?) ...[
            const SizedBox(height: 4),
            Text(
              hint,
              textAlign: TextAlign.center,
              style: TextStyle(color: colors.textMuted, fontSize: 12.5),
            ),
          ],
          if ((action, onAction) case (final label?, final onTap?)) ...[
            const SizedBox(height: 8),
            TextButton(onPressed: onTap, child: Text(label)),
          ],
        ],
      ),
    );
  }
}
