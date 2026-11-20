import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/apps/data/models/plan.dart';

/// Reading an animation's install plan.
///
/// A plan file used to read a missing field as a blank: no checksum skipped
/// the check after download, and no device path threw a RangeError halfway
/// through the upload, with the files before it already on the device. An
/// entry missing either now refuses the whole plan before anything moves.
void main() {
  Map<String, dynamic> file(String name) => {
    'device_path': '/ext/dolphin/dance/$name',
    'uri': 'https://catalog.test/file/$name',
    'size': 1,
    'sha256': 'AB${'0' * 62}',
  };

  Map<String, dynamic> plan(List<Object?> files) => {
    'files': files,
    'manifest_merge': {
      'path': '/ext/dolphin/manifest.txt',
      'entry': {'name': 'dance'},
    },
  };

  Matcher refusedFor(String what) => throwsA(
    isA<FormatException>().having((e) => e.message, 'message', contains(what)),
  );

  test('a valid plan reads every file', () {
    final read = InstallPlan.fromJson(
      plan([file('meta.txt'), file('frame_0.bm')]),
    );

    expect(read.files.map((f) => f.devicePath), [
      '/ext/dolphin/dance/meta.txt',
      '/ext/dolphin/dance/frame_0.bm',
    ]);
    expect(read.files.first.sha256, 'ab${'0' * 62}');
    expect(read.entry?.name, 'dance');
  });

  test('a file without a sha256 refuses the plan', () {
    expect(
      () => InstallPlan.fromJson(
        plan([file('meta.txt'), file('frame_0.bm')..remove('sha256')]),
      ),
      refusedFor('#1 (/ext/dolphin/dance/frame_0.bm): missing sha256'),
    );
  });

  test('a file without a device_path refuses the plan', () {
    expect(
      () => InstallPlan.fromJson(
        plan([file('meta.txt')..remove('device_path'), file('frame_0.bm')]),
      ),
      refusedFor('#0: missing device_path'),
    );
  });

  test('a device_path with no directory refuses the plan', () {
    expect(
      () => InstallPlan.fromJson(
        plan([file('meta.txt')..['device_path'] = '/meta.txt']),
      ),
      refusedFor('device_path has no directory'),
    );
  });

  test('a file without a uri refuses the plan', () {
    expect(
      () => InstallPlan.fromJson(plan([file('meta.txt')..['uri'] = ' '])),
      refusedFor('missing uri'),
    );
  });

  test('an entry that is not an object refuses the plan', () {
    expect(
      () => InstallPlan.fromJson(plan([file('meta.txt'), 'frame_0.bm'])),
      refusedFor('#1 is not an object'),
    );
  });
}
