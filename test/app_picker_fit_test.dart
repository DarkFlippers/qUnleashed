import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/apps/catalog/widgets/app_picker.dart';
import 'package:qunleashed/pages/apps/data/models/app_entry.dart';
import 'package:qunleashed/theme/theme.dart';

import 'view_size.dart';

/// That the variant picker on an app's page keeps the variant's name whole at
/// a large text size.
///
/// The label sat beside the value in a row where it could not give way, so at
/// a scaler of 2 the value took what was left and was ellipsised. The values
/// are server-supplied names that share prefixes, and two cut ones read the
/// same. The label now moves above the value when the two do not fit,
/// the way `SettingsDropdown` does it (`firmware_dropdown_fit_test.dart`).
///
/// `flutter_test` draws every glyph as a square of the font size, so the box
/// is a glyph count rather than a phone: 500 holds "Variant: ProtoPirate
/// Extra" on one line at a scaler of 1 and not at 2.
void main() {
  final theme = buildAppTheme(Brightness.dark, const Color(0xFFCC241D));

  CatalogApp entry(String id, String name) => CatalogApp(
    id: id,
    appid: id,
    main: id == 'pp',
    isDefault: id == 'pp',
    name: name,
    iconUri: '',
    version: '1.0',
    versionId: 'v$id',
    installPath: null,
    status: 'READY',
  );

  final short = entry('pp', 'ProtoPirate');
  final long = entry('ppx', 'ProtoPirate Extra');

  Future<void> pump(
    WidgetTester tester,
    double textScale, {
    ValueChanged<CatalogApp>? onChanged,
  }) async {
    await tester.pumpWidget(const SizedBox.shrink());
    sizeView(tester, const Size(500, 800));
    await tester.pumpWidget(
      MaterialApp(
        theme: theme,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: CatalogAppPicker(
              entries: [short, long],
              selected: long,
              onChanged: onChanged ?? (_) {},
              isInstalled: (e) => e.id == long.id,
            ),
          ),
        ),
      ),
    );
  }

  RenderParagraph paragraphOf(WidgetTester tester, String text) =>
      tester.renderObject<RenderParagraph>(find.text(text));

  for (final scale in [1.0, 2.0]) {
    testWidgets('at a scaler of $scale the selected name is not cut', (
      tester,
    ) async {
      await pump(tester, scale);

      expect(tester.takeException(), isNull);
      expect(paragraphOf(tester, long.name).didExceedMaxLines, isFalse);
      // The installed marker stays beside the name.
      expect(find.byIcon(Icons.check_circle), findsOneWidget);
      // Fills its width rather than hugging its text.
      expect(tester.getSize(find.byType(CatalogAppPicker)).width, 500);
    });
  }

  testWidgets('at a scaler of 1 the label and the name share a line', (
    tester,
  ) async {
    await pump(tester, 1);

    final label = tester.getRect(find.text('Variant: '));
    final value = tester.getRect(find.text(long.name));
    expect(value.left, greaterThanOrEqualTo(label.right));
    expect(value.center.dy, closeTo(label.center.dy, 1));
  });

  testWidgets('at a scaler of 2 the label moves above the name', (
    tester,
  ) async {
    await pump(tester, 2);

    final label = tester.getRect(find.text('Variant: '));
    final value = tester.getRect(find.text(long.name));
    expect(value.top, greaterThanOrEqualTo(label.bottom));
  });

  testWidgets('a tap still opens the list of variants', (tester) async {
    await pump(tester, 2);

    await tester.tap(find.byType(CatalogAppPicker));
    await tester.pumpAndSettle();

    expect(find.text(short.name), findsOneWidget);
    expect(find.text(long.name), findsNWidgets(2));
  });

  // The catalog's menus are one kind: this opens on the same `MenuAnchor` as
  // the sort and overflow menus, not a popup of its own.
  testWidgets('a variant is picked from the catalog menu', (tester) async {
    final picked = <CatalogApp>[];
    await pump(tester, 1, onChanged: picked.add);

    await tester.tap(find.byType(CatalogAppPicker));
    await tester.pumpAndSettle();
    expect(find.byType(PopupMenuItem<CatalogApp>), findsNothing);
    await tester.tap(find.widgetWithText(MenuItemButton, short.name));
    await tester.pumpAndSettle();

    expect(picked, [short]);
    expect(find.byType(MenuItemButton), findsNothing);
  });
}
