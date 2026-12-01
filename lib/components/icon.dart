import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../services/logging.dart';
import '../theme/theme.dart';

/// Forgets which icon failures have been recorded, for the test suite.
///
/// `_RasterIconCache._recorded` bounds a failed rasterize to one record per
/// asset and size, and nothing in the app ever clears it - deliberately, since
/// evicting would let a permanently broken icon start logging again. That makes
/// it process-wide state with no owner, which is the shape
/// `test/flutter_test_config.dart` resets before every test: without it, the
/// first test to fail an icon silences every later test for that asset, and the
/// silence looks exactly like a `_record` that was never wired up.
///
/// Top-level because the cache is private; a `@visibleForTesting` member on it
/// would not be reachable from the suite. #441.
@visibleForTesting
void debugForgetRecordedIconFailures() =>
    _RasterIconCache.instance._forgetRecorded();

/// Keeps a failed SVG load once per [label], at the level its cause earns.
///
/// The one way in, for [QSvg] and for anything that cannot use it. Top-level
/// for the same reason as [debugForgetRecordedIconFailures]: the bound lives on
/// a private cache, and the caller outside this file - `SafeNetworkSvg`, which
/// renders downloaded bytes through `SvgPicture.memory`, so its fallback is its
/// own caller's placeholder rather than [QSvg]'s empty box - has no way to
/// reach it otherwise.
///
/// [QSvg] is the right thing to reach for and calls this itself.
/// `svg_error_builder_guard_test.dart` is what stops this becoming the normal
/// way to render an SVG.
///
/// The say-once bound wants a home in [LogService] rather than here - #509 is
/// that, and `flipperlib`'s own `Log.warnOnce` is the shape. It stayed on the
/// icon cache for now because that ledger already existed and this is its
/// second user, not its first.
void recordSvgLoadFailure({
  required String label,
  required Object error,
  required StackTrace stack,
}) => _RasterIconCache.instance._recordLoad(
  label: label,
  error: error,
  stack: stack,
);

class _RasterIconCache {
  _RasterIconCache._();
  static final _RasterIconCache instance = _RasterIconCache._();

  static const int _maxEntries = 256;

  final Map<String, ui.Image> _ready = <String, ui.Image>{};
  final Map<String, Future<ui.Image>> _pending = <String, Future<ui.Image>>{};

  /// What has already been recorded, as `asset|pixelSize`, so each is said once.
  ///
  /// The record has to be bounded somewhere other than the call site. A failure
  /// is re-asked by every later [_QIconState] carrying that key - `_ready`
  /// never gets the key and the `finally` below drops it from `_pending` - so
  /// nothing stops the next widget trying again, and a line at the widget would
  /// be one line per icon per rebuild. They would not fold either:
  /// [LogService] folds only a *consecutive* identical body, and each line
  /// names its own asset, so sixteen icons on a cold start are sixteen distinct
  /// bodies, re-emitted on every navigation and every list recycle. ADR 0013 §5
  /// is why that disqualifies it rather than merely being untidy - one looping
  /// site became 94% of a release's volume and client-discarded two of every
  /// three real errors.
  ///
  /// Keyed on the asset and the size rather than on the cache key, which also
  /// carries the colour: a missing asset is the same news in every tint, so a
  /// theme flip should not say it again. For an XBM the label is
  /// `fap:$cacheKey`, so byte-variants of one FAP icon collapse together,
  /// which is the same intent.
  ///
  /// Unbounded on purpose, unlike [_ready]: this holds strings and not images,
  /// so it is tens of bytes an entry against `pixelSize²×4`, and evicting
  /// would let a permanently broken icon start logging again - the volume this
  /// exists to stop.
  final Set<String> _recorded = <String>{};

  static String keyFor(String asset, Color color, int pixelSize) =>
      '$asset|${color.toARGB32()}|$pixelSize';

  static String xbmKeyFor(
    String cacheKey,
    Uint8List bytes,
    int width,
    int height,
    Color color,
    int pixelSize,
  ) =>
      'xbm:$cacheKey|${Object.hashAll(bytes)}|${width}x$height|'
      '${color.toARGB32()}|$pixelSize';

