import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/key_cap.dart';
import 'package:qunleashed/theme/theme.dart';

void main() {
  final theme = buildAppTheme(Brightness.dark, const Color(0xFFCC241D));
  final colors = theme.extension<QAppColors>()!;

  Future<void> show(WidgetTester tester, Widget child) => tester.pumpWidget(
    MaterialApp(
      theme: theme,
      home: Scaffold(body: Center(child: child)),
    ),
  );

  Color? border(WidgetTester tester) =>
      ((tester
                          .widget<Container>(
                            find.descendant(
                              of: find.byType(KeyCap),
                              matching: find.byType(Container),
                            ),
                          )
                          .decoration!
                      as BoxDecoration)
                  .border!
              as Border)
          .top
          .color;

  testWidgets("takes its button's ink, and is no part of its name", (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await show(
      tester,
      FilledButton(
        onPressed: () {},
        child: const Row(
          mainAxisSize: MainAxisSize.min,
          children: [Text('It opened'), KeyCap('O')],
        ),
      ),
    );

    final ink = tester.widget<Text>(find.text('O')).style?.color;
    expect(ink, colors.onAccent);
    expect(border(tester), colors.onAccent);
    expect(find.bySemanticsLabel('It opened'), findsOneWidget);
    handle.dispose();
  });

  testWidgets('outside a button, is in the secondary ink', (tester) async {
    await show(tester, const KeyCap('N'));

    expect(tester.widget<Text>(find.text('N')).style?.color, isNotNull);
    expect(border(tester), tester.widget<Text>(find.text('N')).style?.color);
  });

  testWidgets(
    'a desktop has a keyboard',
    (tester) async => expect(hasKeyboard, isTrue),
    variant: const TargetPlatformVariant({
      TargetPlatform.windows,
      TargetPlatform.linux,
      TargetPlatform.macOS,
    }),
  );

  testWidgets(
    'a phone has none',
    (tester) async => expect(hasKeyboard, isFalse),
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );
}
