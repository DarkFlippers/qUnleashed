import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// Draws [child] smaller when it does not fit the width, and never larger.
///
/// For the app's own words where there is little room. A label made for the
/// English is too long in some language: cut at the end it says less, and
/// wrapped in a narrow place it breaks in the middle of a word. #740.
///
/// [FitText.line] keeps the text on one line. [FitText.words] lets it wrap, and
/// makes it smaller only when its longest word is wider than the place.
///
/// The app's own words are never so long that they get too small to read. A name
/// from elsewhere can be, so for one give [minScale] and a text with one line
/// and an ellipsis: below that size it is cut after all.
///
/// A `FittedBox` does the first and not the second, since it lets its child be
/// as wide as it likes. Neither needs a `LayoutBuilder`, which would fail under
/// an `IntrinsicHeight` and in a dialog.
class FitText extends SingleChildRenderObjectWidget {
  const FitText.line({
    super.key,
    this.alignment = AlignmentDirectional.centerStart,
    this.minScale = 0,
    required Widget super.child,
  }) : wraps = false;

  const FitText.words({
    super.key,
    this.alignment = AlignmentDirectional.centerStart,
    required Widget super.child,
  }) : wraps = true,
       minScale = 0;

  final bool wraps;

  /// How small the text may be drawn, 1 for as it is.
  final double minScale;

  /// Where the text goes when its place is larger than it.
  final AlignmentGeometry alignment;

  @override
  RenderFitText createRenderObject(BuildContext context) => RenderFitText(
    wraps: wraps,
    minScale: minScale,
    alignment: alignment.resolve(Directionality.maybeOf(context)),
  );

  @override
  void updateRenderObject(BuildContext context, RenderFitText renderObject) {
    renderObject
      ..wraps = wraps
      ..minScale = minScale
      ..alignment = alignment.resolve(Directionality.maybeOf(context));
  }
}

class RenderFitText extends RenderProxyBox {
  RenderFitText({
    required this._wraps,
    required this._minScale,
    required this._alignment,
  });

  bool get wraps => _wraps;
  bool _wraps;
  set wraps(bool value) {
    if (value == _wraps) return;
    _wraps = value;
    markNeedsLayout();
  }

  double get minScale => _minScale;
  double _minScale;
  set minScale(double value) {
    if (value == _minScale) return;
    _minScale = value;
    markNeedsLayout();
  }

  Alignment get alignment => _alignment;
  Alignment _alignment;
  set alignment(Alignment value) {
    if (value == _alignment) return;
    _alignment = value;
    markNeedsLayout();
  }

  /// How large the child is drawn, 1 for as it is.
  double get scale => _scale;
  double _scale = 1;

  Offset _offset = Offset.zero;

  /// The width the child is laid out in to fill [width] once it is scaled.
  double _childWidth(double width) {
    if (!width.isFinite) return width;
    final needed = _wraps
        ? child!.getMinIntrinsicWidth(double.infinity)
        : child!.getMaxIntrinsicWidth(double.infinity);
    final widest = _minScale > 0 ? width / _minScale : double.infinity;
    return math.max(width, math.min(needed, widest));
  }

  double _scaleFor(double width, double childWidth) =>
      childWidth > width ? width / childWidth : 1;

  @override
  double computeMinIntrinsicHeight(double width) => _heightFor(width);

  @override
  double computeMaxIntrinsicHeight(double width) => _heightFor(width);

  double _heightFor(double width) {
    if (child == null) return 0;
    final childWidth = _childWidth(width);
    return child!.getMaxIntrinsicHeight(childWidth) *
        _scaleFor(width, childWidth);
  }

  @override
  Size computeDryLayout(BoxConstraints constraints) {
    if (child == null) return constraints.smallest;
    final childWidth = _childWidth(constraints.maxWidth);
    return constraints.constrain(
      child!.getDryLayout(BoxConstraints(maxWidth: childWidth)) *
          _scaleFor(constraints.maxWidth, childWidth),
    );
  }

  @override
  double? computeDryBaseline(
    BoxConstraints constraints,
    TextBaseline baseline,
  ) {
    if (child == null) return null;
    final childWidth = _childWidth(constraints.maxWidth);
    final inner = BoxConstraints(maxWidth: childWidth);
    final scale = _scaleFor(constraints.maxWidth, childWidth);
    final distance = child!.getDryBaseline(inner, baseline);
    if (distance == null) return null;
    final drawn = child!.getDryLayout(inner) * scale;
    final free = constraints.constrain(drawn) - drawn as Offset;
    return distance * scale + _alignment.alongOffset(free).dy;
  }

  @override
  double? computeDistanceToActualBaseline(TextBaseline baseline) {
    final distance = child?.getDistanceToActualBaseline(baseline);
    return distance == null ? null : distance * _scale + _offset.dy;
  }

  @override
  void performLayout() {
    if (child == null) {
      size = constraints.smallest;
      return;
    }
    final childWidth = _childWidth(constraints.maxWidth);
    _scale = _scaleFor(constraints.maxWidth, childWidth);
    child!.layout(BoxConstraints(maxWidth: childWidth), parentUsesSize: true);
    final drawn = child!.size * _scale;
    size = constraints.constrain(drawn);
    _offset = _alignment.alongOffset(size - drawn as Offset);
  }

  Matrix4 get _transform =>
      Matrix4.translationValues(_offset.dx, _offset.dy, 0)
        ..scaleByDouble(_scale, _scale, 1, 1);

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) =>
      transform.multiply(_transform);

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      result.addWithPaintTransform(
        transform: _transform,
        position: position,
        hitTest: (result, position) =>
            super.hitTestChildren(result, position: position),
      );

  @override
  void paint(PaintingContext context, Offset offset) {
    if (child == null) return;
    if (_scale == 1) {
      layer = null;
      context.paintChild(child!, offset + _offset);
      return;
    }
    layer = context.pushTransform(
      needsCompositing,
      offset,
      _transform,
      super.paint,
      oldLayer: layer as TransformLayer?,
    );
  }
}

/// The width of a column of labels beside their values: [base] at the default
/// text size, and wider with larger text, up to half as much again so that the
/// values keep their room.
///
/// It grows as the labels do, which are [fontSize]. Android 14 and later make
/// large text larger by less than small text, so to scale [base] itself, which
/// is no font size, would leave it as it is.
double labelColumnWidth(
  BuildContext context,
  double base, {
  required double fontSize,
}) {
  final growth = MediaQuery.textScalerOf(context).scale(fontSize) / fontSize;
  return base * growth.clamp(1, 1.5);
}