  ui.Image? ready(String key) => _ready[key];

  void _forgetRecorded() => _recorded.clear();

  Future<ui.Image> resolve({
    required String key,
    required String label,
    required int pixelSize,
    required Future<ui.Image> Function() rasterize,
  }) {
    final existing = _ready[key];
    if (existing != null) return Future<ui.Image>.value(existing);

    var wasAdded = false;
    final pending = _pending.putIfAbsent(key, () async {
      wasAdded = true;
      try {
        final image = await rasterize();
        _store(key, image);
        return image;
      } catch (error, stack) {
        _debugLog('failed', label: label, pixelSize: pixelSize, error: error);
        _record(label: label, pixelSize: pixelSize, error: error, stack: stack);
        rethrow;
      } finally {
        // Not an operation: remove() hands back this very future, so
        // awaiting it here could not return. It is reached only through
        // rasterize(), whose two targets are both async, so nothing throws
        // before putIfAbsent has stored the entry this removes.
        unawaited(_pending.remove(key));
        _debugLog('finished', label: label, pixelSize: pixelSize);
      }
    });

    _debugLog(
      wasAdded ? 'queued' : 'joined',
      label: label,
      pixelSize: pixelSize,
    );
    return pending;
  }

  /// Keeps a rasterize that failed, at the level its cause earns, once per key.
  ///
  /// Two causes arrive here and they are not the same news.
  ///
  /// An asset the bundle does not hold, or an SVG it cannot parse, is a
  /// packaging defect: deterministic, permanent, every user, and somebody owns
  /// it. That is a [LogService.warn] - the level that alerts - because before
  /// #441 it was a crash report, which is the wrong *form* for it but did get
  /// somebody's attention. Dropping it to a level nothing alerts on would have
  /// traded a loud wrong behaviour for a quiet one.
  ///
  /// `dart:ui` refusing a raster surface is the environment and not a defect
  /// (QUNLEASHED-28 is a two-core machine with 4 GB), so there is nothing to
  /// act on and nobody to alert: [LogService.caught] keeps it for whoever reads
  /// the report afterwards. Either way the icon is already an empty box by the
  /// time this runs, so neither level changes what the user sees.
  ///
  /// The discriminator is a type read and not a message match, which is what
  /// ADR 0008 asks for wherever a type exists: the asset bundle and
  /// `flutter_svg` throw [FlutterError], while `dart:ui`'s `_futurize` throws a
  /// plain `Exception`.
  void _record({
    required String label,
    required int pixelSize,
    required Object error,
    required StackTrace stack,
  }) {
    if (!_recorded.add('$label|$pixelSize')) return;
    _keep(
      '[QIconCache] rasterize failed asset=$label pixelSize=$pixelSize: '
      '${LogService.describe(error, stack)}',
      error,
    );
  }

  /// Keeps a failed [SvgPicture] load, once per [label], at the same two
  /// levels.
  ///
  /// The other half of [_record], for the paths that never reach a rasterize:
  /// [QSvg] renders `flutter_svg`'s own widget, so the bytes are read by
  /// `vector_graphics` and the failure arrives in an `errorBuilder` rather
  /// than out of [resolve]. Same causes, same levels, same bound - and it
  /// shares [_recorded], so something that fails both ways is one line each
  /// rather than one per rebuild.
  ///
  /// [label] is an asset path from [QSvg] and a URL from `SafeNetworkSvg`,
  /// which is the same latitude [_record] already has - its XBM callers pass
  /// `fap:$cacheKey`.
  ///
  /// **The level split then separates the two on its own, and the answer is
  /// not the one you would guess.** An asset missing from the bundle throws
  /// [FlutterError] and alerts, the same as a failed rasterize. A malformed
  /// *remote* SVG throws `StateError('Invalid SVG data')` out of the parser,
  /// so it takes the other branch and is only kept - which is right on the
  /// merits: a third-party server returning an HTML error page is not a
  /// packaging defect in this app, is not permanent, and is not the same for
  /// every user, so nobody should be paged for it. Two callers, opposite
  /// levels, one discriminator that was already there and needed no argument.
  /// `remote_svg_failure_test.dart` asserts `caught` for that path and
  /// `svg_load_failure_test.dart` asserts `warning` for this one, so a change
  /// to either is a deliberate one.
  ///
  /// No `pixelSize` in the key, because these paths have none: the widget
  /// sizes itself from its constraints, and bytes that will not parse are the
  /// same news at every size. `|load` cannot collide with [_record]'s keys,
  /// whose second field is always an int.
  void _recordLoad({
    required String label,
    required Object error,
    required StackTrace stack,
  }) {
    if (!_recorded.add('$label|load')) return;
    _keep(
      '[QIconCache] load failed asset=$label: '
      '${LogService.describe(error, stack)}',
      error,
    );
  }

