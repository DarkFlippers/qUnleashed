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
/// `svg_error_builder_guard_test.dart` holds a second budget over the call
/// sites of *this* function, which is what keeps it to the two that exist. The
/// builder-less rule beside it would not: a hand-rolled builder calling this
/// passes that one.
///
/// [bundled] is the provenance, and it picks the level: an asset of ours that
/// will not load is a packaging defect and alerts, bytes a server sent are
/// not and are only kept. The caller always knows which it holds, and no
/// error type does - the parser raises the same `StateError` either way, which
/// is why this is a parameter rather than a type read. `_recordLoad`'s doc has
/// the argument.
///
/// A URL's query is dropped before it reaches the bound. One carrying a
/// cache-buster or a signed token would make every fetch a distinct key and
/// turn a say-once ledger into a line per attempt - the ADR 0013 §5 failure,
/// through the one label this app does not choose.
///
/// The say-once bound wants a home in [LogService] rather than here - #509 is
/// that, and `flipperlib`'s own `Log.warnOnce` is the shape. It stayed on the
/// icon cache for now because that ledger already existed and this is its
/// second user, not its first.
void recordSvgLoadFailure({
  required String label,
  required bool bundled,
  required Object error,
  required StackTrace stack,
}) => _RasterIconCache.instance._recordLoad(
  label: bundled ? label : _withoutQuery(label),
  bundled: bundled,
  error: error,
  stack: stack,
);

/// [url] without its query, or [url] unchanged if it will not parse.
///
/// Unchanged rather than empty on a parse failure: a URL this cannot read is
/// still the most useful thing to put in the report, and losing it would make
/// the line name nothing at all.
String _withoutQuery(String url) {
  final parsed = Uri.tryParse(url);
  if (parsed == null) return url;
  return parsed.replace(query: '', fragment: '').toString();
}

class _RasterIconCache {
  _RasterIconCache._();
  static final _RasterIconCache instance = _RasterIconCache._();

  static const int _maxEntries = 256;

  final Map<String, ui.Image> _ready = <String, ui.Image>{};
  final Map<String, Future<ui.Image>> _pending = <String, Future<ui.Image>>{};

  /// What has already been recorded, so each is said once.
  ///
  /// Two shapes share it: `(label, pixelSize)` from [_record] for a rasterize,
  /// and `(label, null)` from [_recordLoad] for a load.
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
  ///
  /// **The label is no longer always ours**, which that paragraph predates:
  /// `SafeNetworkSvg` passes a URL from catalog data, so the key space is
  /// partly whatever a server serves. [recordSvgLoadFailure] drops a URL's
  /// query before it gets here for exactly that reason - a cache-buster or a
  /// signed token in one would make every fetch a fresh key and defeat the
  /// bound, which is the volume failure this set exists to stop, arriving
  /// through the one door that is not under our control.
  ///
  /// A record and not a joined string: `(label, pixelSize)` for a rasterize
  /// and `(label, null)` for a load. Dart records have structural equality, so
  /// the two shapes cannot alias however odd a label is - a `|` in a URL is
  /// legal, and the separator argument this replaced was wrong about why it
  /// was safe.
  final Set<(String, int?)> _recorded = <(String, int?)>{};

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
  /// An asset the bundle does not hold is a packaging defect: deterministic,
  /// permanent, every user, and somebody owns it. That is a [LogService.warn] - the level that alerts - because before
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
  /// **An SVG the bundle holds and cannot parse lands here too, and should
  /// not.** It is as much a packaging defect as a missing file - a truncated
  /// `.svg` after a bad merge is permanent and identical for every user - but
  /// the parser raises `StateError('Invalid SVG data')`, so the type read
  /// cannot tell it from the environment case. The paragraph above used to
  /// claim it alerted; it does not, and no type read can make it: #512. The
  /// shape of the fix is the provenance flag [_recordLoad] takes.
  ///
  /// The discriminator is a type read and not a message match, which is what
  /// ADR 0008 asks for wherever a type exists: the asset bundle throws
  /// [FlutterError], while `dart:ui`'s `_futurize` throws a plain `Exception`.
  ///
  /// `flutter_svg` and `vector_graphics` throw no [FlutterError] anywhere,
  /// which is why the paragraph above has a case this cannot reach.
  void _record({
    required String label,
    required int pixelSize,
    required Object error,
    required StackTrace stack,
  }) {
    if (!_recorded.add((label, pixelSize))) return;
    _keep(
      '[QIconCache] rasterize failed asset=$label pixelSize=$pixelSize: '
      '${LogService.describe(error, stack)}',
      // The bundle refusing the asset is the defect; anything else here is
      // `dart:ui` refusing a surface, which is the environment.
      alerts: error is FlutterError,
    );
  }

