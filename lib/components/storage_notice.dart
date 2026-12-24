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
/// Three rules of its own, in the same shape as `permission_notice.dart`'s
/// `PermissionNotice`, with one difference named below:
///
///  * **It draws nothing unless there is something to say.** The ordinary
///    Documents folder draws nothing, and so does a folder the user picked —
///    their own choice is not news to them. Only
///    [DocumentsRootKind.fallback] is.
///  * **It draws nothing when resolution failed.** A throw here is the Android
///    permission case, which `PermissionNotice` already covers on this screen
///    with the right sentence and a button that grants it. Two notices about
///    one folder, one of them wrong, is worse than one.
///  * **It resolves once, in [State.initState]**, never in `build`:
///    `resolveDocumentsRoot` memoises on success, but I/O reached from a build
///    method is CLAUDE.md's first anti-pattern and a widget that is correct
///    only because of a cache somewhere else is one edit from being the
///    twelve-fetches-a-minute shape again (#135/#136).
///
/// The difference: `PermissionNotice` **redraws itself** by listening to
/// `PermissionCenter`, and this does not. There is nothing to listen to — the
/// folder is resolved once per process and the only thing that changes it is
/// the button below, which updates its own state.
class StorageRootNotice extends StatefulWidget {
  const StorageRootNotice({
    super.key,
    this.resolve,
    this.onChanged,
    this.padding = const EdgeInsets.only(top: 14),
  });

  /// How to resolve the folder, instead of calling [resolveDocumentsRoot].
  ///
  /// A function and not a pre-built `Future`, because this widget resolves
  /// **twice** — once at mount and again after the user picks a folder. A
  /// value could only stand in for the first, which would leave a test that
  /// injects a resolution and then taps the button silently exercising the
  /// real resolver: one dependency with two paths to it, which is the shape
  /// that makes a seam a liability instead of a seam.
  ///
  /// It exists at all because one branch is otherwise unreachable. A failed
  /// resolution is deliberately not memoised, so a test cannot pre-warm one
  /// the way it can pre-warm a success: the widget would start its own, real
  /// file I/O would not progress inside `testWidgets`' fake-async zone, and
  /// the future would sit pending for ever. Nothing is drawn for a pending
  /// future either, so the case would pass without the branch it names ever
  /// running — the failure CLAUDE.md's last anti-pattern is about, and which
  /// four tests in this repository have already shipped.
  ///
  /// Optional, with the default reaching a library function, which is **not**
  /// what [ADR 0002](../../docs/adr/0002-dependencies-are-passed-in.md) counts
  /// as injection: its own retrospective says of exactly this shape that "the
  /// defaults behind them were the whole reach". It is an improvement on a
  /// library-level debug hook and no more than that.
  final Future<DocumentsRoot> Function()? resolve;

  /// Called after the user picks a folder, so the host can re-read whatever it
  /// had already resolved. Nothing is moved on disk; see [chooseDocumentsRoot].
  final VoidCallback? onChanged;