  /// Writes [line] down at the level [error]'s type earns.
  ///
  /// Shared by [_record] and [_recordLoad] so the discriminator lives once;
  /// [_record]'s comment is why it is a type read and not a message match, and
  /// why the two levels are the ones they are.
  void _keep(String line, Object error) {
    if (error is FlutterError) {
      LogService.warn(line);
    } else {
      LogService.caught(line);
    }
  }

  void _store(String key, ui.Image image) {
    if (_ready.length >= _maxEntries) {
      final oldestKey = _ready.keys.first;
      _ready.remove(oldestKey)?.dispose();
      _debugLog('evicted');
    }
    _ready[key] = image;
  }

  void _debugLog(
    String action, {
    String? label,
    int? pixelSize,
    Object? error,
  }) {
    if (!LogService.debugOn) return;

    final details = <String>[
      'pending=${_pending.length}',
      'cached=${_ready.length}/$_maxEntries',
      if (label != null) 'asset=$label',
      if (pixelSize != null) 'pixelSize=$pixelSize',
      if (error != null) 'error=$error',
    ];
    LogService.info('[QIconCache] $action; ${details.join('; ')}');
  }

  static Future<ui.Image> _rasterize({
    required String asset,
    required Color color,
    required int pixelSize,
  }) async {
    final info = await vg.loadPicture(SvgAssetLoader(asset), null);
    try {
      final src = info.size;
      final scale = (src.width <= 0 || src.height <= 0)
          ? 1.0
          : pixelSize / (src.width > src.height ? src.width : src.height);
      final dx = (pixelSize - src.width * scale) / 2;
      final dy = (pixelSize - src.height * scale) / 2;

      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      final paint = Paint()
        ..colorFilter = ui.ColorFilter.mode(color, ui.BlendMode.srcIn);
      canvas.saveLayer(
        Rect.fromLTWH(0, 0, pixelSize.toDouble(), pixelSize.toDouble()),
        paint,
      );
      canvas.translate(dx, dy);
      canvas.scale(scale);
      canvas.drawPicture(info.picture);
      canvas.restore();

      final picture = recorder.endRecording();
      try {
        return await picture.toImage(pixelSize, pixelSize);
      } finally {
        picture.dispose();
      }
    } finally {
      info.picture.dispose();
    }
  }

  static Future<ui.Image> rasterizeXbm({
    required Uint8List bytes,
    required int width,
    required int height,
    required Color color,
    required int pixelSize,
  }) async {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    final scale = pixelSize / (width > height ? width : height);
    final dx = (pixelSize - width * scale) / 2;
    final dy = (pixelSize - height * scale) / 2;
    final rowBytes = (width + 7) >> 3;
    final paint = Paint()..color = color;

    for (var y = 0; y < height; y++) {
      for (var x = 0; x < width; x++) {
        final byteIndex = y * rowBytes + (x >> 3);
        if (byteIndex >= bytes.length) continue;
        if ((bytes[byteIndex] & (1 << (x & 7))) == 0) continue;
        canvas.drawRect(
          Rect.fromLTWH(dx + x * scale, dy + y * scale, scale, scale),
          paint,
        );
      }
    }

    final picture = recorder.endRecording();
    try {
      return await picture.toImage(pixelSize, pixelSize);
    } finally {
      picture.dispose();
    }
  }
}

