import 'package:latlong2/latlong.dart';

import '../../../components/archive/models/pin.dart';

/// A place the location picker should move its camera to.
typedef PickCamera = ({LatLng center, double zoom});

/// When the location picker moves the map by itself, and where to.
///
/// The picker follows the user's position until the map is moved by hand.
/// Following is what lets a fresh fix replace the first position the picker
/// sees, which is usually the platform's cached one and can be hours old. A
/// drag or a pinch stops it, and so does Save; the picker's go-to-my-location
/// button starts it again.
///
/// Kept out of the page so the rule can be tested without a map: the page
/// passes on every camera move and asks [cameraFor] on every change, and moves
/// when it gets an answer.
class PickFollow {
  PickFollow({required this._following});

  /// Follows unless the file has both coordinates. A pin that has them opens
  /// on them and stays there until the button is tapped: following the user
  /// would move the map off them, and Save would write the user's position
  /// instead.
  PickFollow.forTarget(MapPickTarget? target)
    : _following = !(target?.hasCoordinates ?? false);

  bool _following;
  PickCamera? _applied;

  bool get following => _following;

  /// Saving began: leave the map where it is.
  void stop() => _following = false;

  /// Follow again, and move even to a position already moved to once: the map
  /// may have been dragged away from it since.
  void start() {
    _following = true;
    _applied = null;
  }

  /// The camera moved. Only a move by hand stops following, because the
  /// picker's own moves arrive here too. True when this move stopped it.
  bool cameraMoved({required bool byGesture}) {
    if (!byGesture || !_following) return false;
    _following = false;
    return true;
  }

  /// The camera for the user's position [fix], or null to leave the map
  /// alone: when not following, with no fix yet, or when the answer would be
  /// the one already applied. That last case spares a redundant move on the
  /// many notifications that have nothing to do with the position.
  PickCamera? cameraFor(LatLng? fix, {double? accuracyMeters}) {
    if (!_following || fix == null) return null;
    final camera = (center: fix, zoom: zoomForAccuracy(accuracyMeters));
    if (camera == _applied) return null;
    _applied = camera;
    return camera;
  }

  /// The zoom at which a fix's uncertainty fits well inside a phone-wide map,
  /// instead of street level making a rough guess look exact.
  ///
  /// At 50° latitude a 400-pixel-wide map covers about 300 m at zoom 17, and
  /// each step out doubles that, so every band but the last keeps the
  /// uncertainty's diameter under half the width there. A platform that
  /// reports no accuracy (Android's 0, iOS's negative) gets 16, as a 100 m fix
  /// does.
  static double zoomForAccuracy(double? meters) {
    if (meters == null || !meters.isFinite || meters <= 0) return 16;
    if (meters <= 30) return 17;
    if (meters <= 100) return 16;
    if (meters <= 500) return 14;
    if (meters <= 2000) return 12;
    return 10;
  }
}
