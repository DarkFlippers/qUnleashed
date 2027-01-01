import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/archive/category.dart';
import 'package:qunleashed/components/filelist/columns.dart';
import 'package:qunleashed/components/filelist/table.dart';
import 'package:qunleashed/pages/apps/manager/widgets/apps_table.dart';
import 'package:qunleashed/pages/archive/browser/columns.dart';
import 'package:qunleashed/pages/archive/browser/widgets/file_table.dart';
import 'package:qunleashed/services/localization/gen/l10n_generated.dart';
import 'package:qunleashed/theme/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'pump_fresh.dart';

/// That a column header fits the row it is given.
///
/// `appsTableColumns` handed out fixed widths, and one of them - 74 for the
/// version column - was smaller than the label it has to hold: "VERSION"
/// renders at 74.2, so the header overflowed its row by 8.2 pixels at *every*
/// window width. Debug paints the striped bar over it; release clips the last
/// column silently. Nothing in `test/` had ever built that widget, which is why
/// it went unseen from the day the column was added.
///
/// The header ellipsizes now, and a column is as wide as `headerLabelWidth` says
/// its label needs in the language it is in. This file holds both: every column
/// set in `lib/` at every width a window can be, in every language.
void main() {
  // The colours of the theme the header is rendered in.
  final colors = fitTheme.extension<QAppColors>()!;

  /// Builds [cols] as a header at [width] and returns whatever it threw.
  Future<Object?> render(
    WidgetTester tester,
    List<SizedColumn> cols,
    double width, {
    String sortKey = 'name',
  }) async {
    await pumpFresh(
      tester,
      window: Size(width, 400),
      home: Scaffold(
        body: ArchiveColumnHeader(
          cols: cols,
          sortKey: sortKey,
          sortAsc: true,
          onSort: (_) {},
          colors: colors,
        ),
      ),
    );
    return tester.takeException();
  }

  // 320 is the narrowest phone the project declares; the rest are the
  // breakpoints `appsTableColumns` switches on, plus a desktop window.
  const widths = [320.0, 360.0, 461.0, 600.0, 900.0, 1200.0, 1600.0];

  group('the apps table header', () {
    // The active column carries a sort arrow on top of its label, so it is the
    // one with the least room. Each of them gets a turn.
    for (final key in const ['name', 'folder', 'version', 'size']) {
      testWidgets('fits with $key sorted', (tester) async {
        expect(
          await render(tester, appsTableColumns(600), 600, sortKey: key),
          isNull,
        );
      });
    }
  });

  // Fitting is not the same as being readable: the header ellipsizes now, so a
  // column that is too narrow truncates its label instead of overflowing, and
  // the layout is legal either way. These are what hold the widths in
  // `appsTableColumns` to the labels they have to show - without them the
  // version column could go back to 74 and read "VERSIO...".
  group('the apps table labels', () {
    for (final key in const ['name', 'folder', 'version', 'size']) {
      testWidgets('are whole with $key sorted', (tester) async {
        expect(
          await render(tester, appsTableColumns(900), 900, sortKey: key),
          isNull,
        );

        for (final label in const [
          'NAME / FOLDER',
          'FOLDER',
          'VERSION',
          'SIZE',
        ]) {
          final text = tester.renderObject<RenderParagraph>(find.text(label));
          expect(
            text.didExceedMaxLines,
            isFalse,
            reason: '$label was truncated with $key sorted',
          );
        }
      });
    }
  });

  // #740. The labels are translated, and the widths were picked for English:
  // they cut the last letter off "Izmijenjeno" and "Сигналы".
  group('every locale', () {
    final tables = <String, List<SizedColumn> Function(double)>{
      'apps': appsTableColumns,
      'deleted': (width) => layoutColumns(deletedColumns(), width, const []),
      for (final category in ArchiveCategory.values)
        category.name: (width) => visibleColumns(category, width, const []),
    };

    setUp(() => SharedPreferences.setMockInitialValues({}));

    /// That a column [width] wide has room for [label] beside the sort arrow.
    ///
    /// By what a letter takes in Roboto: this font's would be half as wide
    /// again. The first column takes what the others leave, so it is not asked.
    void expectRoom(String label, double width, String where) {
      final korean = RegExp('[가-힣]').allMatches(label).length;
      expect(
        width,
        greaterThanOrEqualTo(
          korean * 10.6 + (label.length - korean) * 6.6 + 20,
        ),
        reason: '"$label" in $where',
      );
    }

    for (final locale in L10n.supportedLocales) {
      testWidgets('in ${locale.languageCode}', (tester) async {
        await speak(locale);
        for (final MapEntry(key: table, value: columns) in tables.entries) {
          for (final width in widths) {
            final cols = columns(width);
            final where = '$table at $width';
            expect(await render(tester, cols, width), isNull, reason: where);
            for (final c in cols.skip(1)) {
              expectRoom(c.col.label, c.width, where);
            }
          }
        }
      });

      testWidgets('the file manager in ${locale.languageCode}', (tester) async {
        await speak(locale);
        for (final width in widths) {
          final cols = layoutFileColumns(fileColumns(), width, const []);
          for (final c in cols) {
            if (c.width case final room?) {
              expectRoom(c.col.label, room, 'the files at $width');
            }
          }
          for (final sorted in cols) {
            for (final scale in const [1.0, 2.0]) {
              await pumpFresh(
                tester,
                window: Size(width, 400),
                textScale: scale,
                home: Scaffold(
                  body: FileColumnHeader(
                    cols: cols,
                    sortKey: sorted.col.sortKey!,
                    sortAsc: true,
                    onSort: (_) {},
                  ),
                ),
              );
              expect(
                tester.takeException(),
                isNull,
                reason: '$width at $scale, by ${sorted.col.label}',
              );
            }
          }
        }
      });
    }
  });

  // Measured in Roboto Bold, with the arrow and the padding.
  test('the widest labels measured have room', () {
    expect(headerLabelWidth('Izmijenjeno'), greaterThan(91));
    expect(headerLabelWidth('Протоколы'), greaterThan(88));
    expect(headerLabelWidth('Сигналы'), greaterThan(73));
  });

  // No translation is Chinese yet, and its characters are wider than a letter.
  test('a Chinese label has room for its characters', () {
    expect(headerLabelWidth('修改时间'), greaterThan(4 * 10.6 + 20));
  });
}