class QIcon extends StatefulWidget {
  const QIcon({
    super.key,
    required String this.asset,
    required this.color,
    this.size,
  }) : xbm = null,
       xbmWidth = null,
       xbmHeight = null,
       cacheKey = null;

  const QIcon.xbm({
    super.key,
    required Uint8List bytes,
    required int width,
    required int height,
    required this.cacheKey,
    required this.color,
    required double this.size,
  }) : asset = null,
       xbm = bytes,
       xbmWidth = width,
       xbmHeight = height;

  final String? asset;
  final Uint8List? xbm;
  final int? xbmWidth;
  final int? xbmHeight;
  final String? cacheKey;
  final Color color;
  final double? size;

  @override
  State<QIcon> createState() => _QIconState();
}

class _QIconState extends State<QIcon> {
  String? _key;
  ui.Image? _image;

  void _adopt(ui.Image? cacheImage) {
    _image?.dispose();
    _image = cacheImage?.clone();
  }

  @override
  void dispose() {
    _image?.dispose();
    _image = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final size = widget.size;
    final asset = widget.asset;
    final xbm = widget.xbm;
    if (size == null) {
      return QSvg(asset!, color: widget.color);
    }

    final dpr = MediaQuery.devicePixelRatioOf(context);
    final pixelSize = (size * dpr).ceil();
    final key = asset != null
        ? _RasterIconCache.keyFor(asset, widget.color, pixelSize)
        : _RasterIconCache.xbmKeyFor(
            widget.cacheKey!,
            xbm!,
            widget.xbmWidth!,
            widget.xbmHeight!,
            widget.color,
            pixelSize,
          );
    final label = asset ?? 'fap:${widget.cacheKey}';

    if (key != _key) {
      _key = key;
      final cached = _RasterIconCache.instance.ready(key);
      if (cached != null) {
        _adopt(cached);
      } else {
        _adopt(null);
        // Kept inline rather than extracted into a method, and that is a
        // deliberate reversal: `build_io_budget_test.dart` counts the async
        // start this file makes from `build` and carries `components: 1` with
        // the reasoning for why this one is accepted. Behind a `void` helper
        // the visitor stops seeing it and asks for the budget to drop to 0 -
        // a ratchet made blind by a refactor, which is the shape CLAUDE.md
        // names for deleting a counted line to go green.
        //
        // **The handler absorbs and records nothing.**
        // `_RasterIconCache._record` has already kept this failure once for
        // the asset and size, which is a bound a line here cannot have.
        //
        // **Why there is a handler at all.** `resolve` rethrows so its caller
        // decides, and this is the caller. With none, the error is forwarded
        // to the future `then` returns, which nobody holds - so it reaches the
        // zone, and `PlatformDispatcher.onError` files a blank icon as a fatal
        // crash, once per QIcon that was rasterizing. On a cold start that is
        // every icon on screen: QUNLEASHED-28 is sixteen inside one second.
        //
        // **Why `onError` on the derived future** and not `then`'s second
        // argument: that argument sees a rejection from `resolve` only. A
        // throw from the callback reaches the zone the same way, and it can
        // throw - `_adopt` calls `ui.Image.clone()`, which raises
        // `StateError` on an image `_store`'s eviction has disposed. One
        // handler covers both, so the fix meets the contract it claims.
        //
        // **What is not settled.** #441 item 3 - what a failed icon renders,
        // and whether the failure stays sticky for an unchanged key - is
        // deliberately left open; this is the rejection only. `_key` is
        // already set when the resolve starts, so this state does not ask
        // again, and retrying from `build` is the shape #135/#136 warns
        // about. A sentinel in the cache is what would do it safely.
        _RasterIconCache.instance
            .resolve(
              key: key,
              label: label,
              pixelSize: pixelSize,
              rasterize: asset != null
                  ? () => _RasterIconCache._rasterize(
                      asset: asset,
                      color: widget.color,
                      pixelSize: pixelSize,
                    )
                  : () => _RasterIconCache.rasterizeXbm(
                      bytes: xbm!,
                      width: widget.xbmWidth!,
                      height: widget.xbmHeight!,
                      color: widget.color,
                      pixelSize: pixelSize,
                    ),
            )
            .then((image) {
              if (mounted && _key == key) setState(() => _adopt(image));
            })
            .onError<Object>((_, _) {});
      }
    }

    final image = _image;
    if (image == null) {
      return SizedBox(width: size, height: size);
    }
    return RawImage(
      image: image.clone(),
      width: size,
      height: size,
      fit: BoxFit.contain,
    );
  }
}

