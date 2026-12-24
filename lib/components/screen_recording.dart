import 'package:flutter/widgets.dart';

/// Whether the screen is being recorded, for the few widgets that a mask alone
/// cannot keep out of a recording. ADR 0013 §6.4.
///
/// Masks are rectangles painted over a frame where the layout says a widget
/// is, and a recording also holds where the screen was touched. So two things
/// have to change while one is made: a list may not be drawn anywhere but
/// where it is laid out (`AppScrollBehavior`), and a digit may not be typed by
/// touching a place on the screen that stands for it (`HexPad`, `HexKeypad`).
///
/// Mounted once, by `QUnleashedApp` above the Navigator, from
/// `DiagnosticsSettings.shareReplay`.
class ScreenRecording extends InheritedWidget {
  const ScreenRecording({super.key, required this.on, required super.child});

  final bool on;

  /// False where nothing mounted one, which is a widget pumped on its own.
  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ScreenRecording>()?.on ??
      false;

  @override
  bool updateShouldNotify(ScreenRecording oldWidget) => on != oldWidget.on;
}
