import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/cardlist.dart';
import 'package:qunleashed/pages/tools/overview/models/tool.dart';
import 'package:qunleashed/pages/tools/overview/page.dart';
import 'package:qunleashed/services/localization/l10n.dart';
import 'package:qunleashed/theme/theme.dart';

import 'view_size.dart';

void main() {
  testWidgets('the NFC tools have a section of their own', (tester) async {
    sizeView(tester, const Size(900, 2400));
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.dark, const Color(0xFFCC241D)),
        home: const ToolsPage(),
      ),
    );
    await tester.pump();

    Finder section(String header) => find.ancestor(
      of: find.text(header),
      matching: find.byType(GroupedCardList<ToolItemModel>),
    );
    void expectIn(String header, List<String> tools, {required bool held}) {
      for (final tool in tools) {
        expect(
          find.descendant(of: section(header), matching: find.text(tool)),
          held ? findsOneWidget : findsNothing,
          reason: '$tool ${held ? 'in' : 'out of'} $header',
        );
      }
    }

    final nfc = [l10n.toolMifare, l10n.toolReaderKeys, l10n.toolUlcRecovery];
    expectIn(l10n.toolsGroupNfc, nfc, held: true);
    expectIn(l10n.toolsGroupFileUtils, nfc, held: false);
    // Its keys are for RFID tags too.
    expectIn(l10n.toolsGroupFileUtils, [l10n.toolKeyDicts], held: true);
    expectIn(l10n.toolsGroupNfc, [l10n.toolKeyDicts], held: false);
  });
}
