import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart' show rootBundle;

import '../../../services/guarded.dart';

/// Where everything in the scene is at one moment, in the scene's own pixels.
///
/// A record, so that two moments that look the same are equal: the painter
/// repaints when this changes and not on every tick.
typedef LadybirdFrame = ({
  int far,
  int near,
  ({int cell, int x, int y})? bug,
  ({int x, int y})? jar,
});

/// The scene [walked] into the walk, and [sinceAnswer] into what [answer] did
/// to it.
///
/// Before an answer the city scrolls past a ladybird walking in place. `true`
/// drops a jar over it, which shakes and settles while it goes on walking for
/// a moment inside; `false` opens its wings and it leaves over the top right
/// corner. The city stops with the answer, so [walked] is held from there.
@visibleForTesting
LadybirdFrame ladybirdFrameAt({
  required Duration walked,
  bool? answer,
  Duration sinceAnswer = Duration.zero,
}) {
  final step = walked.inMilliseconds ~/ _stepMs;
  final far = (step ~/ 2) % _farWidth;
  final near = (step * 2) % kLadybirdWidth;
  final ms = sinceAnswer.inMilliseconds;

  switch (answer) {
    case null:
      return (
        far: far,
        near: near,
        bug: (cell: step % _walkCells, x: _bugX, y: _bugY),
        jar: null,
      );
    case true:
      final falling = math.min(ms / _jarFallMs, 1.0);
      final shaking = ms > _jarFallMs && ms < _jarShakeEndMs;
      final shake = shaking
          ? (math.sin(ms / 35) *
                    2 *
                    (1 - (ms - _jarFallMs) / (_jarShakeEndMs - _jarFallMs)))
                .round()
          : 0;
      final walking = ms > _jarShakeEndMs && ms < _jarSettledMs;
      return (
        far: far,
        near: near,
        bug: (
          cell: walking ? (ms ~/ _stepMs) % _walkCells : 0,
          x: _bugX + shake,
          y: _bugY,
        ),
        jar: (x: 18 + shake, y: (-62 + 64 * falling * falling).round()),
      );
    case false:
      final flown = math.max(0, ms - 350) / 1000;
      if (flown >= 1.4) return (far: far, near: near, bug: null, jar: null);
      return (
        far: far,
        near: near,
        bug: (
          cell: _walkCells + (ms ~/ 60) % 2,
          x: (_bugX + flown * flown * 80).round(),
          y: (_bugY - flown * 60 - (ms > 120 ? 3 : 0)).round(),
        ),
        jar: null,
      );
  }
}

/// The size of the scene, which is the size of a Flipper's screen.
const int kLadybirdWidth = 128;
const int kLadybirdHeight = 64;

const int _stepMs = 90;
const int _farWidth = 256;
const int _nearTop = 46;
const int _bugX = 22;
const int _bugY = 8;

/// The sheet holds eight steps of the walk and then two of the wings.
const int _bugCell = 84;
const int _walkCells = 8;

const int _jarFallMs = 380;
const int _jarShakeEndMs = 900;
const int _jarSettledMs = 1600;

/// Long enough after an answer that nothing in the scene moves any more: the
/// jar has settled, or the ladybird is off the screen.
const Duration _over = Duration(milliseconds: 1800);

/// The picture above the question the app asks once: a ladybird walking
/// through a night city of microchips, and what the answer does to it.
///
/// [answer] is null while the question is open. Decoration, so a screen reader
/// is not told about it, and it is one still picture where the system asks for
/// no animations.
///
/// Orange on black whatever the theme is: it is a Flipper's screen.
class LadybirdScene extends StatefulWidget {
  const LadybirdScene({super.key, required this.answer});

  final bool? answer;

  @override
  State<LadybirdScene> createState() => _LadybirdSceneState();
}

