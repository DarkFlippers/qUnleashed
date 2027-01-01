import 'package:flutter/widgets.dart';

import '../../services/servers.dart';

class ServerScope extends InheritedNotifier<ServerSettings> {
  const ServerScope({super.key, required super.notifier, required super.child});

  static ServerSettings of(BuildContext context) {
    return context.dependOnInheritedWidgetOfExactType<ServerScope>()!.notifier!;
  }
}