  /// Keeps a failed [SvgPicture] load, once per [label].
  ///
  /// The other half of [_record], for the paths that never reach a rasterize:
  /// [QSvg] renders `flutter_svg`'s own widget, so the bytes are read by
  /// `vector_graphics` and the failure arrives in an `errorBuilder` rather
  /// than out of [resolve]. Same two levels and the same bound - it shares
  /// [_recorded], so something that fails both ways is one line each rather
  /// than one per rebuild - but *not* the same way of choosing between them,
  /// which is the paragraph below.
  ///
  /// [label] is an asset path when [bundled], and a URL when not - the same
  /// latitude [_record] already has, whose XBM callers pass `fap:$cacheKey`.
  ///
  /// **The level comes from [bundled] and not from the error's type, because
  /// no type carries the distinction.** `flutter_svg` and `vector_graphics`
  /// throw no [FlutterError] at all; the parser raises
  /// `StateError('Invalid SVG data')` whatever the bytes came from, so a type
  /// read cannot tell a corrupt file in our own bundle from an HTML error page
  /// a catalog served. Provenance can, and the caller always knows it:
  ///
  ///  * **Bundled** - missing or unparseable, it is a packaging defect:
  ///    deterministic, permanent, the same for every user, and somebody here
  ///    owns it. [LogService.warn], the level that alerts, which is what
  ///    [_record]'s second paragraph asks for and what its type read cannot
  ///    deliver (#512).
  ///  * **Remote** - a third-party server returning something that is not an
  ///    SVG is not this app's defect, is not permanent, and is not the same for
  ///    every user. [LogService.caught] keeps it for whoever reads the report;
  ///    nobody should be paged.
  ///
  /// `svg_load_failure_test.dart` asserts `warning` for the first and
  /// `remote_svg_failure_test.dart` asserts `caught` for the second, so a
  /// change to either is a deliberate one.
  ///
  /// No `pixelSize` in the key, because these paths have none: the widget
  /// sizes itself from its constraints, and bytes that will not parse are the
  /// same news at every size. The null second field is what keeps a load key
  /// distinct from [_record]'s - structurally, since [_recorded] holds records
  /// rather than joined strings, so no argument about separators is needed.
  void _recordLoad({
    required String label,
    required bool bundled,
    required Object error,
    required StackTrace stack,
  }) {
    if (!_recorded.add((label, null))) return;
    _keep(
      '[QIconCache] load failed asset=$label: '
      '${LogService.describe(error, stack)}',
      alerts: bundled,
    );
  }

