import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:flutter_test/flutter_test.dart';

import 'ratchet.dart';

/// Where [unit] calls `FlipperActivity()` bare - `new` and a prefixed import
/// are not seen. The one place that may is the extension that gives each
/// client its activity.
List<int> activitiesBuiltIn(CompilationUnit unit, String path) =>
    isExempt(path, const {'lib/services/flipper_activity.dart'})
    ? const <int>[]
    : linesWhere(unit, (node) => isUnqualifiedCall(node, 'FlipperActivity'));

/// What every bare `AppUpdateController(...)` in a unit is handed as
/// `activity`.
class _ActivityArguments extends RecursiveAstVisitor<void> {
  final List<String> handed = [];

  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (isUnqualifiedCall(node, 'AppUpdateController')) {
      handed.add(
        namedArgument(
              node.argumentList,
              'activity',
            )?.argumentExpression.toSource() ??
            '(none)',
      );
    }
    super.visitMethodInvocation(node);
  }
}

/// The update asks about the work the app counts on its one client, so it
/// has to read that client's activity, and no other.
///
/// Source guards, because `_initCore` and `_runApp` cannot run in a test: a
/// controller built on `FlipperActivity()` instead of `client.activity`
/// passes every behavioural test there is while the question it exists for
/// never comes (#549).
void main() {
  test("every activity is a client's", () {
    final found = countAcrossLib(activitiesBuiltIn);
    expectWithinBudget(
      counted: found.counted,
      budget: const <String, int>{},
      sites: found.sites,
      budgetFile: 'test/flipper_activity_wired_test.dart',
      why:
          "The app's update asks about the work counted on the app's one "
          'client, through client.activity; an activity built anywhere else '
          'counts work that question never sees (#549).',
    );
  });

  test("the app update reads the app client's activity", () {
    const path = 'lib/main.dart';
    final unit = parseUnit(File(path).readAsStringSync(), path: path);
    final arguments = _ActivityArguments();
    unit.accept(arguments);
    expect(arguments.handed, ['client.activity']);
  });
}
