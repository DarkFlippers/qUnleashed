import 'dart:async';
import 'dart:collection';
import 'dart:io' as io;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../services/http/app_http.dart';
import '../theme/theme.dart';
import 'icon.dart';

/// LRU cache of fetched SVG bytes keyed by URL, with in-flight request
/// deduplication so a grid mounting many tiles with the same icon issues a
/// single download.
class _SvgBytesCache {
  static const int _maxEntries = 128;
  static final LinkedHashMap<String, Uint8List> _cache = LinkedHashMap();
  static final Map<String, Future<Uint8List?>> _inFlight = {};

  static Future<Uint8List?> fetch(String url) {
    final cached = _cache.remove(url);
    if (cached != null) {
      _cache[url] = cached;
      return Future.value(cached);
    }
    return _inFlight.putIfAbsent(url, () => _download(url));
  }

  static Future<Uint8List?> _download(String url) async {
    try {
      final bytes = await AppHttp.getBytes(
        Uri.parse(url),
        headers: {io.HttpHeaders.acceptHeader: 'image/svg+xml,*/*'},
      );
      _cache[url] = bytes;
      while (_cache.length > _maxEntries) {
        _cache.remove(_cache.keys.first);
      }
      return bytes;
    } catch (_) {
      return null;
    } finally {
      // Not an operation: remove() hands back this future once putIfAbsent
      // has stored it, so awaiting it here could not return. On the one path
      // that reaches here first - Uri.parse throwing before the body's first
      // await - it removes nothing instead, which is a pre-existing wrinkle
      // this only wraps.
      unawaited(_inFlight.remove(url));
    }
  }
}

/// Puts [bytes] in the fetched-SVG cache under [url], for the test suite.
///
/// [SafeNetworkSvg] fetches in `initState`, and real socket I/O does not
/// progress inside `testWidgets`' fake-async zone: a case that serves bytes
/// over a loopback server never settles, and the only ways round it are
/// `runAsync` with a fixed delay or a poll, both of which make the timing
/// load-bearing. Priming the cache takes the network out of the case
/// altogether - `fetch` answers from `_cache` without touching `AppHttp` - so
/// what is left under test is the parse and the `errorBuilder`, which is the
/// part worth pinning.
///
/// Pair it with [debugForgetSvgBytes] in an `addTearDown`: this writes into a
/// static that nothing resets by itself, so a case that does not clear up
/// hands its bytes to the next one.
///
/// Unlike `debugForgetRecordedIconFailures`, which `flutter_test_config.dart`
/// runs before every test, this is per-file and has to be asked for. That is
/// the weaker arrangement of the two and it is deliberate: a global reset
/// would mean every test paying for a cache almost none of them touch.
@visibleForTesting
void debugPrimeSvgBytes(String url, Uint8List bytes) =>
    _SvgBytesCache._cache[url] = bytes;

/// Empties the fetched-SVG caches, for the test suite.
///
/// **Both of them**, and the in-flight map is the one that matters. A
/// `testWidgets` case that mounts [SafeNetworkSvg] on a URL nobody primed
/// starts a real download, and real socket I/O does not progress inside the
/// fake-async zone - so `_download`'s `finally` never runs and the entry
/// stays. A later test on that same URL then joins a future that can never
/// complete and hangs to the `pumpAndSettle` timeout, which is the ten-minute
/// failure `remote_svg_failure_test.dart`'s header describes hitting once
/// already.
@visibleForTesting
void debugForgetSvgBytes() {
  _SvgBytesCache._cache.clear();
  _SvgBytesCache._inFlight.clear();
}

/// Fetches an SVG from a URL with proper error handling.
/// Unlike [SvgPicture.network], exceptions (HandshakeException, ClientException)
/// are caught and a [placeholder] is shown instead of propagating as unhandled errors.
class SafeNetworkSvg extends StatefulWidget {
  const SafeNetworkSvg({
    super.key,
    required this.url,
    this.width,
    this.height,
    this.fit = BoxFit.contain,
    this.colorFilter,
    this.placeholder,
    this.semanticsLabel,
  });

  final String url;
  final double? width;
  final double? height;
  final BoxFit fit;
  final ColorFilter? colorFilter;
  final Widget? placeholder;
  final String? semanticsLabel;

  @override
  State<SafeNetworkSvg> createState() => _SafeNetworkSvgState();
}

class _SafeNetworkSvgState extends State<SafeNetworkSvg> {
  late Future<Uint8List?> _future;

  @override
  void initState() {
    super.initState();
    _future = _SvgBytesCache.fetch(widget.url);
  }

