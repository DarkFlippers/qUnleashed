import 'dart:async';

import 'package:flipperlib/flipperlib.dart';
import 'package:flutter/foundation.dart';

/// What the app can be doing with the Flipper that closing it would cut
/// short: a write left half done, or minutes of work lost. Named for the
/// user, who is asked before the app's own update closes the app.
///
/// Not every request. A listing, a refresh, or the archive's sync - which
/// only reads from the Flipper, and skips what it already has when it runs
/// again - ends with the app and costs nothing.
enum FlipperWork {
  /// Files sent to or from the Flipper: the file manager's transfers, a key
  /// the archive restores, saves or duplicates, a project Flibler sends, a
  /// recovered seed's capture saved.
  fileTransfer,

  /// A firmware update, from its start until the Flipper begins installing
  /// it - over USB, until it is back; a DFU recovery, until the
  /// flash is done.
  firmwareUpdate,

  /// Apps installed, updated, removed or restored, the whole queue of them.
  appInstall,

  /// Keys recovered from what the Flipper captured - MIFARE, Ultralight C, a
  /// SubGHz seed - which takes minutes, and for MIFARE and Ultralight C the
  /// save that ends it.
  keyRecovery,
}

/// Which [FlipperWork] is running, for the app's own update to ask about
/// before it closes the app. `LinkService` reads it too, before it calls off a
/// Bluetooth reconnect for a cable (`_yieldToCable`) and before it offers one
/// (`usbOffer`).
///
/// One per [FlipperClient] ([FlipperClientActivity.activity]), so the work is
/// counted where it starts without a new parameter on every class that
/// starts it: each holds the client already; `AppsBackend.instance` and
/// `FliblerProjectController` are singletons, built where no caller could
/// hand them anything; and `FirmwareInstaller.install` is static, called
/// from a widget a new parameter would have to be threaded through. The app
/// has one client for its whole life, so its activity is the app's.
///
/// Notifies when a run starts or ends.
class FlipperActivity extends ChangeNotifier {
  /// One entry per run, so two of a kind stay named until both have ended.
  final List<FlipperWork> _running = [];

  /// What is running now, in [FlipperWork]'s order, each once however many
  /// of it are.
  List<FlipperWork> get running => [
    for (final work in FlipperWork.values)
      if (_running.contains(work)) work,
  ];

  /// Runs [body] as [work]: counted from now until it ends, however it ends.
  Future<T> run<T>(FlipperWork work, Future<T> Function() body) async {
    _running.add(work);
    _changed();
    try {
      return await body();
    } finally {
      _running.remove(work);
      _changed();
    }
  }

  /// In a microtask, because work may start while a page is being built, when
  /// a widget that listens could not rebuild.
  void _changed() => scheduleMicrotask(notifyListeners);
}

final _activities = Expando<FlipperActivity>('FlipperActivity');

extension FlipperClientActivity on FlipperClient {
  /// What is running on this client that closing the app would cut short.
  FlipperActivity get activity => _activities[this] ??= FlipperActivity();
}
