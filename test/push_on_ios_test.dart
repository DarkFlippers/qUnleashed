// What iPhones get in place of Android's app notifications. ADR 0021.
//
// A release is in the App Store later than on GitHub, so iPhones hear about it
// on a topic of their own and lead to the App Store. Nothing on a pull request
// builds iOS or sends a notification, so the names that have to agree across
// the app, the project and the workflow are compared here.
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/option/pages/push.dart';
import 'package:qunleashed/services/notifications/push_service.dart';
import 'package:qunleashed/theme/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'source_code.dart';
import 'view_size.dart';

void main() {
  /// Runs [body] as [platform]. Put back before the test ends: the framework
  /// fails a widget test that leaves it set.
  Future<T> on<T>(TargetPlatform platform, Future<T> Function() body) async {
    debugDefaultTargetPlatformOverride = platform;
    try {
      return await body();
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  }

  group('the topics', () {
    // Spelled out: these names are what the senders use.
    test('on Android', () async {
      expect(await on(TargetPlatform.android, () async => PushTopics.all), [
        'app_release',
        'app_dev',
        'unl_release',
        'ofw_release',
        'unl_dev',
        'ofw_dev',
      ]);
    });

    test('on iOS, where the app has its own and firmware does not', () async {
      expect(await on(TargetPlatform.iOS, () async => PushTopics.all), [
        'app_release_ios',
        'unl_release',
        'ofw_release',
        'unl_dev',
        'ofw_dev',
      ]);
    });

    test('and the workflow sends to the iOS one, with the App Store link', () {
      expect(
        File('.github/workflows/app-store-push.yml').readAsStringSync(),
        allOf(
          contains('notify_push.py ${PushTopics.appReleaseIos} '),
          contains(r'{\"type\":\"app\",\"url\":\"itms-apps://apps.apple.com/'),
        ),
      );
    });

    // Read as text: the service starts only where `Platform.isIOS`, which no
    // test can make true.
    test('and one that arrives with the app open is left to iOS', () {
      SourceCode('lib/services/notifications/push_service.dart')
          .function('Future<void> _showForeground(RemoteMessage message)')
          .at('if (defaultTargetPlatform == TargetPlatform.iOS) return;');
    });
  });

  test('a tap that starts the app has somebody to go to on iOS', () {
    SourceCode('ios/Runner/AppDelegate.swift')
        .function('didFinishLaunchingWithOptions launchOptions')
        .at('FLTFirebaseMessagingPlugin.configureNotificationCenterDelegate()');
  });

  group('Settings, Notifications', () {
    setUp(() => SharedPreferences.setMockInitialValues(const {}));

    Future<Finder> appDevSwitch(WidgetTester tester, TargetPlatform platform) =>
        on(platform, () async {
          sizeView(tester, const Size(900, 1600));
          await tester.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(Brightness.dark, const Color(0xFFCC241D)),
              home: const NotificationsSettingsPage(),
            ),
          );
          await tester.pumpAndSettle();
          // The control: the page is there, with firmware's switches on it.
          expect(find.text('Firmware releases'), findsOneWidget);
          return find.text('Also get notified about new dev app builds.');
        });

    testWidgets('has a switch for dev builds of the app on Android', (
      tester,
    ) async {
      final app = await appDevSwitch(tester, TargetPlatform.android);
      expect(app, findsOneWidget);
    });

    testWidgets('and none on iOS', (tester) async {
      final app = await appDevSwitch(tester, TargetPlatform.iOS);
      expect(app, findsNothing);
    });
  });

  group('the entitlement that Apple gives a push token for', () {
    test('is in the file the project and the TestFlight upload read', () {
      expect(
        File('ios/Runner/Runner.entitlements').readAsStringSync(),
        contains('<key>aps-environment</key>'),
      );
    });

    test('is in Release and Profile builds, and not in Debug ones', () {
      const setting = 'CODE_SIGN_ENTITLEMENTS';
      expect(
        File('ios/Flutter/Release.xcconfig').readAsStringSync(),
        contains('\n$setting = Runner/Runner.entitlements\n'),
      );
      expect(
        File('ios/Flutter/Debug.xcconfig').readAsStringSync(),
        isNot(contains(setting)),
      );
      // A value in the project would win over the one in the file.
      expect(
        File('ios/Runner.xcodeproj/project.pbxproj').readAsStringSync(),
        isNot(contains(setting)),
      );
    });
  });
}