/// [SvgPicture.asset] that says so when the asset does not load.
///
/// **What this exists for.** `SvgPicture` takes an `errorBuilder`, and with it
/// null a failed load is kept and then dropped: `vector_graphics` catches the
/// error into its state, and its `build` reads that state *only* when a
/// builder exists. So the icon silently vanishes and nothing is written down,
/// in any build - the catch that records nothing, which CLAUDE.md names first
/// among the anti-patterns. Every `SvgPicture.asset` in this app passed null.
///
/// It used to fail the other way round, loudly. Up to `vector_graphics` 1.2.2
/// - the version 0.17.2 shipped - `_loadPicture` left the future its
/// `whenComplete` returns unlistened, and that future carries the same
/// rejection. With nobody holding it the error reached the zone as well, so
/// `PlatformDispatcher.onError` filed a blank icon as a fatal crash: 406 of
/// them from three Windows machines on one release, QUNLEASHED-2X and -2W.
/// 1.2.6 added the `.ignore()` that stops it, and #492 brought 1.2.6 in. The
/// flood was upstream's and is fixed; the silence is ours and is this.
///
/// **This paragraph is the only copy of that history.** It was written three
/// times across this file and two test headers, reworded each time, and the
/// drift that produced showed up immediately: the comment on [_RasterIconCache]'s
/// load recorder came to claim the opposite level from the one the code picks.
/// The test headers point here rather than retelling it.
///
/// **Why the record goes through [recordSvgLoadFailure]** rather than a line
/// here: the bound. A failed load is re-asked by every rebuild, every
/// navigation and every list recycle, and [LogService] folds only a
/// *consecutive* identical body - so sixteen broken icons are sixteen distinct
/// bodies, re-emitted forever. ADR 0013 §5 is why that disqualifies a line at
/// the call site, and it is the same once-per-label set the rasterize path
/// uses.
///
/// **Logging from inside `build` is deliberate here** and is not the I/O in
/// `build` that #135/#136 warns about: `errorBuilder` is called during build
/// by design and there is no later hook, and the set above means it reaches
/// [LogService] once per asset for the life of the process rather than once
/// per frame.
///
/// **What a failed load renders** is an empty box of the requested size, which
/// is what the sized [QIcon] branch already does. #441 item 3 - whether that
/// should become something visible - is still open and is not decided here.
///
/// **One case this cannot see, and it is not a small one.** All of the above
/// holds for the *first* load of an element. `vector_graphics` keeps its
/// `_pictureData` when a load fails, and its `build` tests
/// `pictureInfo != null` before it looks at the error - so an element that has
/// already drawn one asset and is then given a broken one goes on painting the
/// old glyph, and this builder never runs. Nothing is rendered differently and
/// nothing is recorded. It bites exactly the call sites whose asset is
/// computed: the device body's four variants in one element, `_assetForPin` on
/// the archive map, the interpolated hint icons. There is no hook between the
/// stored error and the branch that ignores it, so it is #510 rather than
/// something this widget can fix;
/// `svg_load_failure_test.dart` asserts the behaviour so it stays known.
class QSvg extends StatelessWidget {
  const QSvg(
    this.asset, {
    super.key,
    this.width,
    this.height,
    this.color,
    this.colorMapper,
  });

  final String asset;
  final double? width;
  final double? height;

  /// Tints the whole glyph through `BlendMode.srcIn`, the one mode all 26
  /// migrated call sites used. Null leaves the artwork's own colours alone,
  /// which is what the device mockups and the recovery screen want.
  final Color? color;