  /// Space around the notice, so a host that stacks it does not have to wrap
  /// it.
  ///
  /// Owned by the notice rather than the host because of what happens when
  /// nothing is drawn: this widget returns `SizedBox.shrink()` *inside* the
  /// padding, so a host that wrapped it in its own `Padding` instead would
  /// leave that whitespace behind on every install where the folder is fine —
  /// which is all of them but three.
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
    _root = _resolve();
  }

  Future<DocumentsRoot> _resolve() =>
      (widget.resolve ?? resolveDocumentsRoot)();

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
      action: noticeAction(
        context: context,
        tone: tone,
        label: context.l10n.storageRootChoose,
        // Disabled while a pick is open. `pickFolder` holds an app-wide flag
        // and answers null for a second call, which here would read as a
        // cancel and leave the button looking dead.
        //
        // `guarded` and not a bare `unawaited`: a tap cannot be awaited, so
        // without it a rejection from anything below would arrive in the log
        // as an unlabelled `[uncaught]` with nothing saying which operation it
        // was (#23). It also never rejects, which is what makes the
        // `VoidCallback` honest.
        onPressed: _picking
            ? null
            : () => unawaited(
                guarded('[Paths] setting the folder for the app files', _pick),
              ),
      ),
    );
  }

  /// Takes no [BuildContext]. It uses `State.context`, so the `mounted` checks
  /// below are the ones the analyzer will accept as guarding it - a context
  /// passed in as a parameter is "unrelated" to this State's `mounted` and
  /// `use_build_context_synchronously` says so, which CI treats as fatal.
  Future<void> _pick() async {
    setState(() => _picking = true);
    try {
      // Never rejects, and a null is a cancel, a refusal, a second pick or a
      // page that is gone - deliberately indistinguishable, with the cause of a
      // failure already in the log under this tag. Returning silently is the
      // right shape for all of them.
      final picked = await pickFolder(
        context,
        what: '[Paths] choosing a folder for the app files',
        dialogTitle: context.l10n.storageRootPickTitle,
        place: PickerPlace.storageRoot,
      );
      if (picked == null || picked.isEmpty) return;
      final persisted = await chooseDocumentsRoot(io.Directory(picked));
      if (!mounted) return;

      final next = _resolve();
      // A block and not an arrow. `() => _root = next` returns the assigned
      // value, which is a `Future`, and `setState` asserts its callback
      // returns none - so the arrow form threw out of the tap and left the
      // notice on screen claiming the old folder.
      setState(() {
        _root = next;
      });
      widget.onChanged?.call();

      await _confirm(next, picked, persisted: persisted);
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  /// Says what actually happened, which is not always what was asked for.
  ///
  /// The pick is **stored**, not proven: `chooseDocumentsRoot` writes the path
  /// and the chain then has to create `qUnleashed` inside it, which a
  /// read-only drive, an ACL the picker was happy with, or a share that
  /// dropped in between will refuse. The chain then moves on to the next
  /// candidate, which on a machine already showing this notice is the folder
  /// it was already using.
  ///
  /// So this compares the resolution against the pick instead of announcing
  /// the resolution. Announcing it read "qUnleashed will keep its files in
  /// …\AppData\Roaming\qUnleashed … restart the app to use the new folder
  /// everywhere" — in green, naming a folder the user had not chosen, with the
  /// notice they had just tried to clear still underneath it. The only record
  /// was a line that never alerts, and the reasonable conclusion was that the
  /// app had ignored them.
  Future<void> _confirm(
    Future<DocumentsRoot> resolution,
    String picked, {
    required bool persisted,
  }) async {
    final DocumentsRoot root;
    try {
      root = await resolution;
    } catch (_) {
      // Every candidate failed, the picked one included. Each is in the log
      // already, with its own cause; what is left to say is that the folder
      // the user chose is not in use.
      if (mounted) {
        _say(context.l10n.storageRootPickRefused(picked), good: false);
      }
      return;
    }
    if (!mounted) return;

    // `choiceLost` and not a path comparison. The first version rebuilt
    // `pathJoin([picked, kAppDocumentsFolderName])` and compared strings,
    // which is re-deriving on this side an answer the resolver already has -
    // and it forced the app folder's name to stay publicly exported for one
    // consumer.
    if (root.choiceLost) {
      _say(context.l10n.storageRootPickRefused(picked), good: false);
      return;
    }
    // `persisted` is `persistSetting`'s own answer, which a write can lose
    // without throwing. False means the choice holds for this process and is
    // gone at the next launch, and promising "everywhere" would strand the
    // user's newest keys in a folder the app will have forgotten by morning.
    _say(
      persisted
          ? context.l10n.storageRootChanged(root.directory.path)
          : context.l10n.storageRootChangedForNow(root.directory.path),
      good: persisted,
    );
  }

  /// Named, because every call but one passes false and `_say(x, false)` read
  /// as a flag nobody could name at a glance.
  void _say(String message, {required bool good}) => context.showNotification(
    message,
    type: good ? QNotificationType.good : QNotificationType.error,
    duration: const Duration(seconds: 6),
  );
}
