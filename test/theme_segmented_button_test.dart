import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/theme/theme.dart';

void main() {
  for (final brightness in Brightness.values) {
    testWidgets('a selected segment takes the accent, not the stock teal '
        '(${brightness.name})', (tester) async {
      const accent = Color(0xFFCC241D);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(brightness, accent),
          home: Scaffold(
            body: SegmentedButton<int>(
              segments: const [
                ButtonSegment(value: 4, label: Text('4')),
                ButtonSegment(value: 7, label: Text('7')),
              ],
              selected: const {4},
              onSelectionChanged: (_) {},
            ),
          ),
        ),
      );
      final colors = tester.element(find.text('4')).appColors;
      Material segment(String label) => tester.widget<Material>(
        find
            .ancestor(of: find.text(label), matching: find.byType(Material))
            .first,
      );

      expect(segment('4').color, colors.accent);
      expect(segment('7').color, isNot(colors.accent));
      final label = tester.widget<RichText>(
        find.descendant(of: find.text('4'), matching: find.byType(RichText)),
      );
      expect(label.text.style?.color, colors.onAccent);
    });
  }
}
