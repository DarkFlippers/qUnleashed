// When the map's location picker moves by itself (#620).
//
// The picker opens on whatever position it sees first, which is usually the
// platform's cached one. Before this it centred there once and never again,
// so opening the picker and tapping Save could write a position hours old;
// and a first fix that landed after a drag moved the map back. The cases
// below pin the rule that replaced both: follow the position until the map is
// touched, and let the go-to-my-location button start following again.
//
// The page only asks `cameraFor` on every change and moves when it gets an
// answer, so the rule is tested here rather than through a FlutterMap.
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:qunleashed/pages/archive/map/pick_follow.dart';

const _cached = LatLng(50.0, 30.0);
const _fresh = LatLng(50.001, 30.002);

void main() {
  group('a file with no coordinates', () {
    test('moves to the cached position and on to the fresh one', () {
      final follow = PickFollow(following: true);

      expect(follow.cameraFor(_cached, accuracyMeters: 20)?.center, _cached);
      expect(follow.cameraFor(_fresh, accuracyMeters: 20)?.center, _fresh);
    });

    test('waits for a first fix without giving up', () {
      final follow = PickFollow(following: true);

      expect(follow.cameraFor(null), isNull);
      expect(follow.cameraFor(_fresh, accuracyMeters: 20)?.center, _fresh);
    });

    test('stays where the map was dragged', () {
      final follow = PickFollow(following: true)
        ..cameraFor(_cached, accuracyMeters: 20)
        ..stop();

      expect(follow.cameraFor(_fresh, accuracyMeters: 20), isNull);
      expect(follow.following, isFalse);
    });

    // Every rebuild of the page asks, and most have nothing to do with the
    // position: the pins loading, a tile source change, a status update.
    test('does not move again for the camera it already moved to', () {
      final follow = PickFollow(following: true);

      expect(follow.cameraFor(_fresh, accuracyMeters: 20), isNotNull);
      expect(follow.cameraFor(_fresh, accuracyMeters: 20), isNull);
    });

    test('zooms in when the same position gets more accurate', () {
      final follow = PickFollow(following: true);

      expect(follow.cameraFor(_fresh, accuracyMeters: 300)?.zoom, 14);
      expect(follow.cameraFor(_fresh, accuracyMeters: 20)?.zoom, 17);
    });
  });

  test('a pin with saved coordinates does not move by itself', () {
    expect(
      PickFollow(following: false).cameraFor(_fresh, accuracyMeters: 20),
      isNull,
    );
  });

  group('the go-to-my-location button', () {
    test('follows again after a drag', () {
      final follow = PickFollow(following: true)
        ..cameraFor(_cached, accuracyMeters: 20)
        ..stop()
        ..start();

      expect(follow.cameraFor(_fresh, accuracyMeters: 20)?.center, _fresh);
      expect(follow.following, isTrue);
    });

    // The map has been dragged away from that position since, so the answer
    // that was already applied is the one the user is asking for again.
    test('moves back to a position it already moved to once', () {
      final follow = PickFollow(following: true)
        ..cameraFor(_fresh, accuracyMeters: 20)
        ..stop()
        ..start();

      expect(follow.cameraFor(_fresh, accuracyMeters: 20)?.center, _fresh);
    });

    test('moves a pin with saved coordinates too', () {
      final follow = PickFollow(following: false)..start();

      expect(follow.cameraFor(_fresh, accuracyMeters: 20)?.center, _fresh);
    });
  });

  group('the zoom for a fix', () {
    test('is closer the more accurate the fix, band by band', () {
      const meters = <double>[5, 30, 31, 100, 101, 500, 501, 2000, 2001, 5e4];

      expect(meters.map(PickFollow.zoomForAccuracy), [
        17,
        17,
        16,
        16,
        14,
        14,
        12,
        12,
        10,
        10,
      ]);
    });

    // Android reports 0 for a fix with no accuracy and iOS a negative number.
    // Neither is a fix to the centimetre, so neither earns street level.
    test('is the middle band when the platform reports none', () {
      expect([null, 0.0, -1.0, double.nan].map(PickFollow.zoomForAccuracy), [
        16,
        16,
        16,
        16,
      ]);
    });
  });
}
