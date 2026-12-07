import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../theme.dart';
import 'settings.dart';

/// Whether [date] is in the holiday season: December 1 to January 14, both
/// included, in the device's own time.
///
/// January 14 so the Orthodox Christmas and the old New Year are inside it as
/// well as the Western ones. The Theme screen says "the winter holidays"
/// rather than these dates, so moving them needs no translation to follow.
bool isSnowSeason(DateTime date) =>
    date.month == DateTime.december ||
    (date.month == DateTime.january && date.day <= 14);

/// Snow falling over [child] in the holiday season, unless the user turned it
/// off or the system asks for less motion.
///
/// Meant for `MaterialApp.builder`, around the Navigator, so it falls over
/// every route - dialogs and sheets included - and never takes a touch: the
/// layer is an [IgnorePointer].
///
/// **[child] keeps its place in the tree whether or not snow is falling.** It
/// is always the first child of the same [Stack], and the snow is added after
/// it. Returning [child] bare when there is no snow would move it to another
/// parent at every flip of the switch, and a widget moved without a
/// `GlobalKey` gets a new `State`. The Navigator itself has one and would come
/// through, but `MaterialApp` hands `builder` the `FocusScope` around it, which
/// does not - and nothing here should depend on that being all there is.
///
/// The date is read again each time the app comes back to the screen, so an
/// app left open over December 1 starts to snow the next time it is opened.
class Snowfall extends StatefulWidget {
  const Snowfall({
    super.key,
    required this.settings,
    required this.child,
    this.now = DateTime.now,
  });

  final SnowSettings settings;
  final Widget child;

  /// The clock the season is read from, for a test that needs a date.
  final DateTime Function() now;

  /// The snow layer, for a test to find.
  @visibleForTesting
  static const Key layerKey = ValueKey('snowfall-layer');

  @override
  State<Snowfall> createState() => _SnowfallState();
}

class _SnowfallState extends State<Snowfall> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // A rebuild is what reads the date again.
    if (state == AppLifecycleState.resumed) setState(() {});
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.settings,
    builder: (context, _) {
      final falling =
          widget.settings.enabled &&
          !MediaQuery.disableAnimationsOf(context) &&
          isSnowSeason(widget.now());
      return Stack(
        alignment: Alignment.topLeft,
        fit: StackFit.passthrough,
        children: [
          widget.child,
          if (falling)
            Positioned.fill(
              child: IgnorePointer(
                child: RepaintBoundary(
                  child: _SnowLayer(
                    key: Snowfall.layerKey,
                    color: context.appColors.isDark ? _onDark : _onLight,
                  ),
                ),
              ),
            ),
        ],
      );
    },
  );

  static const Color _onDark = Color(0xD9FFFFFF);

  /// White is invisible on the light theme's near-white background.
  static const Color _onLight = Color(0xCC8FA6C4);
}

/// The flakes, and the timer that moves them.
///
/// Mounted only while snow falls, so the timer exists only then - and stopped
/// while the app is off the screen. Off the screen is not the process ending:
/// the connection service keeps this isolate alive in the background on
/// Android, and a minimised desktop window keeps running for as long as it
/// stays minimised.
///
/// **Stopped here, from the lifecycle callback, and not by [Snowfall] taking
/// the layer down.** A hidden app draws no frames, so a rebuild asked for
/// then does not happen until the app is back: the layer would outlive the
/// screen, and its timer would tick thirty times a second for as long as the
/// app stayed hidden.
class _SnowLayer extends StatefulWidget {
  const _SnowLayer({super.key, required this.color});

  final Color color;

  @override
  State<_SnowLayer> createState() => _SnowLayerState();
}

class _SnowLayerState extends State<_SnowLayer> with WidgetsBindingObserver {
  /// Thirty frames a second, from a timer rather than a `Ticker`.
  ///
  /// A ticker asks for a frame at the display's own rate - 120 a second on
  /// many phones - and a frame is a full composite of the screen whether or
  /// not anything under the snow changed. For flakes that move one or two
  /// pixels a frame, a quarter of the frames looks the same.
  static const Duration _frame = Duration(milliseconds: 33);

  final List<_Flake> _flakes = _Flake.scatter(math.Random());

  /// How long the snow has been falling. The painter repaints on it.
  final ValueNotifier<Duration> _elapsed = ValueNotifier(Duration.zero);

  Timer? _timer;

