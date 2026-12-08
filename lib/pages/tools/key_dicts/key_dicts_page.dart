import 'dart:async';

import 'package:flipperlib/flipperlib.dart';
import 'package:flutter/material.dart';

import '../../../components/cardlist.dart';
import '../../../components/dialogs/confirm.dart';
import '../../../components/icon.dart';
import '../../../components/navigation.dart';
import '../../../services/guarded.dart';
import '../../../services/key_dicts/built_in_cache.dart';
import '../../../services/key_dicts/key_dict_device.dart';
import '../../../services/localization/l10n.dart';
import '../../../services/logging.dart';
import '../../../theme/theme.dart';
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
class KeyDictsPage extends StatefulWidget {
  const KeyDictsPage({
    super.key,
    required this.client,
    this.device,
    this.cache,
  });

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

  @override
  State<KeyDictsPage> createState() => _KeyDictsPageState();
}

String _folder(String path) => path.substring(0, path.lastIndexOf('/'));

String _name(String path) => path.substring(path.lastIndexOf('/') + 1);

class _KeyDictsPageState extends State<KeyDictsPage> {
  late final BuiltInDictCache _cache =
      widget.cache ?? const FileBuiltInDictCache();

  /// The dictionaries this Flipper has, in [KeyDictKind] order. Null until the
  /// folders have been listed.
  Map<KeyDictKind, KeyDictController>? _controllers;
  bool _listing = false;
  bool _listFailed = false;
  bool _leaving = false;

  @override
  void initState() {
    super.initState();
    unawaited(guarded('[KeyDict] list the dictionaries', _list));
  }

  @override
  void dispose() {
    _disposeControllers();
    super.dispose();
  }

