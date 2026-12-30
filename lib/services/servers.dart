library;

import 'package:flutter/foundation.dart' show visibleForTesting;

import 'logging.dart';
import 'prefs_reader.dart';
import 'settings/persist.dart';
import 'settings/store.dart';

final class ServerEntry {
  const ServerEntry(this.service, this.hosts);

  final String service;

  /// Original first, mirror second.
  final List<String> hosts;
}

const List<ServerEntry> kServerEntries = <ServerEntry>[
  ServerEntry('catalog', <String>[
    'catalog.flipperzero.one',
    'catalog.flipperzero.aperturefox.ru',
  ]),
  ServerEntry('ofw', <String>[
    'update.flipperzero.one',
    'update.flipperzero.aperturefox.ru',
  ]),
  ServerEntry('unleashed-index', <String>[
    'up.unleashedflip.com',
    'up.unlshd.aperturefox.ru',
  ]),
  ServerEntry('unleashed-files', <String>[
    'unleashedflip.com',
    'unlshd.aperturefox.ru',
  ]),
];

final class ServerSettings extends PrefsBackedSettings {
  static const String _mirrorsKey = 'servers.mirrors';

  bool _useMirrors = true;

  bool get useMirrors => _useMirrors;

  @override
  void readFrom(PrefsReader reader) {
    final useMirrors = reader.or(_mirrorsKey, true);
    reader.report('[Servers]');
    if (chosen) return;
    _useMirrors = useMirrors;
  }

  @override
  void onLoadFailed(Object error, StackTrace stack) {
    LogService.warn(
      '[Servers] load failed, using mirrors by default: '
      '${LogService.describe(error, stack)}',
    );
  }

  @override
  void resetFields() {
    _useMirrors = true;
  }

  Future<void> setUseMirrors(bool value) async {
    if (value == _useMirrors) return;
    _useMirrors = value;
    markChosen();
    notifyListeners();
    await persistSetting(
      'mirror servers',
      (prefs) => prefs.setBool(_mirrorsKey, value),
    );
  }

  @visibleForTesting
  void debugSetUseMirrors(bool value) => _useMirrors = value;

  @visibleForTesting
  void debugMarkChosen() => markChosen();
}

final class ServerRouter {
  ServerRouter({
    required this.settings,
    List<ServerEntry>? entries,
    DateTime Function()? now,
  }) : _entries = <String, ServerEntry>{
         for (final entry in entries ?? kServerEntries)
           entry.hosts.first: entry,
       },
       _now = now ?? DateTime.now;

  static const Duration mirrorDuration = Duration(minutes: 10);

  final ServerSettings settings;
  final Map<String, ServerEntry> _entries;
  final DateTime Function() _now;
  final Map<String, DateTime> _mirrorUntil = <String, DateTime>{};

  /// The mirror for [host], or null when mirrors are off or [host] has none.
  String? mirrorFor(String host) {
    if (!settings.useMirrors) return null;
    final entry = _entries[host];
    if (entry == null || entry.hosts.length < 2) return null;
    return entry.hosts[1];
  }

  bool prefersMirror(String host) {
    if (!settings.useMirrors) return false;
    final until = _mirrorUntil[host];
    if (until == null) return false;
    if (_now().isBefore(until)) return true;
    _mirrorUntil.remove(host);
    return false;
  }

  void rememberMirror(String host) {
    if (_entries.containsKey(host)) {
      _mirrorUntil[host] = _now().add(mirrorDuration);
    }
  }

  void forgetMirror(String host) => _mirrorUntil.remove(host);
}
