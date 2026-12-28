// Holds the three places that choose a notification's icon on Android to one
// drawable. A place that names none gets the launcher icon, which the status
// bar draws as a white circle (#745). A name that leads nowhere is worse: the
// app's own notifications fail to initialize, and the service that keeps the
// Bluetooth link stops at its first update, because Android refuses a
// notification without an icon.
//
// Nothing else checks it. `flutter analyze` does not read the manifest, an
// Android build does not know what Dart asks for by name, and the wrong icon
// shows only on a phone.
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/services/notifications/notification_center.dart';

import 'source_code.dart';

const _main = 'android/app/src/main';

/// Written out, and not taken from the app: Firebase chose the name, so a
/// rename on our side must fail here.
const _metaData = 'com.google.firebase.messaging.default_notification_icon';

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;

  test('the manifest names the drawable, and the drawable is there', () {
    final application = readSource('$_main/AndroidManifest.xml')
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
    final named = RegExp(
      '<meta-data\\s+android:name="$_metaData"\\s+'
      'android:resource="@drawable/([^"]*)"',
    ).allMatches(application).map((m) => m[1]);

    expect(named, [NotificationCenter.androidIcon], reason: _metaData);
    readSource('$_main/res/drawable/${NotificationCenter.androidIcon}.xml');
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

  // That the service passes this name on is `background_link_test.dart`'s, which
  // has a fake Android to start it on.
  test('the background link knows the manifest name', () {
    expect(NotificationCenter.androidIconMetaData, _metaData);
  });
}
