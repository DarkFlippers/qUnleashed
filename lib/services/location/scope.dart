import 'package:flutter/widgets.dart';

import 'position_feed.dart';

/// Hands the app's one [PositionFeed] to the pages that show the phone's
/// position.
///
/// `PermissionScope`'s shape, for its reasons: built once at the composition
/// root and handed down rather than reached for through a static
/// ([0002](../../../docs/adr/0002-dependencies-are-passed-in.md)), and a scope
/// because the map is reached through `AppRoute.archiveMap`, which is
/// registered with no arguments ([0006](../../../docs/adr/0006-navigation.md)).
///
/// A plain `InheritedWidget`: the feed is the same object for the life of the
/// app, so there is nothing to rebuild a dependant for.
class PositionFeedScope extends InheritedWidget {
  const PositionFeedScope({
    super.key,
    required this.feed,
    required super.child,
  });

  final PositionFeed feed;

  /// The feed. Asserts rather than returning null: every caller is below
  /// `MaterialApp.builder`, and a missing scope is a wiring mistake.
  static PositionFeed of(BuildContext context) {
    final scope = context.getInheritedWidgetOfExactType<PositionFeedScope>();
    assert(scope != null, 'No PositionFeedScope above this widget');
    return scope!.feed;
  }

  /// Never: [of] registers no dependants.
  @override
  bool updateShouldNotify(PositionFeedScope oldWidget) => false;
}