  /// `inactive` counts as on screen: a desktop window that lost focus, or a
  /// phone with the notification shade half down, is still being looked at.
  /// Null is the state before the platform has said anything.
  static bool _isOnScreen(AppLifecycleState? state) => switch (state) {
    null || AppLifecycleState.resumed || AppLifecycleState.inactive => true,
    AppLifecycleState.hidden ||
    AppLifecycleState.paused ||
    AppLifecycleState.detached => false,
  };

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (_isOnScreen(WidgetsBinding.instance.lifecycleState)) _run();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) =>
      _isOnScreen(state) ? _run() : _halt();

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _halt();
    _elapsed.dispose();
    super.dispose();
  }

  void _run() {
    if (_timer != null) return;
    // Carried on from where it stopped, so the flakes do not jump.
    final from = _elapsed.value;
    // `tick` and not a running sum: a periodic timer that falls behind skips
    // ticks rather than queueing them, and `tick` counts the skipped ones.
    _timer = Timer.periodic(
      _frame,
      (t) => _elapsed.value = from + _frame * t.tick,
    );
  }

  void _halt() {
    _timer?.cancel();
    _timer = null;
  }

  @override
  Widget build(BuildContext context) => CustomPaint(
    painter: _SnowPainter(
      flakes: _flakes,
      elapsed: _elapsed,
      color: widget.color,
    ),
  );
}

/// One flake. Where it is at any moment is a function of the time and the
/// size of the screen, so nothing is stored per frame and a resized window
/// needs no bookkeeping.
@immutable
class _Flake {
  const _Flake({
    required this.x,
    required this.y,
    required this.radius,
    required this.speed,
    required this.drift,
    required this.sway,
    required this.swayRate,
    required this.phase,
    required this.opacity,
  });

  /// Where the flake starts, as fractions of the width and height.
  final double x;
  final double y;

  final double radius;

  /// Pixels a second, down and sideways.
  final double speed;
  final double drift;

  /// How far, in pixels, and how fast, in radians a second, it rocks.
  final double sway;
  final double swayRate;
  final double phase;

  final double opacity;

  /// As many as the largest window draws; a smaller one draws the first few.
  static const int most = 160;

  static List<_Flake> scatter(math.Random random) => List.generate(most, (_) {
    // The product of two uniform draws, so most flakes are small and a few
    // are large.
    final size = random.nextDouble() * random.nextDouble();
    final radius = 1.0 + size * 2.5;
    return _Flake(
      x: random.nextDouble(),
      y: random.nextDouble(),
      radius: radius,
      // Larger flakes fall faster and are drawn brighter, so they read as
      // nearer.
      speed: 18 + radius * 14 + random.nextDouble() * 10,
      drift: (random.nextDouble() - 0.5) * 12,
      sway: 4 + random.nextDouble() * 12,
      swayRate: 0.4 + random.nextDouble() * 0.8,
      phase: random.nextDouble() * 2 * math.pi,
      opacity: 0.45 + size * 0.55,
    );
  });
}

class _SnowPainter extends CustomPainter {
  _SnowPainter({
    required this.flakes,
    required this.elapsed,
    required this.color,
  }) : super(repaint: elapsed);

  final List<_Flake> flakes;
  final ValueListenable<Duration> elapsed;
  final Color color;

  /// Each flake's colour. A painter is built only when the layer is, so this
  /// is worked out once per theme rather than for every flake in every frame.
  late final List<Color> _colors = [
    for (final flake in flakes)
      color.withValues(alpha: color.a * flake.opacity),
  ];

  /// One flake per this many square pixels: about thirty on a phone, and the
  /// most on a large desktop window.
  static const double _areaPerFlake = 11000;

  @override
  void paint(Canvas canvas, Size size) {
    // Infinite only under tight infinite constraints, which layout refuses
    // in a debug build. In a release one `round()` below would throw on it,
    // and a throw in paint is reported once per paint - thirty a second.
    if (!size.isFinite || size.isEmpty) return;
    final t = elapsed.value.inMicroseconds / Duration.microsecondsPerSecond;
    final count = (size.width * size.height / _areaPerFlake).round().clamp(
      24,
      _Flake.most,
    );
    final paint = Paint();
    for (var i = 0; i < count; i++) {
      final flake = flakes[i];
      // The span is taller than the screen by a flake, so one leaves the
      // bottom wholly before it comes back in at the top.
      final span = size.height + 2 * flake.radius;
      final y = (flake.y * span + flake.speed * t) % span - flake.radius;
      final x =
          (flake.x * size.width +
              flake.drift * t +
              flake.sway * math.sin(flake.swayRate * t + flake.phase)) %
          size.width;
      paint.color = _colors[i];
      canvas.drawCircle(Offset(x, y), flake.radius, paint);
    }
  }

  @override
  bool shouldRepaint(_SnowPainter oldDelegate) => oldDelegate.color != color;
}
