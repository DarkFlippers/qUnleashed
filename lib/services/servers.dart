/// The download servers, in one file: what the app fetches from, which
/// hosts mirror it, which set of them a session uses, and what it has
/// learned about each service so far.
///
/// [kServerEntries] is the registry - one [ServerEntry] per service, each
/// holding every host that serves it, the original first. Every fetch in
/// the app goes through `AppHttp`, and `AppHttp` asks the [ServerRouter]
/// installed here which of a service's hosts to try, so a mirror is a line
/// in this file rather than a change at a call site. Hosts not listed here
/// - the GitHub API, the infrared server, map tiles - are their own only
/// candidate and pass through untouched.
///
/// [ServerSettings] is the user's choice of which set to use, drawn on the
/// Connection settings screen; [ServerRouter] goes by it per request.
library;

import 'dart:convert';

import 'package:flutter/foundation.dart' show visibleForTesting;

import 'logging.dart';
import 'prefs_reader.dart';
import 'settings/persist.dart';
import 'settings/store.dart';

/// Which set of servers a session downloads from, chosen on the Connection
/// settings screen.
enum ServerMode {
  /// Race every host of a service on its first request, and use the first
  /// to answer for the rest of the session.
  ///
  /// The one setting that sees a VPN: a tunnel changes which host is the
  /// faster one with no signal that could say so, and only a race can tell.
  auto,

  /// The original hosts only. A mirror is never reached for, even when the
  /// original does not answer.
  origin,

  /// The mirrors only. The originals are never reached for.
  aperturefox,

  /// A host set the user typed per service, on the same screen. A service
  /// with nothing typed falls back to the registry's hosts.
  custom,
}

/// One service the app downloads from, and every host that serves it.
final class ServerEntry {
  const ServerEntry(this.service, this.hosts);

  /// Which service this is, for the settings screen that offers the choice.
  /// A key, not a sentence: the screen translates it.
  final String service;

  /// Every host that serves it, **the original first**, mirrors after.
  ///
  /// A mirror serves the same content by a different path - a host for
  /// networks the original is slow or unreachable from - so a mirror
  /// answering is not a different answer, and [ServerRouter] treats any
  /// status as a reach.
  final List<String> hosts;
}

/// The registry: every server the app downloads from, one entry per service.
///
/// The four mirrored pairs are verified live and byte-identical at their
/// endpoints. The rest of what the app fetches (GitHub releases and the ATP
/// index, the infrared library, the remote build server, map tiles) has no
/// mirror and is deliberately not here: [ServerRouter] passes an unlisted
/// host through as its own only candidate.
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

/// The user's choice of which servers to use, stored under `servers.mode`
/// and the custom host map under `servers.custom`.
///
/// Constructed and loaded in `_initCore`, which both entry points share, so
/// the headless widget isolate routes exactly as the app does. The
/// [ServerRouter] installed there reads this object per request; the
/// Connection screen moves it through [setMode] and [setCustomHosts].
final class ServerSettings extends PrefsBackedSettings {
  static const String _modeKey = 'servers.mode';
  static const String _customKey = 'servers.custom';

  ServerMode _mode = ServerMode.auto;
  Map<String, List<String>> _custom = const <String, List<String>>{};

  /// Which set of servers requests go to. [ServerMode.auto] until read or
  /// moved, which is also what a store that will not open leaves.
  ServerMode get mode => _mode;

  /// The hosts typed for [service] under [ServerMode.custom], or null when
  /// there are none - which sends that service to the registry's hosts.
  List<String>? customHostsFor(String service) => _custom[service];

  @override
  void readFrom(PrefsReader reader) {
    final storedMode = reader.orNull<String>(_modeKey);
    final mode = storedMode == null
        ? ServerMode.auto
        : ServerMode.values.firstWhere(
            (m) => m.name == storedMode,
            orElse: () => ServerMode.auto,
          );
    final custom = _decodeCustom(reader.orNull<String>(_customKey));
    reader.report('[Servers]');

    // An answer that beat the read keeps, the shape
    // `DiagnosticsSettings.readFrom` gives: the screen can be reached before
    // the read lands, and a store that would not open at launch leaves the
    // read free to be tried again.
    if (chosen) return;
    _mode = mode;
    _custom = custom;
  }

  /// ADR 0005's tolerant decode, for the custom host map: one bad service
  /// is skipped, not the whole setting lost, and a stored value that is not
  /// a map at all is no custom set.
  static Map<String, List<String>> _decodeCustom(String? stored) {
    if (stored == null || stored.isEmpty) {
      return const <String, List<String>>{};
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(stored);
    } on FormatException {
      return const <String, List<String>>{};
    }
    if (decoded is! Map) return const <String, List<String>>{};
    final out = <String, List<String>>{};
    for (final entry in decoded.entries) {
      final service = entry.key;
      final hosts = entry.value;
      if (service is! String || hosts is! List) continue;
      final typed = <String>[
        for (final host in hosts)
          if (host is String && host.trim().isNotEmpty) host.trim(),
      ];
      if (typed.isNotEmpty) out[service] = typed;
    }
    return out;
  }

  @override
  void onLoadFailed(Object error, StackTrace stack) {
    LogService.warn(
      '[Servers] load failed, racing by default: '
      '${LogService.describe(error, stack)}',
    );
  }

  @override
  void resetFields() {
    _mode = ServerMode.auto;
    _custom = const <String, List<String>>{};
  }

