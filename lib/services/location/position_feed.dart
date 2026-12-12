import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/widgets.dart';
import 'package:geolocator/geolocator.dart';

import '../guarded.dart';
import '../logging.dart';

/// What one listener needs from the position stream.
class PositionDemand {
  const PositionDemand({required this.interval, this.background = false});

  /// How often a fix is wanted. Android is asked for it; Apple and desktop
  /// report movement and ignore it.
  final Duration interval;

  /// Whether fixes must keep coming while the app is in the background.
  ///
  /// Only iOS is asked, and shows its background-location indicator while it
  /// is: without it, updates stop when the app leaves the screen. On Android
  /// it decides whether a quiet stream counts as stopped while the app is in
  /// the background - see [PositionFeed].
  final bool background;

  @override
  bool operator ==(Object other) =>
      other is PositionDemand &&
      other.interval == interval &&
      other.background == background;

  @override
  int get hashCode => Object.hash(interval, background);

  @override
  String toString() =>
      'PositionDemand(${interval.inMilliseconds} ms'
      '${background ? ', background' : ''})';
}

/// The app's one subscription to the platform's position stream, shared by
/// every listener, and reopened on Android when it falls silent.
///
/// One owner because geolocator's own sharing cannot be steered. It hands
/// every caller of `getPositionStream` the stream the first caller opened, with
/// that caller's settings, until the last one cancels: the map's five-metre
/// filter left the Flipper's feed with nothing while the phone stood still, and
/// a listener that cancelled and listened again to restart got the same
/// stream back while anyone else still held it. Here the settings are the most
/// demanding of everyone listening, and a reopen reaches the platform.
///
/// Reopened because Android stops the updates when the app's window closes
/// and says nothing: geolocator_android stops them on Activity detach, the
/// engine outlives the Activity, and the Dart stream gets no event, no error
/// and no done. A new listen starts them again without an Activity. Silence
/// counts as a stop only while the app is on screen or a listener wants
/// background fixes ([PositionDemand.background]); otherwise Android holds
/// updates back on purpose, and the stream is reopened, without a word, when
/// the app comes back. Only where [reopensWhenSilent]. #649.
///
/// Nothing else in `lib/` may open a position stream, or the platform's
/// sharing is back in charge: `position_feed_test.dart` holds that.
///
/// [install] it to hear when the app comes back. Until then it takes the app
/// to be on screen.
class PositionFeed with WidgetsBindingObserver {
  PositionFeed({
    Stream<Position> Function(PositionDemand demand)? open,
    bool? reopensWhenSilent,
  }) : _open = open ?? _openPlatform,
       reopensWhenSilent = reopensWhenSilent ?? Platform.isAndroid;

  /// Whether the stream reports at a fixed rate while it is healthy, so that
  /// no fix for [silenceLimit] means it has stopped. True on Android only.
  final bool reopensWhenSilent;

  final Stream<Position> Function(PositionDemand demand) _open;

  final List<_Listener> _listeners = [];
  StreamSubscription<Position>? _platform;
  PositionDemand? _openWith;
  Timer? _silence;

  bool _installed = false;
  bool _onScreen = true;

  /// A silence that did not count came while the app was away. The stream
  /// is reopened when it comes back, unless a fix has come since.
  bool _overdue = false;

  /// Every reopen runs here, one after the other: a close awaits the
  /// platform's cancel, and a second reopen begun in that wait would open the
  /// stream twice.
  Future<void> _queue = Future<void>.value();

  static const Duration _minSilence = Duration(seconds: 5);

  /// How long a stream asked for [interval] may go without a fix before it
  /// counts as stopped: five intervals, and never under five seconds.
  static Duration silenceLimit(Duration interval) {
    final five = interval * 5;
    return five > _minSilence ? five : _minSilence;
  }

  /// Fixes for one listener, for as long as it listens.
  ///
  /// The returned stream's `cancel()` completes once the platform stream has
  /// been closed, reopened for what is left, or left as it was. The last
  /// listener's closes it at once, as cancelling the platform stream directly
  /// did: a page that goes away lets go of it before anything else runs.
  Stream<Position> watch(PositionDemand demand) {
    late final _Listener listener;
    final controller = StreamController<Position>(
      onListen: () {
        _listeners.add(listener);
        _follow();
      },
      onCancel: () {
        _listeners.remove(listener);
        return _listeners.isEmpty ? _close() : _follow();
      },
    );
    listener = _Listener(demand, controller);
    return controller.stream;
  }

