// The Connection screen: which set of servers the app downloads from, and
// the hosts typed per service under Custom.
//
// The screen is a `StatelessWidget` over `ServerScope` - the settings object
// is built at the composition root and handed down, so the tests here hold
// the object and read its state after a tap, the way
// `diagnostics_screen_test.dart` reads its switch.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/cardlist.dart';
import 'package:qunleashed/pages/option/pages/connection.dart';
import 'package:qunleashed/pages/option/server_scope.dart';
import 'package:qunleashed/services/localization/l10n.dart';
import 'package:qunleashed/services/servers.dart';

import 'pump_fresh.dart';

/// The card belonging to the row headed [title].
Finder cardFor(String title) =>
    find.ancestor(of: find.text(title), matching: find.byType(GroupedCard));

/// Whether the row headed [title] carries the chosen radio mark.
bool isSelected(WidgetTester tester, String title) => find
    .descendant(
      of: cardFor(title),
      matching: find.byIcon(Icons.radio_button_checked),
    )
    .evaluate()
    .isNotEmpty;

ServerSettings? lastSettings;

Future<void> pumpPage(WidgetTester tester) async {
  final settings = lastSettings = ServerSettings();
  await pumpFresh(
    tester,
    // The real app mounts this in `MaterialApp.builder` so a pushed route is
    // inside it; here the page *is* the home, so wrapping it is the same
    // scope with less ceremony.
    home: ServerScope(
      notifier: settings,
      child: const ConnectionSettingsPage(),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('draws one row per mode, with Auto chosen by default', (
    tester,
  ) async {
    await pumpPage(tester);

    final l10n = l10nGlobal;
    expect(find.text(l10n.serverModeAutoTitle), findsOneWidget);
    expect(find.text(l10n.serverModeOriginTitle), findsOneWidget);
    expect(find.text(l10n.serverModeApertureTitle), findsOneWidget);
    expect(find.text(l10n.serverModeCustomTitle), findsOneWidget);
    expect(isSelected(tester, l10n.serverModeAutoTitle), isTrue);
    // No typed hosts yet, so no custom rows under a non-custom mode.
    expect(find.text(l10n.serverServiceCatalog), findsNothing);
  });

  testWidgets('tapping a mode moves the setting and the mark', (tester) async {
    await pumpPage(tester);
    final l10n = l10nGlobal;

    await tester.tap(find.text(l10n.serverModeOriginTitle));
    await tester.pumpAndSettle();

    expect(lastSettings!.mode, ServerMode.origin);
    expect(isSelected(tester, l10n.serverModeOriginTitle), isTrue);
    expect(isSelected(tester, l10n.serverModeAutoTitle), isFalse);
  });

  testWidgets('custom mode draws a row per service', (tester) async {
    await pumpPage(tester);
    final l10n = l10nGlobal;

    await tester.tap(find.text(l10n.serverModeCustomTitle));
    await tester.pumpAndSettle();

    expect(lastSettings!.mode, ServerMode.custom);
    expect(find.text(l10n.serverServiceCatalog), findsOneWidget);
    expect(find.text(l10n.serverServiceOfw), findsOneWidget);
    expect(find.text(l10n.serverServiceUnleashedIndex), findsOneWidget);
    expect(find.text(l10n.serverServiceUnleashedFiles), findsOneWidget);
  });

  testWidgets('a service row edits its hosts, and the row shows them', (
    tester,
  ) async {
    await pumpPage(tester);
    final l10n = l10nGlobal;

    await tester.tap(find.text(l10n.serverModeCustomTitle));
    await tester.pumpAndSettle();

    await tester.tap(find.text(l10n.serverServiceCatalog));
    await tester.pumpAndSettle();

    // The field opens over the hosts the service would use right now.
    final field = find.byType(TextField);
    expect(field, findsOneWidget);
    expect(
      tester.widget<TextField>(field).controller?.text,
      'catalog.flipperzero.one, catalog.flipperzero.aperturefox.ru',
    );

    await tester.enterText(field, 'my.example, other.example');
    await tester.tap(find.text(l10n.commonSave));
    await tester.pumpAndSettle();

    expect(lastSettings!.customHostsFor('catalog'), <String>[
      'my.example',
      'other.example',
    ]);
    // The row now says what it would use.
    expect(find.text('my.example, other.example'), findsOneWidget);
  });

  testWidgets('an emptied field sends the service back to the registry', (
    tester,
  ) async {
    await pumpPage(tester);
    final l10n = l10nGlobal;

    await tester.tap(find.text(l10n.serverModeCustomTitle));
    await tester.pumpAndSettle();
    await tester.tap(find.text(l10n.serverServiceCatalog));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), '   ');
    await tester.tap(find.text(l10n.commonSave));
    await tester.pumpAndSettle();

    expect(lastSettings!.customHostsFor('catalog'), isNull);
    expect(
      find.text('catalog.flipperzero.one, catalog.flipperzero.aperturefox.ru'),
      findsOneWidget,
    );
  });
}
