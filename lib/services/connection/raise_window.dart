import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:window_manager/window_manager.dart';

/// Brings the app's window forward after a click on one of its notifications,
/// out of being minimised too. Null where the system does that itself.
///
/// Linux has its own way, in `linux/runner/window_raise.cc`: the plugin's
/// `focus` does not pass on the token the click came with, and GNOME leaves the
/// window where it is without one. #870.
Future<void> Function()? get raiseWindow => switch (defaultTargetPlatform) {
  TargetPlatform.windows => windowManager.focus,
  TargetPlatform.linux => () => const MethodChannel(
    'qunleashed/window',
  ).invokeMethod<void>('raise'),
  _ => null,
};