  PositionDemand? get _demand {
    if (_listeners.isEmpty) return null;
    return PositionDemand(
      interval: _listeners
          .map((l) => l.demand.interval)
          .reduce((a, b) => a < b ? a : b),
      background: _listeners.any((l) => l.demand.background),
    );
  }

  /// Opens, reopens or closes the platform stream to match who is listening.
  Future<void> _follow() => _enqueue('[Location] follow listeners', () async {
    if (_demand != _openWith) await _reopen();
  });

  /// Closes the platform stream and opens it for whoever is listening once
  /// the close is done - read then, not before: the last listener may have
  /// gone while it ran, and closed the stream itself.
  Future<void> _reopen() async {
    await _close();
    final demand = _demand;
    if (demand != null) _start(demand);
  }

  /// Starts hearing when the app leaves the screen and comes back.
  ///
  /// Called from `bootstrapAmbientServices`, as `PermissionCenter.install`
  /// is, for its reason: a bare unit test has no `WidgetsBinding`.
  void install() {
    if (_installed) return;
    _installed = true;
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _onScreen =
        state == AppLifecycleState.resumed ||
        state == AppLifecycleState.inactive;
    if (!_onScreen || !_overdue) return;
    _enqueue('[Location] reopen a stream that went quiet while away', () async {
      if (_overdue) await _reopen();
    });
  }

  Future<void> _enqueue(String what, Future<void> Function() task) =>
      _queue = _queue.then((_) => guarded(what, task));

  void _start(PositionDemand demand) {
    _platform = _open(demand)
        .listen(_onPosition, onError: _onError, onDone: _onDone);
    // After the listen, so an open that throws leaves nothing marked open,
    // and the next change in who is listening tries again.
    _openWith = demand;
  }

  Future<void> _close() async {
    _overdue = false;
    await _detach()?.cancel();
  }

  /// Forgets the platform stream, and hands back its subscription.
  StreamSubscription<Position>? _detach() {
    _silence?.cancel();
    _silence = null;
    final platform = _platform;
    _platform = null;
    _openWith = null;
    return platform;
  }

  void _onPosition(Position position) {
    _overdue = false;
    final demand = _openWith;
    // Armed by a fix rather than by the open: a cold start can take far longer
    // than the limit to find the first one. And so a reopen that brings
    // nothing back is not reopened again until a fix has come.
    if (reopensWhenSilent && demand != null) {
      _silence?.cancel();
      _silence = Timer(silenceLimit(demand.interval), _onSilent);
    }
    for (final l in List.of(_listeners)) {
      l.controller.add(position);
    }
  }

  void _onError(Object error, StackTrace stack) {
    for (final l in List.of(_listeners)) {
      l.controller.addError(error, stack);
    }
  }

  /// Geolocator's stream does not end by itself. If it does, the next change
  /// in who is listening opens a new one.
  void _onDone() {
    LogService.caught('[Location] the position stream ended');
    _detach();
  }

  void _onSilent() {
    _silence = null;
    final demand = _openWith;
    if (demand == null) return;
    if (!_onScreen && !demand.background) {
      _overdue = true;
      return;
    }
    _enqueue('[Location] reopen a silent stream', () async {
      final demand = _openWith;
      if (demand == null) return;
      LogService.caught(
        '[Location] no fix for ${silenceLimit(demand.interval).inSeconds} s, '
        'reopening the position stream',
      );
      await _reopen();
    });
  }

  static Stream<Position> _openPlatform(PositionDemand demand) =>
      Geolocator.getPositionStream(locationSettings: _settingsFor(demand));

  /// The platform settings for [demand]. No platform is given a distance
  /// filter: a listener that wants one applies it itself.
  static LocationSettings _settingsFor(PositionDemand demand) {
    const accuracy = LocationAccuracy.high;
    if (Platform.isAndroid) {
      return AndroidSettings(
        accuracy: accuracy,
        intervalDuration: demand.interval,
      );
    }
    if (Platform.isIOS || Platform.isMacOS) {
      return AppleSettings(
        accuracy: accuracy,
        allowBackgroundLocationUpdates: demand.background,
        showBackgroundLocationIndicator: demand.background,
      );
    }
    return const LocationSettings(accuracy: accuracy);
  }
}

class _Listener {
  _Listener(this.demand, this.controller);

  final PositionDemand demand;
  final StreamController<Position> controller;
}