  /// Writes [line] down, alerting or merely keeping it.
  ///
  /// The one emission site for both recorders, and it takes the answer rather
  /// than working it out: the two paths decide "does this alert?" differently -
  /// [_record] from the error's type, [_recordLoad] from provenance - and
  /// neither predicate means anything on the other's path.
  ///
  /// Shared rather than inlined twice for a reason the suite enforces:
  /// `caught_budget_test.dart` counts `LogService.caught` call sites per area,
  /// and two copies of this `if` raise `components` by one for no new failure
  /// anybody can act on. A budget raised to pay for a duplicated emission is
  /// the ratchet going the wrong way.
  void _keep(String line, {required bool alerts}) {
    if (alerts) {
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
/// in any build - the catch that records nothing, which is second on
/// CLAUDE.md's anti-pattern list, after I/O in `build`. Every `SvgPicture`
/// construction in this app passed null.
///
/// It used to fail the other way round, loudly. Up to `vector_graphics` 1.2.3
/// - 0.17.2 shipped 1.2.2 - `_loadPicture` left the future its `whenComplete`
/// returns unlistened, and that future carries the same rejection. With nobody
/// holding it the error reached the zone as well, so
/// `PlatformDispatcher.onError` filed a blank icon as a fatal crash: 365 of
/// them on one release across three distinct Windows builds, QUNLEASHED-2X.
/// 1.2.4 added the `.ignore()` that stops it - its changelog entry names this
/// bug - and #492 brought 1.2.6 in. That flood was upstream's and is fixed;
/// the silence is ours and is this.
///
/// **A second flood is still running and this does not touch it.**
/// QUNLEASHED-2W, 41 events on the same release, was read as the same fault
/// and is not: its stack runs through `_rasterize` and `vg.loadPicture` with no
/// `_VectorGraphicWidgetState` frame at all, so it is the sized [QIcon] path,
/// where no `errorBuilder` exists to add. The leak is `flutter_svg`'s own
/// `Cache.putIfAbsent`, which calls `pendingResult.then(...)` and discards the
/// derived future - so a failed load rejects with no listener however carefully
/// [resolve]'s caller handles the one it was handed. Still present in 2.3.2,
/// which is what we ship, and not fixable from here: #513.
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
/// **What a failed load renders** is an empty box of the size it was given,
/// which is what the sized [QIcon] branch already does. Whether it should
/// become something visible is the question #441 item 3 raised and that its fix
/// deliberately left - #441 itself is closed, so the note in [resolve] is the
/// only durable record of the deferral, and this does not decide it either.
///
/// Most call sites give no size, though, because they sit inside a parent that
/// sets one: for those the box is `SizedBox(width: null, height: null)`, which
/// fills a tight constraint and collapses to nothing under a loose one. So
/// "holds its place in the layout" is true where a size is passed and not a
/// property of this widget. `svg_load_failure_test.dart` passes 32x18 and
/// asserts exactly that much.
///
/// **One case this cannot see, and it is not a small one.** All of the above
/// holds for the *first* load of an element. `vector_graphics` keeps its
/// `_pictureData` when a load fails, and its `build` tests
/// `pictureInfo != null` before it looks at the error - so an element that has
/// already drawn one asset and is then given a broken one goes on painting the
/// old glyph, and this builder never runs. Nothing is rendered differently and
/// nothing is recorded. It bites the call sites whose asset is computed rather
/// than constant, which is more of them than a list here would keep straight -
/// #510 enumerates them, and a second copy beside it would only drift. There is
/// no hook between the
/// stored error and the branch that ignores it - but there is one *here*:
/// `key: ValueKey(asset)` on the `SvgPicture` below makes a changed asset fail
/// `Widget.canUpdate`, so the element is replaced, the new state starts with no
/// picture, and the failure reaches the builder. It is not free, which is why
/// it is #510 and not this change: a *successful* swap would also drop the old
/// picture, so the device mockup would render one empty frame on a theme
/// toggle and `_assetForPin` one per pin. Deferring on that trade is
/// defensible; saying no mechanism exists was not, and sent the first reader
/// of #510 looking upstream.
/// `svg_load_failure_test.dart` asserts the behaviour so it stays known.
///
/// **A second case loses the record outright**, and it does not self-heal:
/// `vector_graphics`' `_handleError` returns without `setState` when the
/// element is gone, so a tile scrolled off or a dialog closed mid-load reports
/// nothing. A surface mounted once - a first-run screen, a one-off dialog
/// glyph - can therefore fail silently for good. "Once per label" is a ceiling,
/// not a guarantee that it is said at all.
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

  /// Tints the whole glyph through `BlendMode.srcIn`, the one mode every
  /// migrated site that tinted at all used - 22 of the 26. Null leaves the
  /// artwork's own colours alone, which is what the other four want: the device
  /// body, the recovery screen, and the remote's D-pad and back button.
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
        recordSvgLoadFailure(
          label: asset,
          bundled: true,
          error: error,
          stack: stack,
        );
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
