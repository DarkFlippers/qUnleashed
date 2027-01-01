// Holds the parts of "open a file" on Windows together: the types the setup
// registers, what the app can open, and the words the runner and Dart say to
// each other. No pull request job builds the runner or installs the setup.
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/services/incoming_file/content.dart';
import 'package:qunleashed/services/incoming_file/service.dart';
import 'package:qunleashed/services/windows_setup/controller.dart';

import 'source_code.dart';

void main() {
  late final setup = readSource('windows/packaging/qunleashed.iss');

  Set<String> all(RegExp pattern) => {
    for (final m in pattern.allMatches(setup)) '.${m[1]}',
  };

  test('the setup offers the app for every file it opens, but for .txt', () {
    expect(
      all(RegExp(r'^#emit FileType\("(\w+)", "[^"]+"\)$', multiLine: true)),
      incomingExtensions.toSet().difference({'.txt'}),
    );
    // A value, because `none` makes only the key.
    expect(
      setup,
      contains(r'''OpenWithProgids"; ValueType: string; ValueName: "'''),
    );
  });

  test('it is the default only where there is none, and never for .sub or '
      '.js', () {
    expect(
      all(
        RegExp(
          r'^Root: HKCU; Subkey: "Software\\Classes\\\.(\w+)"; '
          r'ValueType: string; ValueData: "qUnleashed\.\1"; '
          r"Check: HasNoDefault\('\.\1'\)$",
          multiLine: true,
        ),
      ),
      incomingExtensions.toSet().difference({'.txt', '.sub', '.js'}),
    );
    expect('Subkey: "Software\\Classes\\.'.allMatches(setup), hasLength(7));
  });

  test('the runner and Dart use the same words', () {
    final channel = readSource('windows/runner/incoming_files.cpp');
    for (final word in [
      IncomingFiles.channelName,
      'take',
      'arrived',
      'path',
      'cause',
    ]) {
      expect(channel, contains('"$word"'));
    }
    expect(
      readSource('windows/runner/file_handover.cpp'),
      contains('L"${WindowsSetupController.setupFileName}"'),
    );
  });
}
