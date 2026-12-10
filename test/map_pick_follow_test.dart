// When the map's location picker moves by itself (#620).
//
// The picker opens on whatever position it sees first, which is usually the
// platform's cached one. Before this it centred there once and never again,
// so opening the picker and tapping Save could write a position hours old;
// and a first fix that landed after a drag moved the map away from where it
// had been dragged. The cases below pin the rule that replaced both: follow
// the position until the map is moved by hand, and let the go-to-my-location
// button start following again.
//
// The page passes on every camera move and asks `cameraFor` on every change,
// so the rule is tested here rather than through a FlutterMap.
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:qunleashed/components/archive/models/pin.dart';
import 'package:qunleashed/pages/archive/map/pick_follow.dart';

const _cached = LatLng(50.0, 30.0);
const _fresh = LatLng(50.001, 30.002);

MapPickTarget _target({double? latitude, double? longitude}) => MapPickTarget(
  localPath: 'gate.sub',
  displayName: 'gate',
  initialLatitude: latitude,
  initialLongitude: longitude,
);

void main() {
  group('the picker opened for', () {
    test('a file with no coordinates follows the user', () {
      expect(PickFollow.forTarget(_target()).following, isTrue);
    });

    // Following here would move the map off the saved place, and Save would
    // then write the user's position into the file.
    test('a pin with saved coordinates stays on them', () {
      final follow = PickFollow.forTarget(_target(latitude: 1, longitude: 2));

      expect(follow.following, isFalse);
      expect(follow.cameraFor(_fresh, accuracyMeters: 20), isNull);
    });

    // One coordinate without the other is no place to open on: the map falls
    // back to the user's position, so following it is what keeps that
    // position current.
    test('a file with only one coordinate follows the user', () {
      expect(PickFollow.forTarget(_target(latitude: 1)).following, isTrue);
      expect(PickFollow.forTarget(_target(longitude: 2)).following, isTrue);
    });
  });

  group('while following', () {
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

    // The controller and the map settings announce changes that have nothing
    // to do with the position - the pins loading, a status, a tile source -
    // and each one asks again.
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

  group('a camera move', () {
    test('by hand stops following, and says so once', () {
      final follow = PickFollow(following: true)
        ..cameraFor(_cached, accuracyMeters: 20);

      expect(follow.cameraMoved(byGesture: true), isTrue);
      expect(follow.cameraMoved(byGesture: true), isFalse);
      expect(follow.cameraFor(_fresh, accuracyMeters: 20), isNull);
    });

    // The picker's own move to a fix arrives as a camera move too. Taking it
    // for a drag would end following on the cached position, and the fresh
    // fix would not be applied until the button is tapped.
    test('the picker made itself keeps following', () {
      final follow = PickFollow(following: true)
        ..cameraFor(_cached, accuracyMeters: 20);

      expect(follow.cameraMoved(byGesture: false), isFalse);
      expect(follow.cameraFor(_fresh, accuracyMeters: 20)?.center, _fresh);
    });
  });

  test('stop(), which Save calls, ends following', () {
    final follow = PickFollow(following: true)..stop();

    expect(follow.following, isFalse);
    expect(follow.cameraFor(_fresh, accuracyMeters: 20), isNull);
  });

  group('start(), which the go-to-my-location button calls,', () {
    test('follows again after a drag', () {
      final follow = PickFollow(following: true)
        ..cameraFor(_cached, accuracyMeters: 20)
        ..cameraMoved(byGesture: true)
        ..start();

      expect(follow.cameraFor(_fresh, accuracyMeters: 20)?.center, _fresh);
      expect(follow.following, isTrue);
    });

    // The map has been dragged away from that position since, so the answer
    // that was already applied is the one the user is asking for again.
    test('moves back to a position it already moved to once', () {
      final follow = PickFollow(following: true)
        ..cameraFor(_fresh, accuracyMeters: 20)
        ..cameraMoved(byGesture: true)
        ..start();

      expect(follow.cameraFor(_fresh, accuracyMeters: 20)?.center, _fresh);
    });

    test('moves a pin with saved coordinates too', () {
      final follow = PickFollow.forTarget(_target(latitude: 1, longitude: 2))
        ..start();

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
    test('is the one for a 100 m fix when the platform reports none', () {
      expect([null, 0.0, -1.0, double.nan].map(PickFollow.zoomForAccuracy), [
        16,
        16,
        16,
        16,
      ]);
    });
  });
}
