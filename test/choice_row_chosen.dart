// How a picker's row is drawn - chosen or not, available or not - read from
// the row, for a page's own test.
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/choice_row.dart';

/// Whether the [ChoiceRow] holding [label] is drawn as the chosen option.
///
/// A [Finder] rather than a string, because a dropdown's current value is
/// on screen twice once its dialog is open, and the caller has to say which.
/// Reads the row's `selected` rather than its icon, so which mark stands for
/// "chosen" stays `choice_row_test.dart`'s business.
bool drawnChosen(WidgetTester tester, Finder label) =>
    _rowOf(tester, label).selected;

/// Whether the [ChoiceRow] holding [label] is drawn as one that can be
/// chosen, for a page whose list goes unavailable while it is busy. Reads
/// `enabled` rather than the opacity or the semantics, so how an unavailable
/// row looks stays `choice_row_test.dart`'s business. #682.
bool drawnEnabled(WidgetTester tester, Finder label) =>
    _rowOf(tester, label).enabled;

ChoiceRow _rowOf(WidgetTester tester, Finder label) => tester.widget<ChoiceRow>(
  find.ancestor(of: label, matching: find.byType(ChoiceRow)),
);
