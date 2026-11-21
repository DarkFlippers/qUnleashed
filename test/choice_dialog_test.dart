import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/dialogs/choice.dart';
import 'package:qunleashed/theme/theme.dart';

/// The shared single-choice picker on its own, outside the settings page it
/// came from: a row's tap opens the dialog, and the option tapped in it is
/// what the setting is asked to apply.
void main() {
  testWidgets('picking an option applies that option and closes the dialog', (
    tester,
  ) async {
    final applied = <QChoice<String>>[];
    final spec = QChoiceSpec<String>(
      icon: Icons.tune,
      title: 'Flavour',
      current: 'a',
      options: const [
        QChoiceOption('a', 'Apple'),
        QChoiceOption('b', 'Banana', subtitle: 'Yellow'),
      ],
      what: '[Test] pick flavour',
      apply: (choice) async => applied.add(choice),
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.dark, const Color(0xFFCC241D)),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: spec.openDialog(context),
              child: Text(spec.currentTitle),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Apple'));
    await tester.pumpAndSettle();
    expect(find.byType(QChoiceDialog<String>), findsOneWidget);

    await tester.tap(find.text('Banana'));
    await tester.pumpAndSettle();

    expect(applied, [(value: 'b', text: null)]);
    expect(find.byType(QChoiceDialog<String>), findsNothing);
  });
}
