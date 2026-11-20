import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/codec/bm.dart';
import 'package:qunleashed/components/flipper_screen_animation.dart';

/// An animation's frames are asked for together and drawn in their order.
///
/// On the network source each read is a round trip, so reading one frame
/// after another kept an animation of a few dozen frames on its first one for
/// most of ten seconds.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const white = 0xFFFFFFFF;
  const black = 0xFF000000;

  /// A frame whose first row starts with the bits of `id + 1`, so the image
  /// says which file it came from.
  Uint8List frameFile(int id) {
    final xbm = Uint8List(kBmWidth * kBmHeight ~/ 8);
    xbm[0] = id + 1;
    return BmCodec.encodeBmUncompressed(xbm);
  }

  /// Which [frameFile] an image was drawn from.
  Future<int> idOf(ui.Image image) async {
    final rgba = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    var bits = 0;
    for (var x = 0; x < 8; x++) {
      if (rgba.getUint8(x * 4) == 0xFF) bits |= 1 << x;
    }
    return bits - 1;
  }

  test('every frame is read at once, and they are drawn in order', () async {
    // Frame 3 is missing; 0 and 1 come round twice.
    const order = [0, 1, 2, 1, 0, 3];
    final asked = <String>[];
    final pending = <String, Completer<Uint8List?>>{};
    Future<Uint8List?> read(String name) {
      asked.add(name);
      return (pending[name] = Completer<Uint8List?>()).future;
    }

    final firsts = <ui.Image>[];
    var done = false;
    final loading = loadScreenAnimationFrames(
      read,
      order: order,
      fg: white,
      bg: black,
      onFirst: firsts.add,
    ).whenComplete(() => done = true);
    await pumpEventQueue();

    // All of them asked for, once each and in order, before any answered.
    expect(asked, ['frame_0.bm', 'frame_1.bm', 'frame_2.bm', 'frame_3.bm']);

    // Answered last to first.
    pending['frame_3.bm']!.complete(null);
    for (final id in [2, 1]) {
      pending['frame_$id.bm']!.complete(frameFile(id));
    }
    await pumpEventQueue();
    expect(firsts, isEmpty, reason: 'frame 0 has not arrived');
    expect(done, isFalse);

    pending['frame_0.bm']!.complete(frameFile(0));
    final frames = await loading;

    expect(asked, hasLength(4), reason: 'a repeated frame is read once');
    expect(firsts, hasLength(1));
    expect(firsts.single, same(frames.first));
    expect(await idOf(firsts.single), 0);
    expect([for (final f in frames) await idOf(f)], [0, 1, 2, 1, 0]);
    expect(frames[3], same(frames[1]));
    expect(frames[4], same(frames[0]));

    for (final f in frames.toSet()) {
      f.dispose();
    }
  });

  test('a load nobody wants any more stops drawing', () async {
    var wanted = true;
    final pending = <String, Completer<Uint8List?>>{};
    Future<Uint8List?> read(String name) =>
        (pending[name] = Completer<Uint8List?>()).future;

    final firsts = <ui.Image>[];
    final loading = loadScreenAnimationFrames(
      read,
      order: const [0, 1, 2],
      fg: white,
      bg: black,
      wanted: () => wanted,
      onFirst: (first) {
        firsts.add(first);
        wanted = false;
      },
    );
    await pumpEventQueue();
    for (final id in [2, 1, 0]) {
      pending['frame_$id.bm']!.complete(frameFile(id));
    }

    final frames = await loading;
    expect(frames, hasLength(1));
    expect(firsts.single, same(frames.single));
    frames.single.dispose();
  });
}
