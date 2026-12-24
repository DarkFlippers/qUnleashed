// The privacy policy is reachable from inside the app after the question has
// been answered, which Google Play asks for. #705.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/about/page.dart';
import 'package:qunleashed/services/localization/l10n.dart';
import 'package:qunleashed/theme/theme.dart';

import 'firmware_fixture.dart';

void main() {
  setUp(resetFirmwareState);

  testWidgets('About opens the privacy policy', (tester) async {
    final opened = <String?>[];
    const channel = MethodChannel('plugins.flutter.io/url_launcher');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      opened.add((call.arguments as Map)['url'] as String?);
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    // The test font is twice as wide as the app's, and the row of links under
    // the title is not built for that.
    tester.platformDispatcher.textScaleFactorTestValue = 0.5;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.dark, const Color(0xFFCC241D)),
        home: const AboutPage(),
      ),
    );
    await tester.pump();

    final button = find.text(l10nGlobal.commonPrivacyPolicy);
    await tester.ensureVisible(button);
    await tester.pump();
    await tester.tap(button);
    await tester.pump();

    // Spelled out: the constant against itself would pass with any address.
    expect(opened, ['https://q.unleashedflip.com/legal/privacy-policy.html']);
  });
}