  @override
  void didUpdateWidget(SafeNetworkSvg oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url != widget.url) {
      _future = _SvgBytesCache.fetch(widget.url);
    }
  }

  @override
  Widget build(BuildContext context) {
    final fallback =
        widget.placeholder ??
        SizedBox(width: widget.width, height: widget.height);
    return FutureBuilder<Uint8List?>(
      future: _future,
      builder: (context, snap) {
        final bytes = snap.data;
        if (bytes == null) return fallback;
        return SvgPicture.memory(
          bytes,
          width: widget.width,
          height: widget.height,
          fit: widget.fit,
          colorFilter: widget.colorFilter,
          semanticsLabel: widget.semanticsLabel,
          // The other half of this widget's promise. `_SvgBytesCache._download`
          // catches the *download* - which is what the doc comment above
          // describes - but bytes that arrive and will not parse fail inside
          // `vector_graphics`, and with no builder here that was stored in its
          // state and dropped: no placeholder, nothing recorded, in any build.
          // These bytes come off the network, so malformed is the likeliest
          // way this widget fails and was the only one with no fallback.
          //
          // `recordSvgLoadFailure` rather than a line here, for the bound it
          // carries: once per URL for the life of the process. A failed parse
          // is re-asked by every rebuild of every tile showing that icon, and
          // a grid shows many. #506.
          //
          // **The bad bytes stay in the cache, so the placeholder is sticky.**
          // `_download` keeps any 200 body and `fetch` answers from `_cache`
          // for that URL's whole LRU residency, and this builder is the only
          // place that learns the body was junk. So one 502 served as
          // `image/svg+xml` while a grid mounts pins the placeholder for the
          // life of the process, long after the server recovers - a navigation
          // away and back does not clear it. Evicting here would fix that and
          // would trade it for a re-download on every mount of a permanently
          // broken icon, which is a product call rather than a tidy-up, so it
          // is #511 and not this change. Stated because the old behaviour was
          // the same and nothing said so either.
          errorBuilder: (_, error, stack) {
            recordSvgLoadFailure(
              label: widget.url,
              // Not ours: a catalog serving something that is not an SVG is
              // not a packaging defect here, so this is kept and not alerted
              // on. The bundled callers in `icon.dart` pass true.
              bundled: false,
              error: error,
              stack: stack,
            );
            return fallback;
          },
        );
      },
    );
  }
}

/// Loads a raster image through [AppHttp], so its host is routed and failed
/// over exactly like the JSON that pointed at it.
///
/// `Image.network` opens its own client straight to the URL's host and knows
/// nothing about `ServerRouter`, which left catalog icons and screenshots on
/// the blocked original while the catalog itself was served by its mirror.
class AppHttpImage extends ImageProvider<AppHttpImage> {
  const AppHttpImage(this.url, {this.scale = 1.0});

  final String url;
  final double scale;

  @override
  Future<AppHttpImage> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture<AppHttpImage>(this);

  @override
  ImageStreamCompleter loadImage(
    AppHttpImage key,
    ImageDecoderCallback decode,
  ) {
    final chunkEvents = StreamController<ImageChunkEvent>();
    return MultiFrameImageStreamCompleter(
      codec: _loadAsync(chunkEvents, decode),
      chunkEvents: chunkEvents.stream,
      scale: key.scale,
      debugLabel: key.url,
    );
  }

  Future<ui.Codec> _loadAsync(
    StreamController<ImageChunkEvent> chunkEvents,
    ImageDecoderCallback decode,
  ) async {
    try {
      final uri = Uri.parse(url);
      final bytes = await AppHttp.getBytes(
        uri,
        onProgress: (received, total) {
          chunkEvents.add(
            ImageChunkEvent(
              cumulativeBytesLoaded: received,
              expectedTotalBytes: total,
            ),
          );
        },
      );
      if (bytes.isEmpty) {
        throw Exception('empty image: $uri');
      }
      return await decode(await ui.ImmutableBuffer.fromUint8List(bytes));
    } catch (_) {
      scheduleMicrotask(() => PaintingBinding.instance.imageCache.evict(this));
      rethrow;
    } finally {
      unawaited(
        chunkEvents.close().catchError((Object error, StackTrace stack) {
          FlutterError.reportError(
            FlutterErrorDetails(
              exception: error,
              stack: stack,
              library: 'qunleashed',
              context: ErrorDescription(
                'while closing chunk events for $url',
              ),
            ),
          );
        }),
      );
    }
  }

  @override
  bool operator ==(Object other) =>
      other is AppHttpImage && other.url == url && other.scale == scale;

  @override
  int get hashCode => Object.hash(url, scale);

  @override
  String toString() => 'AppHttpImage("$url", scale: $scale)';
}

class FlipperRemoteImage extends StatelessWidget {
  const FlipperRemoteImage({
    super.key,
    required this.url,
    this.fit = BoxFit.cover,
    this.pixelated = true,
    this.placeholderAsset = 'assets/pic/app/placeholder.svg',
    this.placeholderColor,
    this.tint,
  });

  final String url;
  final BoxFit fit;
  final bool pixelated;
  final String placeholderAsset;
  final Color? placeholderColor;

  /// Recolours the (monochrome) image to this colour, matching how tinted icon
  /// badges render a glyph elsewhere. Leave null to show the image as-is.
  final Color? tint;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final placeholderTint = placeholderColor ?? tint ?? colors.textMuted;

    if (url.isEmpty) {
      return _placeholder(placeholderTint);
    }

    final colorFilter = tint == null
        ? null
        : ColorFilter.mode(tint!, BlendMode.srcIn);

    final isSvg = url.toLowerCase().endsWith('.svg');
    if (isSvg) {
      return SafeNetworkSvg(
        url: url,
        fit: fit,
        colorFilter: colorFilter,
        placeholder: _placeholder(placeholderTint),
      );
    }

    final image = Image(
      image: AppHttpImage(url),
      fit: fit,
      filterQuality: pixelated ? FilterQuality.none : FilterQuality.medium,
      gaplessPlayback: true,
      loadingBuilder: (context, child, progress) {
        if (progress == null) return child;
        return _placeholder(placeholderTint);
      },
      errorBuilder: (_, _, _) => _placeholder(placeholderTint),
    );
    if (colorFilter == null) return image;
    return ColorFiltered(colorFilter: colorFilter, child: image);
  }

  Widget _placeholder(Color tint) {
    return Center(
      child: QSvg(placeholderAsset, color: tint, width: 28, height: 28),
    );
  }
}