  /// Moves [mode] on screen and on disk, in that order - the shape
  /// `DiagnosticsSettings.setShareLogs` gives. The router reads [mode] per
  /// request, so a request already out is not recalled; the next one goes
  /// where the new choice points.
  Future<void> setMode(ServerMode mode) async {
    if (mode == _mode) return;
    _mode = mode;
    markChosen();
    notifyListeners();
    await persistSetting(
      'server mode',
      (prefs) => prefs.setString(_modeKey, mode.name),
    );
  }

  /// Replaces [service]'s custom host list with [hosts] and persists the
  /// whole map. Empty [hosts] removes the service from the custom set,
  /// which sends it back to the registry's hosts.
  Future<void> setCustomHosts(String service, List<String> hosts) async {
    final typed = <String>[
      for (final host in hosts)
        if (host.trim().isNotEmpty) host.trim(),
    ];
    final next = <String, List<String>>{..._custom};
    if (typed.isEmpty) {
      next.remove(service);
    } else {
      next[service] = typed;
    }
    _custom = next;
    markChosen();
    notifyListeners();
    await persistSetting(
      'custom servers',
      (prefs) => prefs.setString(_customKey, jsonEncode(next)),
    );
  }

  /// Sets [mode] without reading, writing or notifying, for a test that
  /// wants a router over a chosen mode and no preferences backend.
  @visibleForTesting
  void debugSetMode(ServerMode mode) => _mode = mode;

  /// A test that wants a chosen answer beating a read that lands after it,
  /// the way a tap on the screen would.
  @visibleForTesting
  void debugMarkChosen() => markChosen();

  /// Sets the custom host map without reading, writing or notifying.
  @visibleForTesting
  void debugSetCustomHosts(Map<String, List<String>> hosts) =>
      _custom = Map.of(hosts);
}

/// Which host a session sends a service's requests to, and what it has
/// learned about that service so far.
///
/// Three layers, cheapest first:
///
/// 1. **Failover.** A host that does not answer - a connection refused, a TLS
///    handshake that fails, a timeout - is a network failure, not content, so
///    the next host for that service is tried. A host that *answers*, at any
///    status, is reachable: its answer is accepted as-is and remembered, and
///    no other host is tried for it. A 400 or a 500 is the server talking, not
///    the server missing - the servers are the same content by a different
///    path, so a status is never a reason to switch.
/// 2. **The race.** Under [ServerMode.auto] - the setting that sees a VPN,
///    since a tunnel changes which host is the faster one with no signal that
///    could say so - the first request for a service goes to every host at
///    once and the first to answer wins; the losers are aborted. Every later
///    request goes straight to the winner. The other modes name one host per
///    service and never race.
/// 3. **Pass-through.** A host this file does not list - the GitHub API, the
///    infrared library, the build server, map tiles - has one candidate and is
///    fetched untouched.
///
/// Installed once in `_initCore`, which both entry points share, so the
/// headless widget isolate routes exactly as the app does. With nothing
/// installed, `AppHttp` passes through, which is what every existing test gets.
final class ServerRouter {
  /// [entries] defaults to the registry; a test passes its own to point a
  /// service at loopback servers instead of real hosts.
  ServerRouter({required this.settings, List<ServerEntry>? entries})
    : _entries = <String, ServerEntry>{
        for (final entry in entries ?? kServerEntries) entry.hosts.first: entry,
      };

  /// Which set of servers to try, read per request: the Connection screen
  /// can move it mid-session, and a request already out is not recalled.
  final ServerSettings settings;

  /// Original host -> the entry it heads.
  final Map<String, ServerEntry> _entries;

  /// Original host -> the host that answered for it this session.
  final Map<String, String> _winners = <String, String>{};

  /// Whether [host]'s first request should race every candidate.
  ///
  /// Only [ServerMode.auto] races, and only until one has answered: a
  /// service whose first request has settled goes straight to the host it
  /// heard from, and the other modes have one set to choose from anyway -
  /// origin and aperturefox name one host each, custom names what the user
  /// typed.
  bool races(String host) =>
      settings.mode == ServerMode.auto && !hasWinner(host);

  /// The hosts to try for [host], in order.
  ///
  /// What the setting says decides: [ServerMode.auto] offers the registry's
  /// hosts - the winner this session already heard from first, so it is not
  /// re-litigated per request; [ServerMode.origin] and [ServerMode.aperturefox]
  /// offer the one side they name; [ServerMode.custom] offers what the user
  /// typed for that service, or the registry's hosts when nothing was typed.
  /// A host this file does not know is its own only candidate whatever the
  /// setting says.
  List<String> candidatesFor(String host) {
    final entry = _entries[host];
    if (entry == null) return <String>[host];
    switch (settings.mode) {
      case ServerMode.auto:
        final winner = _winners[host];
        if (winner == null) return entry.hosts;
        return <String>[winner, ...entry.hosts.where((h) => h != winner)];
      case ServerMode.origin:
        return <String>[entry.hosts.first];
      case ServerMode.aperturefox:
        return <String>[entry.hosts.last];
      case ServerMode.custom:
        return settings.customHostsFor(entry.service) ?? entry.hosts;
    }
  }

  /// Whether [host] already has a remembered winner, so its first request has
  /// settled and a race would be redundant.
  bool hasWinner(String host) => _winners.containsKey(host);

  /// Remembers [winner] as the host that answered for [host] this session.
  ///
  /// Only hosts the registry knows are remembered; an unlisted host has
  /// nothing to choose between.
  void remember(String host, String winner) {
    if (_entries.containsKey(host)) _winners[host] = winner;
  }
}
