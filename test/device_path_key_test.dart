import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/path.dart';

void main() {
  // One file under two names: `/int` by the firmware's `storage_process_alias`,
  // `/any` by `storage_get_data`, and a card that is blind to case.
  for (final (a, b) in [
    ('/ext/a.txt', '/ext/A.TXT'),
    ('/any/a.txt', '/ext/a.txt'),
    ('/int/a.txt', '/ext/.int/a.txt'),
    ('/int', '/ext/.int'),
    ('/int/', '/ext/.int/'),
    ('/any/.int/a.txt', '/int/a.txt'),
  ]) {
    test('$a and $b are one file', () {
      expect(devicePathKey(a), devicePathKey(b));
    });
  }

  for (final (a, b) in [
    ('/ext/a.txt', '/ext/b.txt'),
    ('/anyway/a.txt', '/extway/a.txt'),
    ('/ext/int/a.txt', '/ext/.int/a.txt'),
    ('/int/a.txt', '/ext/a.txt'),
  ]) {
    test('$a and $b are two', () {
      expect(devicePathKey(a), isNot(devicePathKey(b)));
    });
  }

  // Older firmware keeps `/int` on a storage of its own, so the modern alias
  // must not merge it with `/ext/.int` there.
  test('/int is separate from /ext/.int on legacy firmware', () {
    expect(
      devicePathKey('/int/a.txt', legacyInternal: true),
      isNot(devicePathKey('/ext/.int/a.txt', legacyInternal: true)),
    );
    expect(
      devicePathKey('/int/a.txt', legacyInternal: true),
      devicePathKey('/INT/A.TXT', legacyInternal: true),
    );
  });
}
