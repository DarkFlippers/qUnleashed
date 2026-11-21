import 'package:flutter/material.dart';

import 'screenshot_frame.dart';
import 'screenshots_viewer.dart';

/// A horizontal row of an app's screenshots, each opening the viewer at
/// itself: the card's small strip and the detail page's larger one.
class ScreenshotsStrip extends StatelessWidget {
  const ScreenshotsStrip({
    super.key,
    required this.screenshots,
    required this.title,
    required this.height,
    required this.gap,
    this.physics,
  });

  final List<String> screenshots;

  /// The viewer's title: the app's name.
  final String title;
  final double height;
  final double gap;
  final ScrollPhysics? physics;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: height,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        physics: physics,
        itemCount: screenshots.length,
        separatorBuilder: (_, _) => SizedBox(width: gap),
        itemBuilder: (context, i) => GestureDetector(
          onTap: () => ScreenshotsViewer.open(
            context,
            screenshots: screenshots,
            initialIndex: i,
            title: title,
          ),
          child: ScreenshotFrame(url: screenshots[i]),
        ),
      ),
    );
  }
}
