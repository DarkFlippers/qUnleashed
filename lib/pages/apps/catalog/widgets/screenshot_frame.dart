import 'package:flutter/material.dart';

import '../../../../theme/theme.dart';
import '../../../../components/remote_image.dart';

class ScreenshotFrame extends StatelessWidget {
  const ScreenshotFrame({
    super.key,
    this.url,
    this.child,
    this.aspectRatio = 256 / 128,
    this.borderColor = Colors.black,
    this.borderWidth = 2,
    this.innerPadding = 4,
    this.borderRadius = 6,
  }) : assert(url != null || child != null);

  /// The screenshot shown when there is no [child].
  final String? url;

  /// Shown inside the frame in place of the screenshot at [url].
  final Widget? child;
  final double aspectRatio;
  final Color borderColor;
  final double borderWidth;
  final double innerPadding;
  final double borderRadius;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final bg = colors.isDark ? colors.screenBackground : colors.accent;
    return Container(
      decoration: BoxDecoration(
        color: bg,
        border: Border.all(color: borderColor, width: borderWidth),
        borderRadius: BorderRadius.circular(borderRadius),
      ),
      padding: EdgeInsets.all(innerPadding),
      child: AspectRatio(
        aspectRatio: aspectRatio,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(borderRadius - 2),
          child: child ?? FlipperRemoteImage(url: url!, fit: BoxFit.contain),
        ),
      ),
    );
  }
}
