import 'dart:async';
import 'dart:ui' show Size;

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:window_manager/window_manager.dart';

import '../services/guarded.dart';
import '../services/logging.dart';
import '../services/prefs_reader.dart';
import '../services/settings/persist.dart';

/// The Linux window's size, and whether it was maximized, kept from one run
/// to the next.
///
/// Linux only. Windows and macOS keep theirs in their runners, which put the
/// window back before it is first shown: `windows/runner/window_placement.h`
/// says why that is the runner's job on Windows, and on macOS Dart starts only
/// as the window goes on screen. Neither applies here. The GTK runner shows
/// the window at Flutter's first frame, so a size set before `runApp` is never
/// seen being set, and window_manager hands GTK the size as it is, with no
/// monitor's scale applied.
///
/// The size and not the place. GNOME leaves placing a window to its window
/// manager, and its own apps never keep the position; under Wayland an app
/// can neither read nor set where its window is.
class LinuxWindowSize with WindowListener {
  LinuxWindowSize({this._settle = const Duration(milliseconds: 500)});

  /// Where it is kept: `1280x720`, `1280x720 maximized`, or `maximized`
  /// alone when no unmaximized size has been seen yet.
  @visibleForTesting
  static const prefsKey = 'linux_window_size';

  /// How long the window has to stay as it is before it is kept. A drag
  /// reports every step of the way, and only where it stops matters.
  final Duration _settle;

  Timer? _pending;

  /// The size the window had when it was last not maximized, which is the
  /// size it comes back to when it is unmaximized; null until it is known.
  Size? _restored;

  /// What is kept now, so that a resize that changed nothing writes nothing.
  String? _kept;

  /// Puts back what the last run kept.
  ///
  /// Before `runApp`, and bounded by the caller: the runner shows the window
  /// at the first frame, so the default size is never on screen, and a call
  /// here that is never answered would keep the window from appearing at all.
  Future<void> restore() async {
    final reader = PrefsReader(await SharedPreferences.getInstance());
    final raw = reader.orNull<String>(prefsKey);
    reader.report('[Window]');
    if (raw == null) return;
    final kept = _parse(raw);
    if (kept == null) {
      LogService.caught('[Window] ignored a kept size it cannot read: "$raw"');
      return;
    }
    _kept = raw;
    await windowManager.ensureInitialized();
    if (kept.size case final size?) {
      await windowManager.setSize(size);
      _restored = size;
    }
    if (kept.maximized) await windowManager.maximize();
  }

  /// Starts keeping the window's size as it changes.
  void install() => windowManager.addListener(this);

  @override
  void onWindowResize() => _keepSoon();

  @override
  void onWindowMaximize() => _keepSoon();

  @override
  void onWindowUnmaximize() => _keepSoon();

  void _keepSoon() {
    _pending?.cancel();
    _pending = Timer(
      _settle,
      () => unawaited(guarded('[Window] keeping the window size', keep)),
    );
  }

  /// Keeps the window's size now, rather than once it has settled.
  ///
  /// The app's shutdown calls it before it ends the process, which would
  /// otherwise take a resize made just before quitting with it.
  Future<void> keep() async {
    _pending?.cancel();
    _pending = null;
    final maximized = await windowManager.isMaximized();
    // A maximized window fills the work area: the size to keep is the one it
    // had before, which unmaximizing gives back.
    if (!maximized) _restored = await windowManager.getSize();
    final value = _format(_restored, maximized: maximized);
    if (value == null || value == _kept) return;
    if (await persistSetting(
      'window size',
      (prefs) => prefs.setString(prefsKey, value),
    )) {
      _kept = value;
    }
  }
}

/// Narrower or shorter than this is a value written by hand, or a window
/// dragged down to little more than its title bar: neither is worth putting
/// back, and the window opens at the runner's default instead. The Windows
/// runner's `kSmallestEdge` is the same number, counted in physical pixels.
const _smallestEdge = 100;

const _maximized = 'maximized';

/// At most four digits an edge, so at most 9999 logical pixels: wider than
/// an 8K screen at 100%, and short of what a corrupted value could ask GTK
/// for.
final _sizePattern = RegExp(r'^(\d{1,4})x(\d{1,4})$');

String? _format(Size? size, {required bool maximized}) {
  final parts = [
    if (size != null) '${size.width.round()}x${size.height.round()}',
    if (maximized) _maximized,
  ];
  return parts.isEmpty ? null : parts.join(' ');
}

({Size? size, bool maximized})? _parse(String raw) {
  final parts = raw.split(' ');
  final maximized = parts.last == _maximized;
  if (maximized) parts.removeLast();
  if (parts.length > 1) return null;
  Size? size;
  if (parts.isNotEmpty) {
    final match = _sizePattern.firstMatch(parts.single);
    if (match == null) return null;
    final width = int.parse(match[1]!);
    final height = int.parse(match[2]!);
    if (width < _smallestEdge || height < _smallestEdge) return null;
    size = Size(width.toDouble(), height.toDouble());
  }
  return (size: size, maximized: maximized);
}
