import 'dart:async';
import 'dart:io' as io;

import 'package:flutter/material.dart';

import '../services/guarded.dart';
import '../services/localization/l10n.dart';
import '../services/storage/documents_root.dart';
import '../theme/theme.dart';
import 'folder_pick.dart';
import 'notice.dart';
import 'notification.dart';

/// Says where the app's folder went, when it is not where it should be.
///
/// The user-facing half of #514. `appDocumentsDirectory` now resolves through
/// a list of candidates and proves each one by creating in it, so a machine
/// whose Documents folder cannot be entered gets a working app in the
/// application support folder instead of `PathNotFoundException` out of every
/// screen. That is the right trade, and it is **silent**, which is the half
/// this widget exists for: the user's keys, dumps and IR library are somewhere
/// they did not put them, every other sentence in the app says
/// `Documents/qUnleashed`, and nothing would otherwise connect the two.
///
/// Three rules, matching [PermissionNotice]'s so no caller has to hold two
/// sets:
///
///  * **It draws nothing unless there is something to say.** The ordinary
///    Documents folder draws nothing, and so does a folder the user picked —
///    their own choice is not news to them. Only
///    [DocumentsRootKind.fallback] is.
///  * **It draws nothing when resolution failed.** A throw here is the Android
///    permission case, which [PermissionNotice] already covers on this screen
///    with the right sentence and a button that grants it. Two notices about
///    one folder, one of them wrong, is worse than one.
///  * **It resolves once.** The future is taken in [initState], not in
///    `build`: `resolveDocumentsRoot` memoises on success, but I/O reached from
///    a build method is CLAUDE.md's first anti-pattern and a widget that is
///    correct only because of a cache somewhere else is one edit from being
///    the twelve-fetches-a-minute shape again (#135/#136).
class StorageRootNotice extends StatefulWidget {
  const StorageRootNotice({
    super.key,
    this.root,
    this.onChanged,
    this.padding = const EdgeInsets.only(top: 14),
  });

  /// The resolution to draw, instead of asking [resolveDocumentsRoot].
  ///
  /// Constructor injection rather than a library-level debug hook, which is
  /// what [ADR 0002](../../docs/adr/0002-dependencies-are-passed-in.md) asks
  /// of new code — and here it is the only way to reach one branch at all.
  /// A failed resolution is deliberately **not** memoised, so a test cannot
  /// pre-warm one the way it can pre-warm a success: the widget would start
  /// its own, real file I/O would not progress inside `testWidgets`' fake-async
  /// zone, and the future would sit pending forever. Nothing is drawn for a
  /// pending future either, so the case would pass without the branch it names
  /// ever running - which is the failure CLAUDE.md's last anti-pattern is
  /// about, and which four tests in this repository have already shipped.
  final Future<DocumentsRoot>? root;

  /// Called after the user picks a folder, so the host can re-read whatever it
  /// had already resolved. Nothing is moved on disk; see [chooseDocumentsRoot].
  final VoidCallback? onChanged;

  /// Space above the notice, so a host that stacks it does not have to wrap
  /// it — and pays no dead whitespace when nothing is drawn, which is what a
  /// `Padding` around this widget would cost.
  final EdgeInsetsGeometry padding;

  @override
  State<StorageRootNotice> createState() => _StorageRootNoticeState();
}

class _StorageRootNoticeState extends State<StorageRootNotice> {
  late Future<DocumentsRoot> _root;
  bool _picking = false;

  @override
  void initState() {
    super.initState();
    _root = widget.root ?? resolveDocumentsRoot();
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<DocumentsRoot>(
      future: _root,
      builder: (context, snapshot) {
        final root = snapshot.data;
        // Not `snapshot.hasError`: a rejection and a pending resolution both
        // mean "nothing to say yet", and the only state worth drawing is a
        // root that came back and is the wrong one.
        if (root == null || !root.isUnexpected) return const SizedBox.shrink();
        return Padding(padding: widget.padding, child: _card(context, root));
      },
    );
  }

  Widget _card(BuildContext context, DocumentsRoot root) {
    final tone = context.appColors.accent;
    return NoticeCard(
      tone: tone,
      icon: Icons.folder_off_outlined,
      title: context.l10n.storageRootElsewhereTitle,
      body: context.l10n.storageRootElsewhereBody(root.directory.path),
      actions: [
        noticeAction(
          context: context,
          tone: tone,
          label: context.l10n.storageRootChoose,
          // Disabled while a pick is open. `pickFolder` holds an app-wide
          // flag and answers null for a second call, which here would read as
          // a cancel and leave the button looking dead.
          //
          // `guarded` and not a bare `unawaited`: a tap cannot be awaited, so
          // without it a rejection from anything below would arrive in the log
          // as an unlabelled `[uncaught]` with nothing saying which operation
          // it was (#23). It also never rejects, which is what makes the
          // `VoidCallback` honest.
          onPressed: _picking
              ? null
              : () => unawaited(
                  guarded(
                    '[Paths] setting the folder for the app files',
                    _pick,
                  ),
                ),
        ),
      ],
    );
  }

  /// Takes no [BuildContext]. It uses `State.context`, so the `mounted`
  /// checks below are the ones the analyzer will accept as guarding it - a
  /// context passed in as a parameter is "unrelated" to this State's `mounted`
  /// and `use_build_context_synchronously` says so, which CI treats as fatal.
  Future<void> _pick() async {
    setState(() => _picking = true);
    try {
      // Never rejects, and a null is a cancel, a refusal or a second pick -
      // deliberately indistinguishable, with the cause already in the log
      // under this tag. Returning silently is the right shape for all three.
      final picked = await pickFolder(
        context,
        what: '[Paths] choosing a folder for the app files',
        dialogTitle: context.l10n.storageRootPickTitle,
        place: PickerPlace.storageRoot,
      );
      if (picked == null || picked.isEmpty) return;
      await chooseDocumentsRoot(io.Directory(picked));
      if (!mounted) return;
      // Re-resolved rather than trusted: the folder the user picked still has
      // to hold `qUnleashed`, and a read-only drive or a share that
      // disconnected between the pick and now would otherwise leave this
      // notice claiming the new folder while the app resolved back to the
      // fallback. The `FutureBuilder` draws nothing for a rejection, so a
      // chain that has lost its last candidate takes the notice with it -
      // every candidate it rejected is in the log, which is as far as this
      // screen can usefully go.
      final next = resolveDocumentsRoot();
      // A block and not an arrow. `() => _root = next` returns the assigned
      // value, which is a `Future`, and `setState` asserts its callback
      // returns none - so the arrow form threw out of the tap and left the
      // notice on screen claiming the old folder.
      setState(() {
        _root = next;
      });
      widget.onChanged?.call();
      final root = await next;
      if (!mounted) return;
      context.showNotification(
        context.l10n.storageRootChanged(root.directory.path),
        type: QNotificationType.good,
        duration: const Duration(seconds: 6),
      );
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }
}
