// Holds the parts of "open a file" on Linux together: the types the packages
// define, the ones the .desktop file says the app opens, what the app can open,
// and the words the runner and Dart say to each other. Nothing else checks any
// of it, and a type that no longer matches only shows as a double-click that
// opens something else.
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/services/incoming_file/content.dart';
import 'package:qunleashed/services/incoming_file/service.dart';

import 'source_code.dart';

const _id = 'com.darkflippers.qunleashed';

void main() {
  late final types = readSource('linux/packaging/$_id.mime.xml');
  late final desktop = readSource('linux/packaging/$_id.desktop');

  Set<String> all(RegExp pattern) => {
    for (final m in pattern.allMatches(types)) m[1]!,
  };

  test('every file the app opens has a type, but for .txt and .js', () {
    expect(
      all(RegExp(r'<glob pattern="\*(\.\w+)"')),
      incomingExtensions.toSet().difference({'.txt', '.js'}),
    );
  });

  test('the .desktop file names every type, and takes files', () {
    final named = RegExp(
      r'^MimeType=(.*);$',
      multiLine: true,
    ).firstMatch(desktop)![1]!.split(';');
    expect(named.toSet(), all(RegExp(r'<mime-type type="([^"]+)"')));
    expect(desktop, contains('Exec=qunleashed %F\n'));
  });

  test('a .sub is ours by its first line, and never by its name alone', () {
    final sub = RegExp(
      r'<mime-type type="application/x-flipper-subghz">.*?</mime-type>',
      dotAll: true,
    ).firstMatch(types)![0]!;
    expect(sub, contains('value="Filetype: Flipper SubGhz" offset="0"'));
    // Subtitles have 50.
    final weight = RegExp(r'weight="(\d+)"').firstMatch(sub)![1]!;
    expect(int.parse(weight), lessThan(50));
  });

  test('the packages install the types', () {
    expect(
      readSource('linux/packaging/nfpm.yaml'),
      contains('dst: /usr/share/mime/packages/$_id.xml'),
    );
  });

  test('the runner and Dart use the same words', () {
    final runner = readSource('linux/runner/incoming_file.cc');
    for (final word in [
      IncomingFiles.channelName,
      'take',
      'arrived',
      'path',
      'error',
      'cause',
    ]) {
      expect(runner, contains('"$word"'));
    }
    expect(
      readSource('linux/runner/my_application.cc'),
      contains('incoming_file_install(messenger);'),
    );
  });
}
