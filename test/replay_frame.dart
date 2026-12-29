/// What a screen recording hides of what is pumped, worked out by the SDK's
/// own masking code from the rules `telemetry/options.dart` installs.
///
/// `telemetry_lifecycle_test.dart` pins which rules there are; this is what
/// they come to over real widgets. The members it reaches for are internal to
/// the SDK, so a bump may move them: that is a compile error here, not a mask
/// that quietly stops matching.
library;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/services/build_identity.dart';
import 'package:qunleashed/services/telemetry/options.dart';
import 'package:qunleashed/services/telemetry/plan.dart';
import 'package:sentry_flutter/sentry_flutter.dart';
// ignore: implementation_imports
import 'package:sentry_flutter/src/screen_capture/widget_filter.dart';

import 'app_update_fakes.dart' show fakeStamp;

/// Goes around everything pumped, as `SentryWidget` does in the app: the
/// recorder photographs the repaint boundary at the top.
class ReplayFrame extends StatelessWidget {
  const ReplayFrame({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => RepaintBoundary(child: child);
}

/// The rectangles painted over a frame recorded now.
List<Rect> replayMasks(WidgetTester tester) {
  final options = SentryFlutterOptions();
  configureOptions(
    options,
    TelemetryPlan(
      dsn: 'https://key@o1.ingest.de.sentry.io/2',
      consent: true,
      shareReplay: true,
      stamp: fakeStamp('0.0.0', '1', BuildChannel.local),
    ),
  );
  final frame = find.byType(ReplayFrame);
  // ignore: invalid_use_of_internal_member
  final filter = WidgetFilter(
    // ignore: invalid_use_of_internal_member
    options.privacy.buildMaskingConfig(options.runtimeChecker),
  );
  // ignore: invalid_use_of_internal_member
  filter.obscure(
    root: tester.renderObject<RenderRepaintBoundary>(frame),
    context: tester.element(frame),
    // ignore: invalid_use_of_internal_member
    colorScheme: const WidgetFilterColorScheme(
      defaultMask: Colors.black,
      defaultTextMask: Colors.black,
      background: Colors.white,
    ),
  );
  // ignore: invalid_use_of_internal_member
  return [for (final item in filter.items) item.bounds];
}

/// Whether [mask] reaches over the whole of [rect].
bool covers(Rect mask, Rect rect) =>
    mask.expandToInclude(rect.deflate(0.5)) == mask;

/// Every widget [finder] finds is under one mask, the whole of it.
void expectHidden(WidgetTester tester, Finder finder) {
  final masks = replayMasks(tester);
  final found = finder.evaluate().length;
  expect(found, isPositive, reason: 'nothing found by $finder');
  for (var i = 0; i < found; i++) {
    final rect = tester.getRect(finder.at(i));
    expect(
      masks.any((mask) => covers(mask, rect)),
      isTrue,
      reason: '$finder at $rect shows; masks: $masks',
    );
  }
}

/// No widget [finder] finds has a mask over any of it.
void expectShown(WidgetTester tester, Finder finder) {
  final masks = replayMasks(tester);
  final found = finder.evaluate().length;
  expect(found, isPositive, reason: 'nothing found by $finder');
  for (var i = 0; i < found; i++) {
    final rect = tester.getRect(finder.at(i));
    expect(
      [
        for (final mask in masks)
          if (mask.overlaps(rect)) mask,
      ],
      isEmpty,
      reason: '$finder at $rect is under a mask',
    );
  }
}
