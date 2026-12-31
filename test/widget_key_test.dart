import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/archive/category.dart';
import 'package:qunleashed/components/archive/ir_buttons.dart';
import 'package:qunleashed/components/archive/models/key.dart';
import 'package:qunleashed/services/home_widget/widget_key.dart';

ArchiveKey _key(ArchiveCategory cat, {String? protocol, String? extension}) =>
    ArchiveKey(
      name: 'door',
      category: cat,
      state: ArchiveKeyState.synced,
      protocol: protocol,
      extension: extension,
    );

void main() {
  group('what a widget can send', () {
    for (final (what, key, sends) in [
      ('a parsed Sub-GHz', _key(.subghz, protocol: 'Princeton'), true),
      ('a RAW Sub-GHz', _key(.subghz, protocol: 'RAW'), true),
      ('an unread Sub-GHz', _key(.subghz), true),
      ('a receive-only Sub-GHz', _key(.subghz, protocol: 'iDo 117/111'), false),
      ('a wardriving', _key(.wardriving, protocol: 'KeeLoq'), true),
      ('an infrared', _key(.infrared, protocol: 'NEC'), true),
      ('an NFC', _key(.nfc), true),
      ('an RFID', _key(.rfid), true),
      ('a T5577 dump', _key(.rfid, extension: 't5577'), false),
      ('an iButton', _key(.ibutton), true),
      ('a Bad USB', _key(.badusb), false),
      ('a JavaScript', _key(.javascript), false),
    ]) {
      test('$what file: $sends', () => expect(WidgetKey.canSend(key), sends));
    }
  });

  // The archive's emulate page opens files by this, and a widget being able to
  // send one is no reason to open it another way.
  test('files still open from the archive as they did', () {
    LaunchMethod method(ArchiveCategory cat, String protocol) =>
        _key(cat, protocol: protocol).launchMethod;

    expect(method(.subghz, 'Princeton'), LaunchMethod.app);
    expect(method(.subghz, 'RAW'), LaunchMethod.rpc);
    expect(method(.infrared, 'NEC'), LaunchMethod.app);
  });

  group('the stored key', () {
    test('keeps the button of a remote', () {
      final stored = WidgetKey.fromArchiveKey(
        _key(.infrared),
        button: const IrButton(name: 'Power', index: 3),
      ).toMap();
      final read = WidgetKey.fromMap(stored)!;

      expect(read.button?.name, 'Power');
      expect(read.button?.index, 3);
      expect(read.remotePath, '/ext/infrared/door.ir');
    });

    test('of an older widget, with no button, still reads', () {
      final read = WidgetKey.fromMap({
        'name': 'door',
        'category': 'subghz',
        'remotePath': '/ext/subghz/door.sub',
        'holdToSend': true,
      })!;

      expect(read.holdToSend, isTrue);
      expect(read.button, isNull);
    });

    test('of any other file is stored as it was before', () {
      expect(WidgetKey.fromArchiveKey(_key(.nfc)).toMap().keys, [
        'name',
        'category',
        'remotePath',
        'holdToSend',
      ]);
    });

    test('of a remote without a button is refused', () {
      expect(
        WidgetKey.fromMap({
          'name': 'TV',
          'category': 'infrared',
          'remotePath': '/ext/infrared/TV.ir',
          'holdToSend': false,
        }),
        isNull,
      );
    });
  });

  // Android keeps the key between Dart writing and reading it, field by field,
  // and no other test sees one it drops. Three places each: out to JSON, in
  // from Dart, in from JSON.
  test('Android stores every field of the key', () {
    final store = File(
      'android/app/src/main/kotlin/com/darkflippers/qunleashed/widget/'
      'KeyWidgetStore.kt',
    ).readAsStringSync();
    final fields = WidgetKey.fromArchiveKey(
      _key(.infrared),
      button: const IrButton(name: 'Power', index: 3),
    ).toMap().keys;

    for (final field in fields) {
      expect(store, contains('"$field" to '), reason: field);
      expect(store, contains('map["$field"]'), reason: field);
      expect(
        store,
        matches(RegExp('json\\.(get|opt)\\w+\\("$field"')),
        reason: field,
      );
    }
  });

  // Seen on Android 16: with an immutable intent the confirmation came without
  // the widget's id, and the pinned widget asked for a key.
  test('Android can write the new widget into the pin confirmation', () {
    final channel = File(
      'android/app/src/main/kotlin/com/darkflippers/qunleashed/widget/'
      'HomeWidgetChannel.kt',
    ).readAsStringSync();

    expect(channel, contains('PendingIntent.FLAG_MUTABLE'));
    expect(channel, isNot(contains('FLAG_IMMUTABLE')));
  });
}
