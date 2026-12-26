import 'package:flutter/widgets.dart';

import '../../services/servers.dart';

/// Hands the server choice to whoever draws it.
///
/// `DiagnosticsScope`'s shape, for the same reasons: the object is built once
/// at the composition root - `_initCore`, which both entry points share - and
/// handed down, rather than reached for through a static
/// ([0002](../../../docs/adr/0002-dependencies-are-passed-in.md)). A scope
/// and not a constructor parameter because the settings screen is reached
/// through the settings page, which builds pages without arguments
/// ([0006](../../../docs/adr/0006-navigation.md)).
///
/// An `InheritedNotifier`, so the Connection screen redraws when the mode
/// moves, whoever moved it.
class ServerScope extends InheritedNotifier<ServerSettings> {
  const ServerScope({super.key, required super.notifier, required super.child});

  /// The server choice, with a dependency on it: the reader redraws when it
  /// moves.
  static ServerSettings of(BuildContext context) {
    return context.dependOnInheritedWidgetOfExactType<ServerScope>()!.notifier!;
  }
}
