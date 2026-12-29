// Without this line the wrapper runs whatever it downloaded, and every build
// stays green. Whether the checksum is the right one is for the build to say.
// #52
import 'package:flutter_test/flutter_test.dart';

import 'source_code.dart';

void main() {
  test('the Gradle download is checked against a checksum', () {
    expect(
      readSource('android/gradle/wrapper/gradle-wrapper.properties'),
      matches(RegExp(r'^distributionSha256Sum=[0-9a-f]{64}$', multiLine: true)),
    );
  });
}