  void _disposeControllers() {
    for (final controller in _controllers?.values ?? <KeyDictController>[]) {
      controller.removeListener(_onChanged);
      controller.dispose();
    }
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  /// Whether any list has a change the Flipper does not hold yet.
  bool get _unsettled =>
      _controllers?.values.any((c) => c.save != KeyDictSave.saved) ?? false;

  bool get _anyFailed =>
      _controllers?.values.any((c) => c.save == KeyDictSave.failed) ?? false;

  /// Lists the folders the dictionaries live in, then reads each user list.
  ///
  /// A dictionary is shown when either of its files is on the card: the
  /// built-in file says this firmware tries that list at all, and a user file
  /// on its own is still keys somebody kept.
  Future<void> _list() async {
    if (_listing || _unsettled) return;
    setState(() {
      _listing = true;
      _listFailed = false;
    });
    try {
      // A fresh device each time, so a refresh after connecting another
      // Flipper binds to that one rather than failing against the old session.
      final device = widget.device ?? FlipperKeyDictDevice(widget.client);
      final folders = [
        ...{for (final kind in KeyDictKind.values) _folder(kind.paths.user)},
      ];
      // Both at once, and both listened to: awaited one after the other, the
      // second's failure would have nobody to catch it once the first threw.
      final listed = await Future.wait([
        for (final f in folders) device.files(f),
      ]);
      final present = {
        for (var i = 0; i < folders.length; i++) folders[i]: listed[i] ?? {},
      };
      final available = [
        for (final kind in KeyDictKind.values)
          if (present[_folder(kind.paths.user)]!.any(
            (name) =>
                name == _name(kind.paths.user) ||
                name == _name(kind.paths.system),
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
        for (final controller in controllers.values) controller.reload(),
      ]);
    } catch (e) {
      LogService.caught('[KeyDict] listing the dictionary folders failed: $e');
      if (mounted) setState(() => _listFailed = true);
    } finally {
      if (mounted) setState(() => _listing = false);
    }
  }

  /// Leaving waits for every save to land or fail, here, where a failure can
  /// be seen - a save let go with the page would fail with nobody told - and
  /// asks before leaving one that failed behind.
  Future<void> _leave() async {
    if (_leaving) return;
    setState(() => _leaving = true);
    final navigator = Navigator.of(context);
    try {
      await Future.wait([
        for (final controller in _controllers?.values ?? <KeyDictController>[])
          controller.settle(),
      ]);
      if (!mounted) return;
      if (_anyFailed) {
        final l10n = context.l10n;
        final leave = await QConfirmDialog.show(
          context,
          title: l10n.keyDictsLeaveTitle,
          message: l10n.keyDictsLeaveMessage,
          confirmLabel: l10n.keyDictsLeave,
          cancelLabel: l10n.keyDictsStay,
        );
        if (!leave || !mounted) return;
      }
      navigator.pop();
    } finally {
      if (mounted) setState(() => _leaving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final l10n = context.l10n;
    final controllers = _controllers;

    return PopScope(
      canPop: !_unsettled && !_leaving,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) unawaited(guarded('[KeyDict] leave the tool', _leave));
      },
      child: Scaffold(
        backgroundColor: colors.background,
        appBar: AppBar(
          backgroundColor: colors.accent,
          foregroundColor: colors.onAccent,
          title: Text(l10n.keyDictsTitle),
          actions: [
            IconButton(
              tooltip: l10n.commonRefresh,
              onPressed: _listing || _unsettled
                  ? null
                  : () => guarded('[KeyDict] refresh', _list),
              icon: _listing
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
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Text(
                  l10n.keyDictsIntro,
                  style: TextStyle(fontSize: 13, color: colors.textMuted),
                ),
              ),
              if (_listFailed)
                _Message(l10n.keyDictsListFailed)
              else if (controllers == null)
                const Padding(
                  padding: EdgeInsets.all(24),
                  child: Center(child: CircularProgressIndicator()),
                )
              else if (controllers.isEmpty)
                _Message(l10n.keyDictsNoneOnFlipper)
              else
                for (final band in KeyDictBand.values)
                  if (controllers.keys.any((k) => k.band == band)) ...[
                    GroupedCardList<KeyDictKind>(
                      title: switch (band) {
                        KeyDictBand.nfc => l10n.keyDictsGroupNfc,
                        KeyDictBand.rfid => l10n.keyDictsGroupRfid,
                      },
                      items: [
                        for (final kind in controllers.keys)
                          if (kind.band == band) kind,
                      ],
                      // Not while listing: the controller a row opens with is
                      // about to be replaced.
                      onTap: (kind) => _listing || _leaving
                          ? null
                          : () => pushPage<void>(
                              context,
                              (_) =>
                                  KeyDictPage(controller: controllers[kind]!),
                            ),
                      itemBuilder: (context, kind) =>
                          _DictRow(kind: kind, controller: controllers[kind]!),
                    ),
                    const SizedBox(height: 16),
                  ],
            ],
          ),
        ),
      ),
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
    final failed =
        controller.load == KeyDictLoad.failed ||
        controller.save == KeyDictSave.failed;
    final String status;
    if (controller.save == KeyDictSave.failed) {
      // The Retry is on the dictionary's own page.
      status = switch (controller.saveFailure) {
        KeyDictFailure.inUse => l10n.keyDictsNotSavedInUse,
        KeyDictFailure.disconnected => l10n.keyDictsNotSavedDisconnected,
        _ => l10n.keyDictsNotSaved,
      };
    } else if (controller.load == KeyDictLoad.failed) {
      status = switch (controller.loadFailure) {
        KeyDictFailure.inUse => l10n.keyDictsReadInUse,
        KeyDictFailure.disconnected => l10n.keyDictsReadDisconnected,
        _ => l10n.keyDictsReadFailed,
      };
    } else if (doc == null) {
      status = kind.unit(l10n);
    } else {
      status =
          '${kind.unit(l10n)} · ${l10n.keyDictsYourCount(doc.entries.length)}';
    }

    return Row(
      children: [
        QIcon(asset: kind.iconAsset, color: kind.iconColor, size: 28),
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
  const _Message(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.all(24),
    child: Text(
      text,
      textAlign: TextAlign.center,
      style: TextStyle(color: context.appColors.textMuted),
    ),
  );
}
