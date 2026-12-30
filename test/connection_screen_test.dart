import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/cardlist.dart';
import 'package:qunleashed/pages/option/pages/connection.dart';
import 'package:qunleashed/pages/option/server_scope.dart';
import 'package:qunleashed/services/localization/l10n.dart';
import 'package:qunleashed/services/servers.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'pump_fresh.dart';

ServerSettings? lastSettings;

Future<void> pumpPage(WidgetTester tester, {ServerSettings? settings}) async {
  tester.platformDispatcher.accessibilityFeaturesTestValue =
      const FakeAccessibilityFeatures(disableAnimations: true);
  addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
  final current = lastSettings = settings ?? ServerSettings();
  await pumpFresh(
    tester,
    home: ServerScope(notifier: current, child: const ConnectionSettingsPage()),
  );
  await tester.pumpAndSettle();
}

Finder switchFor(String title) => find.descendant(
  of: find.ancestor(of: find.text(title), matching: find.byType(GroupedCard)),
  matching: find.byType(Switch),
);

bool switchValue(WidgetTester tester, String title) =>
    tester.widget<Switch>(switchFor(title)).value;

void main() {
  setUp(() => SharedPreferences.setMockInitialValues(const {}));

  testWidgets('draws the proxy switch on by default', (tester) async {
    await pumpPage(tester);

    final l10n = l10nGlobal;
    expect(find.text(l10n.settingsProxyTitle), findsNWidgets(2));
    expect(find.text(l10n.proxySwitchSubtitle), findsOneWidget);
    expect(switchValue(tester, l10n.proxySwitchTitle), isTrue);
  });

  testWidgets('draws the proxies hardcoded into the build', (tester) async {
    await pumpPage(tester);

    expect(find.text(l10nGlobal.builtInProxiesTitle), findsOneWidget);
    for (final entry in kServerEntries) {
      expect(find.text(entry.hosts.first), findsOneWidget);
      expect(find.text(entry.hosts[1]), findsOneWidget);
    }
  });

  testWidgets('tapping the switch moves the setting and persists it', (
    tester,
  ) async {
    await pumpPage(tester);
    final l10n = l10nGlobal;

    await tester.tap(switchFor(l10n.proxySwitchTitle));
    await tester.pumpAndSettle();

    expect(switchValue(tester, l10n.proxySwitchTitle), isFalse);
    expect(lastSettings!.useMirrors, isFalse);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('servers.mirrors'), isFalse);
  });

  testWidgets(
    'a loaded off answer draws off, and tapping the row turns it on',
    (tester) async {
      SharedPreferences.setMockInitialValues(const {'servers.mirrors': false});
      final settings = ServerSettings();
      await settings.load();
      await pumpPage(tester, settings: settings);
      final l10n = l10nGlobal;

      expect(switchValue(tester, l10n.proxySwitchTitle), isFalse);

      await tester.tap(
        find.descendant(
          of: find.byType(GroupedCard),
          matching: find.text(l10n.proxySwitchTitle),
        ),
      );
      await tester.pumpAndSettle();

      expect(lastSettings!.useMirrors, isTrue);
      expect(switchValue(tester, l10n.proxySwitchTitle), isTrue);
    },
  );
}
