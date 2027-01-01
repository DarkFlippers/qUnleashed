// Holds the two halves of "Open with" and "Share" together: what the Android
// manifest offers the app for, what the Dart side can open, and the words the
// two say to each other. Nothing else checks any of it: `flutter analyze` reads
// neither the manifest nor Kotlin, and a filter that no longer matches only
// shows as the app missing from a list on a phone.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/services/incoming_file/content.dart';
import 'package:qunleashed/services/incoming_file/service.dart';

const _manifest = 'android/app/src/main/AndroidManifest.xml';
const _kotlin =
    'android/app/src/main/kotlin/com/darkflippers/qunleashed/incoming/';

/// The type Android gives a file it has no type for, which is every Flipper
/// format but `.txt` and `.js`.
const _unknown = 'application/octet-stream';

void main() {
  late final String xml;
  late final String activity;
  late final List<String> filters;

  setUpAll(() {
    xml = File(_manifest)
        .readAsStringSync()
        .replaceAll(RegExp(r'<!--.*?-->', dotAll: true), '');
    activity = RegExp(r'<activity\b(?:(?!</activity>).)*', dotAll: true)
        .allMatches(xml)
        .map((m) => m[0]!)
        .singleWhere((a) => a.contains('.incoming.OpenFileActivity'));
    filters = RegExp(
      r'<intent-filter\b.*?</intent-filter>',
      dotAll: true,
    ).allMatches(activity).map((m) => m[0]!).toList();
  });

  List<String> filtersFor(String action) => [
    for (final filter in filters)
      if (filter.contains('"android.intent.action.$action"')) filter,
  ];
  Set<String> values(String filter, String attribute) => {
    for (final m in RegExp('android:$attribute="([^"]*)"').allMatches(filter))
      m[1]!,
  };

  test('another app can start it, with nothing but the defaults', () {
    expect(activity, contains('android:exported="true"'));
    for (final filter in filters) {
      expect(
        values(filter, 'name'),
        contains('android.intent.category.DEFAULT'),
      );
      // A link on a web page is not to open files here.
      expect(filter, isNot(contains('BROWSABLE')));
    }
  });

  test('a file is read through the app that has it', () {
    // Never `file`: read with this app's rights, it could be this app's own.
    // A shared one passes no filter, and neither does a picked one, so each copy
    // looks again.
    final channel = File('${_kotlin}IncomingFileChannel.kt').readAsStringSync();
    expect(
      channel,
      contains('if (uri.scheme != ContentResolver.SCHEME_CONTENT) return'),
    );
    expect(
      channel,
      contains('if (document.scheme != ContentResolver.SCHEME_CONTENT) throw'),
    );
    for (final filter in filtersFor('VIEW')) {
      expect(values(filter, 'scheme'), {'content'});
    }
  });

  test('Open with is offered by type, by name, and without a type', () {
    final byType = [
      for (final filter in filtersFor('VIEW')) values(filter, 'mimeType'),
    ];
    expect(
      byType.expand((t) => t),
      containsAll([_unknown, 'text/plain', 'application/javascript']),
    );
    expect(byType, contains(isEmpty));

    final byName = filtersFor('VIEW')
        .singleWhere((f) => f.contains('pathPattern'));
    // `.txt` is `text/plain` wherever it comes from, so it needs no pattern.
    final named = {...incomingExtensions}..remove('.txt');
    expect(values(byName, 'mimeType'), {'*/*'});
    // Paths count only beside a host. Without one this offers the app for
    // every file there is.
    expect(values(byName, 'host'), {'*'});
    expect(values(byName, 'pathPattern'), {
      for (final extension in named) '.*\\\\$extension',
    });
    expect(values(byName, 'pathSuffix'), named);
  });

  test('Share is not offered for text', () {
    final types = values(filtersFor('SEND').single, 'mimeType');
    expect(types, contains(_unknown));
    expect(types, isNot(contains('text/plain')));
    expect(types.where((t) => t.contains('*')), isEmpty);
    expect(filtersFor('SEND_MULTIPLE'), isEmpty);
  });

  test('only this app can have a file copied', () {
    final service = RegExp(r'<service\b[^>]*>', dotAll: true)
        .allMatches(xml)
        .map((m) => m[0]!)
        .singleWhere((s) => s.contains('.incoming.CopyFileService'));
    expect(service, contains('android:exported="false"'));
  });

  // Android keeps the intent an app was started with for its card in Recents.
  // With the file in it the card did nothing, once the app that sent the file
  // had taken the right to it back. Seen on Android 16, and nowhere but on a
  // phone.
  test('the app is started with nothing about the file', () {
    final source = File('${_kotlin}OpenFileActivity.kt')
        .readAsStringSync()
        .replaceAll(RegExp(r'/\*.*?\*/', dotAll: true), '');
    final start = RegExp(
      r'fun showApp\(\).*?\n    \)\n',
      dotAll: true,
    ).firstMatch(source.replaceAll('\r\n', '\n'))![0]!;
    expect(start, contains('makeMainActivity'));
    expect(start, isNot(matches(RegExp('Extra|clipData|[dD]ata|GRANT|file'))));
    expect('startActivity('.allMatches(source), hasLength(1));
  });

  test('both ends of the channel are there, and a file is given out once', () {
    expect(
      File(
        'android/app/src/main/kotlin/com/darkflippers/qunleashed/widget/'
        'FlutterEngineHolder.kt',
      ).readAsStringSync(),
      contains('IncomingFileChannel.attach(context, engine)'),
    );
    expect(
      File('lib/main.dart').readAsStringSync(),
      matches(
        RegExp(
          r'Platform\.isAndroid \|\| Platform\.isLinux \|\| '
          r'Platform\.isWindows\s*'
          r'\? IncomingFiles\(\)\s*: null',
        ),
      ),
    );
    expect(
      File('${_kotlin}IncomingFileChannel.kt').readAsStringSync(),
      contains('"take" -> result.success(ready.removeFirstOrNull())'),
    );
  });

  // Its name is what the file will be called on the Flipper, so it is the
  // document's own, and must not lead out of the copy's folder. Cut short, it
  // would be uploaded as if it were whole.
  test('a picked document is copied whole, under its own name', () {
    final channel = File('${_kotlin}IncomingFileChannel.kt').readAsStringSync();
    expect(channel, contains('File(folder, File(name).name)'));
    expect(
      channel,
      contains('write(context, document, target, Long.MAX_VALUE)'),
    );
  });

  test('both sides stop at the same size', () {
    final limit = RegExp(
      r'MAX_BYTES = (\d+)L \* 1024 \* 1024',
    ).firstMatch(File('${_kotlin}IncomingFileChannel.kt').readAsStringSync());
    expect(int.parse(limit![1]!) * 1024 * 1024, maxIncomingBytes);
  });

  test('both sides use the same words', () {
    final kotlin = File('${_kotlin}IncomingFileChannel.kt').readAsStringSync();
    expect(kotlin, contains('NAME = "${IncomingFiles.channelName}"'));
    for (final word in [
      'take',
      'arrived',
      'name',
      'copy',
      'copyPicked',
      'error',
      'tooLarge',
      'maxBytes',
      'cause',
      'uri',
    ]) {
      expect(kotlin, contains('"$word"'));
      expect(
        File('lib/services/incoming_file/service.dart').readAsStringSync(),
        contains("'$word'"),
      );
    }
  });
}
