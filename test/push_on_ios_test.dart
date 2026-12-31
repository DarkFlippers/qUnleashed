// What iPhones get in place of Android's app notifications. ADR 0021.
//
// A release is in the App Store later than on GitHub, so iPhones hear about it
// on a topic of their own and lead to the App Store. Nothing on a pull request
// builds iOS or sends a notification, so the names that have to agree across
// the app, the project and the workflow are compared here.
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/option/pages/push.dart';
import 'package:qunleashed/services/notifications/push_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'pump_fresh.dart';
import 'pump_until.dart';
import 'source_code.dart';

void main() {
  group('the topics', () {
    // Spelled out: these names are what the senders use.
    test('on Android', () async {
      expect(
        await onPlatform(TargetPlatform.android, () async => PushTopics.all),
        [
          'app_release',
          'app_dev',
          'unl_release',
          'ofw_release',
          'unl_dev',
          'ofw_dev',
        ],
      );
    });

    test('on iOS, where the app has its own and firmware does not', () async {
      expect(await onPlatform(TargetPlatform.iOS, () async => PushTopics.all), [
        'app_release_ios',
        'unl_release',
        'ofw_release',
        'unl_dev',
        'ofw_dev',
      ]);
    });

    test('and the workflow sends to the iOS one, with the App Store link', () {
      expect(
        readSource('.github/workflows/app-store-push.yml'),
        allOf(
          contains('notify_push.py ${PushTopics.appReleaseIos} '),
          contains(r'{\"type\":\"app\",\"url\":\"itms-apps://apps.apple.com/'),
        ),
      );
    });

    // Read as text: the service starts only where `Platform.isIOS`, which no
    // test can make true.
    test('and one that arrives with the app open is left to iOS', () {
      final service = SourceCode(
        'lib/services/notifications/push_service.dart',
      );
      final show = service.function(
        'Future<void> _showForeground(RemoteMessage message)',
      );
      expect(
        show.at('if (defaultTargetPlatform != TargetPlatform.android) return;'),
        lessThan(show.at('plugin.show(')),
      );
      // Without this iOS shows nothing while the app is open, and then nobody
      // does.
      expect(
        service.text,
        matches(
          RegExp(
            r'setForegroundNotificationPresentationOptions\(\s*alert: true,',
          ),
        ),
      );
    });
  });

  test('a tap that starts the app has somebody to go to on iOS', () {
    SourceCode('ios/Runner/AppDelegate.swift')
        .function('didFinishLaunchingWithOptions launchOptions')
        .at('FLTFirebaseMessagingPlugin.configureNotificationCenterDelegate()');
  });

  testWidgets(
    'Settings has a switch for dev builds of the app on Android, not on iOS',
    (tester) async {
      SharedPreferences.setMockInitialValues(const {});
      await pumpFresh(
        tester,
        window: const Size(900, 1600),
        home: const NotificationsSettingsPage(),
      );
      await tester.pumpAndSettle();
      // The control: the page is there, with firmware's switches on it.
      expect(find.text('Firmware releases'), findsOneWidget);
      expect(
        find.text('Also get notified about new dev app builds.'),
        defaultTargetPlatform == TargetPlatform.iOS
            ? findsNothing
            : findsOneWidget,
      );
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );

  group('the entitlement that Apple gives a push token for', () {
    test('is in the file the project and the TestFlight upload read', () {
      expect(
        readSource('ios/Runner/Runner.entitlements'),
        contains('<key>aps-environment</key>'),
      );
    });

    test('is in Release and Profile builds, and not in Debug ones', () {
      const setting = 'CODE_SIGN_ENTITLEMENTS';
      expect(
        readSource('ios/Flutter/Release.xcconfig'),
        contains('\n$setting = Runner/Runner.entitlements\n'),
      );
      expect(
        readSource('ios/Flutter/Debug.xcconfig'),
        isNot(contains(setting)),
      );
      // A value in the project would win over the one in the file.
      expect(
        readSource('ios/Runner.xcodeproj/project.pbxproj'),
        isNot(contains(setting)),
      );
    });
  });
}