  /// Recolours chosen elements instead of the whole glyph, for artwork that
  /// has to keep some of its own colours.
  ///
  /// Passed through rather than wrapped: the remote's D-pad substitutes one
  /// hard-coded orange for the theme accent and leaves the rest alone, which
  /// [color] cannot express. Its one caller subclasses `ColorMapper`, so that
  /// file imports `flutter_svg` for the type whatever this widget does.
  final ColorMapper? colorMapper;

  @override
  Widget build(BuildContext context) {
    final tint = color;
    return SvgPicture.asset(
      asset,
      width: width,
      height: height,
      // `fit` is not a parameter of this widget: all five migrated sites that
      // passed one passed `BoxFit.contain`, which is `SvgPicture`'s own
      // default, so the generality had no user. Stated rather than defaulted,
      // so the next site that genuinely wants a different fit adds the
      // parameter deliberately instead of finding it already there and unused.
      colorMapper: colorMapper,
      colorFilter: tint == null
          ? null
          : ColorFilter.mode(tint, BlendMode.srcIn),
      errorBuilder: (_, error, stack) {
        recordSvgLoadFailure(label: asset, error: error, stack: stack);
        return SizedBox(width: width, height: height);
      },
    );
  }
}

/// Resolved colours for a tinted icon badge (a glyph on a same-colour pill).
///
/// This is the single source of truth for how badges look across the app, so
/// every call site switches with the theme the same way. Light theme paints a
/// solid [color] fill behind a white glyph; dark theme keeps the translucent
/// same-colour tint behind a coloured glyph. A near-white [color] would vanish
/// on the light card, so it falls back to grey.
@immutable
class QIconBadgeStyle {
  const QIconBadgeStyle({required this.background, required this.foreground});

  final Color background;
  final Color foreground;

  factory QIconBadgeStyle.of(
    BuildContext context,
    Color color, {
    double darkOpacity = 0.18,
  }) => QIconBadgeStyle.forColors(
    context.appColors,
    color,
    darkOpacity: darkOpacity,
  );

  factory QIconBadgeStyle.forColors(
    QAppColors colors,
    Color color, {
    double darkOpacity = 0.18,
  }) {
    if (colors.isDark) {
      return QIconBadgeStyle(
        background: color.withValues(alpha: darkOpacity),
        foreground: color,
      );
    }
    final isNearWhite = color.computeLuminance() > 0.9;
    return QIconBadgeStyle(
      background: isNearWhite ? const Color(0xFF9E9E9E) : color,
      foreground: const Color(0xFFFFFFFF),
    );
  }
}

class QIconBadge extends StatelessWidget {
  const QIconBadge({
    super.key,
    required this.asset,
    required this.color,
    this.size = 36,
    this.iconSize = 24,
    this.backgroundOpacity = 0.18,
    this.borderRadius = 8,
  }) : xbm = null,
       xbmWidth = null,
       xbmHeight = null,
       cacheKey = null;

  const QIconBadge.xbm({
    super.key,
    required Uint8List bytes,
    required int width,
    required int height,
    required this.cacheKey,
    required this.color,
    this.size = 36,
    this.iconSize = 24,
    this.backgroundOpacity = 0.18,
    this.borderRadius = 8,
  }) : asset = null,
       xbm = bytes,
       xbmWidth = width,
       xbmHeight = height;

  final String? asset;
  final Uint8List? xbm;
  final int? xbmWidth;
  final int? xbmHeight;
  final String? cacheKey;
  final Color color;
  final double size;
  final double iconSize;
  final double backgroundOpacity;
  final double borderRadius;

  @override
  Widget build(BuildContext context) {
    final style = QIconBadgeStyle.of(
      context,
      color,
      darkOpacity: backgroundOpacity,
    );
    final backgroundColor = style.background;
    final iconColor = style.foreground;

    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: backgroundColor,
        borderRadius: BorderRadius.circular(borderRadius),
      ),
      child: asset != null
          ? QIcon(asset: asset!, color: iconColor, size: iconSize)
          : QIcon.xbm(
              bytes: xbm!,
              width: xbmWidth!,
              height: xbmHeight!,
              cacheKey: cacheKey!,
              color: iconColor,
              size: iconSize,
            ),
    );
  }
}
