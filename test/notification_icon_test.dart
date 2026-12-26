// Holds the three places that choose a notification's icon on Android to one
// drawable. Left out of any of them the launcher icon is used, which has no
// transparent part, and the status bar draws it as a white circle (#745).
//
// Nothing else checks it. `flutter analyze` does not read the manifest, an
// Android build does not know what Dart asks for by name, and the wrong icon
// shows only on a phone.
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/services/notifications/notification_center.dart';

const _main = 'android/app/src/main';

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;

  test('the manifest names the drawable, and the drawable is there', () {
    final application = File('$_main/AndroidManifest.xml')
        .readAsStringSync()
        .replaceAll(RegExp(r'<!--.*?-->', dotAll: true), '')
        // Meta-data of an activity or a receiver is not the application's, and
        // neither Firebase nor the foreground service would find it there.
        .replaceAll(
          RegExp(
            r'<(activity|receiver|service|provider)\b[^>]*(?<!/)>.*?</\1>',
            dotAll: true,
          ),
          '',
        );
    final icons = [
      for (final m in RegExp(r'<meta-data\b[^>]*>').allMatches(application))
        if (m[0]!.contains('"${NotificationCenter.androidIconMetaData}"'))
          m[0]!,
    ];

    expect(icons, hasLength(1));
    expect(
      icons.single,
      contains(
        'android:resource="@drawable/${NotificationCenter.androidIcon}"',
      ),
    );
    expect(
      File('$_main/res/drawable/${NotificationCenter.androidIcon}.xml')
          .existsSync(),
      isTrue,
    );
  });

  test('the notifications the app shows itself use it', () async {
    const channel = MethodChannel('dexterous.com/flutter/local_notifications');
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return call.method == 'initialize' ? true : null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    AndroidFlutterLocalNotificationsPlugin.registerWith();

    await NotificationCenter.instance.initialize(requestPermissions: false);

    final initialize = calls.singleWhere((c) => c.method == 'initialize');
    expect(
      (initialize.arguments as Map)['defaultIcon'],
      NotificationCenter.androidIcon,
    );
  });

  // Read as text: the service starts only where `Platform.isAndroid`, which no
  // test can make true.
  test('the background link names it too', () {
    final source = File('lib/services/connection/foreground_service.dart')
        .readAsStringSync();
    final start = RegExp(
      r'FlutterForegroundTask\.startService\(.*?\n    \);',
      dotAll: true,
    ).firstMatch(source)?[0];

    expect(
      start,
      contains('metaDataName: NotificationCenter.androidIconMetaData'),
    );
  });
}