class _LadybirdSceneState extends State<LadybirdScene>
    with SingleTickerProviderStateMixin {
  static const String _dir = 'assets/anim/ladybird';

  /// A ticker and not a timer, because the notice can be left up: a hidden app
  /// draws no frames, and this stops with them and needs nobody to tell it.
  late final Ticker _ticker = createTicker(_tick);

  final ValueNotifier<LadybirdFrame> _frame = ValueNotifier(
    ladybirdFrameAt(walked: Duration.zero),
  );

  _Sprites? _sprites;
  Duration _elapsed = Duration.zero;
  Duration _answeredAt = Duration.zero;

  @override
  void initState() {
    super.initState();
    guarded('[Diagnostics] loading the picture of the notice', _load);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _run();
  }

  @override
  void didUpdateWidget(LadybirdScene old) {
    super.didUpdateWidget(old);
    if (widget.answer == old.answer) return;
    _answeredAt = _elapsed;
    _run();
  }

  /// Starts the ticker, or draws the one frame it would have ended on where
  /// the system asks for no animations.
  void _run() {
    if (MediaQuery.disableAnimationsOf(context)) {
      _ticker.stop();
      // A ticker counts from zero again when it is next started.
      _elapsed = _answeredAt = Duration.zero;
      _frame.value = ladybirdFrameAt(
        walked: Duration.zero,
        answer: widget.answer,
        sinceAnswer: _over,
      );
    } else if (!_ticker.isActive && !_isOver) {
      _ticker.start();
    }
  }

  bool get _isOver => widget.answer != null && _elapsed - _answeredAt >= _over;

  void _tick(Duration elapsed) {
    _elapsed = elapsed;
    _frame.value = ladybirdFrameAt(
      walked: widget.answer == null ? _elapsed : _answeredAt,
      answer: widget.answer,
      sinceAnswer: _elapsed - _answeredAt,
    );
    if (_isOver) _ticker.stop();
  }

  Future<void> _load() async {
    final sprites = await _Sprites.load(_dir);
    if (!mounted) {
      sprites.dispose();
      return;
    }
    setState(() => _sprites = sprites);
  }

  @override
  void dispose() {
    _ticker.dispose();
    _frame.dispose();
    _sprites?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: AspectRatio(
      aspectRatio: kLadybirdWidth / kLadybirdHeight,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(10),
        child: RepaintBoundary(
          child: CustomPaint(painter: _ScenePainter(_sprites, _frame)),
        ),
      ),
    ),
  );
}

/// The four pictures the scene is drawn from.
class _Sprites {
  _Sprites._(this.bug, this.far, this.near, this.jar);

  final ui.Image bug;
  final ui.Image far;
  final ui.Image near;
  final ui.Image jar;

  static Future<_Sprites> load(String dir) async {
    final images = await Future.wait([
      for (final name in const ['bug', 'far', 'near', 'jar'])
        _decode('$dir/$name.png'),
    ]);
    return _Sprites._(images[0], images[1], images[2], images[3]);
  }

  static Future<ui.Image> _decode(String asset) async {
    final data = await rootBundle.load(asset);
    final codec = await ui.instantiateImageCodec(data.buffer.asUint8List());
    try {
      return (await codec.getNextFrame()).image;
    } finally {
      codec.dispose();
    }
  }

  void dispose() {
    bug.dispose();
    far.dispose();
    near.dispose();
    jar.dispose();
  }
}

class _ScenePainter extends CustomPainter {
  _ScenePainter(this.sprites, this.frame) : super(repaint: frame);

  final _Sprites? sprites;
  final ValueListenable<LadybirdFrame> frame;

  static final Paint _night = Paint()..color = const Color(0xFF000000);

  /// Whole pixels stay whole: the pictures are one-bit art scaled up.
  static final Paint _pixels = Paint()
    ..filterQuality = FilterQuality.none
    ..isAntiAlias = false;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, _night);
    final sprites = this.sprites;
    if (sprites == null) return;

    canvas.scale(size.width / kLadybirdWidth, size.height / kLadybirdHeight);
    void draw(ui.Image image, int x, int y) =>
        canvas.drawImage(image, Offset(x.toDouble(), y.toDouble()), _pixels);

    final (:far, :near, :bug, :jar) = frame.value;
    draw(sprites.far, -far, 0);
    draw(sprites.far, _farWidth - far, 0);
    draw(sprites.near, -near, _nearTop);
    draw(sprites.near, kLadybirdWidth - near, _nearTop);
    if (bug != null) {
      final height = sprites.bug.height.toDouble();
      final width = _bugCell.toDouble();
      canvas.drawImageRect(
        sprites.bug,
        Rect.fromLTWH(bug.cell * width, 0, width, height),
        Rect.fromLTWH(bug.x.toDouble(), bug.y.toDouble(), width, height),
        _pixels,
      );
    }
    if (jar != null) draw(sprites.jar, jar.x, jar.y);
  }

  @override
  bool shouldRepaint(_ScenePainter old) =>
      old.sprites != sprites || old.frame != frame;
}
