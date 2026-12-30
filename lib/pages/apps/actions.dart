import 'dart:async';

import 'package:flipperlib/flipperlib.dart';
import 'package:flutter/material.dart';

import '../../services/localization/l10n.dart';
import '../../components/dialogs/action.dart';
import '../../components/dialogs/confirm.dart';
import '../../components/navigation.dart';
import '../../components/notification.dart';
import '../../services/logging.dart';
import '../../theme/theme.dart';
import 'data/install_engine.dart';
import 'data/models/card.dart';
import 'data/models/category.dart';

/// The apps a launch has been asked for and not yet finished answering.
///
/// [start] awaits `appStart` with a 15-second timeout while the page stays
/// fully interactive, so a second tap in that window started the app again and
/// pushed a second remote control - and `RemoteSession`'s constructor starts
/// the screen stream, so that is two concurrent screen streams on one Flipper.
///
/// Keyed on the app, like the archive controller's own launch guard and for the
/// same reason: tapping Run on a *different* app is a thing a user does, and
/// the right answer to it is the busy dialog below, which offers to open the
/// remote control - not a dead button. Unkeyed, as the first draft had it, Run
/// was silently inert on three pages for up to fifteen seconds.
///
/// A file-level variable rather than a field, because the callers are several
/// pages - the apps pages and Flibler's project - and the gesture is as wrong
/// across two of them as it is twice on one. The engine cannot hold it either:
/// its per-alias `_actions` map serialises installs and deletes, but
/// `launchPath` goes straight to the client without touching it. #244.
final Set<String> _handingOverScreen = {};

/// Runs [start] and hands the screen over to the remote control, which is where
/// a launched app shows up - unless the page that asked was closed meanwhile. A
/// Flipper that is busy gets the dedicated dialog instead of a raw error, and
/// that or a failure is said either way, being the only word that the app did
/// not start.
///
/// [target] is what is being launched - an alias or a path - and a second call
/// naming the same one while the first is still out does nothing.
Future<void> launchApp(
  BuildContext context,
  Future<void> Function() start, {
  required String target,
}) async {
  // Taken before the wait, and nothing after it looks anything up from
  // [context]: what was tapped can be replaced while the Flipper answers or
  // while the busy dialog is up - a reconnect reloads the catalog's cards, and
  // the screen turning between tall and wide recreates every tab page - and a
  // lookup from it then throws, or `mounted` says no and the answer is
  // dropped. The navigator is the app's only one, the root, which is where
  // [context] would have found it; `Navigator.of` answers a navigator's own
  // context with itself, and its overlay is the root one. Before the key, too,
  // which nothing would release if a lookup threw. QUNLEASHED-2K, #866.
  final navigator = Navigator.of(context);
  // The page that asked: a press reaches nothing under the page on top, and
  // the app manager's and installer's Open buttons are in a dialog that closes
  // itself first. Not `ModalRoute.of`, which would rebuild whatever [context]
  // belongs to - for most callers their whole page - each time it stopped or
  // started being the route on top, for the rest of its life. A press while
  // another page slides in over it takes that one instead, which only matters
  // if that one is closed before the Flipper answers: then no remote control
  // opens.
  final page = topRoute(navigator);
  if (!_handingOverScreen.add(target)) {
    // Not silence: a tap that does nothing is otherwise impossible to tell
    // from a tap that was never delivered, in a bug report or in a log.
    LogService.caught('[Apps] launch $target ignored, one already in flight');
    return;
  }
  try {
    await start();
    // Only the app being torn down unmounts the root navigator. Checked because
    // that is what tells the analyzer `navigator.context` is safe past a wait.
    if (!navigator.mounted) return;
    // Only while the page that asked is still open, which its cards being
    // replaced does not change. Closing it is going somewhere else, and the
    // remote control pushed over that is not what was asked for. For a page
    // inside a tab the route is the shell's, which never closes.
    if (page.isActive) {
      unawaited(openRoute(navigator.context, AppRoute.remoteControl));
    }
  } catch (e) {
    if (!navigator.mounted) return;
    if (e is FlipperRpcAppSystemLockedException) {
      await showDialog<void>(
        context: navigator.context,
        barrierColor: navigator.context.appColors.dialogBarrier,
        builder: (_) => FlipperActionDialog(
          imageAssetPath: kFlipperBusyAssetPath,
          title: kFlipperBusyTitle,
          text: kFlipperBusyMessage,
          actionText: kFlipperBusyAction,
          onAction: () {
            navigator.pop();
            openRoute(navigator.context, AppRoute.remoteControl);
          },
        ),
      );
      return;
    }
    QNotification.showOn(
      navigator.overlay!,
      message: navigator.context.l10n.appOpenFailed('$e'),
      type: QNotificationType.error,
    );
  } finally {
    // Cleared even when the page has gone, so a launch started from a page the
    // user left cannot wedge the next one. Where the remote control is pushed,
    // the push is deliberately not awaited, so by here it is on its way over
    // the page that asked. On the busy path the key is held until the dialog
    // closes.
    _handingOverScreen.remove(target);
  }
}

Future<void> confirmDeleteApp(
  BuildContext context, {
  required InstallEngine engine,
  required AppCard app,
  AppCategory? category,
}) async {
  final ok = await QConfirmDialog.show(
    context,
    title: context.l10n.appDeleteTitle,
    message: context.l10n.appDeleteMessage(app.name),
    confirmLabel: context.l10n.commonDelete,
  );
  if (ok) await engine.uninstall(app, category: category);
}
