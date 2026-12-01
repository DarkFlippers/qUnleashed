// A guard on `SvgPicture` constructions that pass no `errorBuilder`. Budget
// zero everywhere but the one file that owns the builder.
//
// No ordinal, for the reason `picker_guard_test.dart` gives: the checkable
// claim is `budget: const <String, int>{}` in `main`, not a number in a
// comment that nothing reads.
//
// **What goes wrong without it, and why a guard rather than a fixed test**:
// `QSvg`'s doc comment in `lib/components/icon.dart` is the single copy of
// that, deliberately - it was told three times in reworded form and the drift
// showed up at once. The short version is that a missing `errorBuilder` makes
// a failed load render nothing and record nothing, that it used to *also*
// reach the zone as a fatal until `vector_graphics` 1.2.6 stopped it, and that
// a dependency bump can therefore take the loud half away again without
// anybody noticing the quiet half is still there. Before #506 all 28
// loading `SvgPicture` constructions under `lib/` were in that state - 27
// `.asset` calls and the one `.memory` in `remote_image.dart`.
//
// **Why a budget of zero was available.** It is a guard and not a ratchet
// because there is no legacy to drain: #506 moved all 26 sites outside
// `components/icon.dart` onto `QSvg` in one change, so zero was both the
// count on the day it landed and the target.
//
// **What it cannot see**, and both are false negatives:
//
//  * **A builder reached through a variable.** `errorBuilder: _onError` counts
//    as present, and it is - but `errorBuilder: maybeNull` counts as present
//    too, and that one is a hole. Closing it needs types and this runs on the
//    parsed unit. No site spells it that way; the unit tests below pin the
//    shapes that are checked rather than claiming the set is complete.
//  * **A `SvgPicture` built by something other than a constructor call** - a
//    factory in another package, or a local alias. Resolving either needs
//    types for the same reason.
//
// The exemption is `lib/components/icon.dart` and is deliberately a file and
// not a pattern: `QSvg` is the place every *asset* goes through. It is not the
// only builder in `lib/` - `remote_image.dart` supplies one for the bytes it
// downloads, which cannot use `QSvg` - and that site is counted by this rule
// like any other, because it has one. A second exemption is a design change
// and should be argued for in a pull request, not added here.
//
// `isExempt` matches on the path's tail, so this also spares a future
// `lib/<anything>/components/icon.dart`. Inherited from `ratchet.dart` rather
// than chosen, and stated because "a file" above is stricter than what runs.
//
// **Three things this rule cannot catch, all covered elsewhere.** The first
// two were found by mutating the code rather than by reading it, the third by a
// review. None is a gap in the suite, but each is a gap here, and a reader who
// assumes otherwise will trust a green run further than it goes:
//
//  1. **The builder being deleted from the exempt file.** Removing it from
//     `QSvg` leaves this rule green by construction - it is the one file not
//     counted - and `svg_load_failure_test.dart` fails three cases.
//  2. **A builder that renders a fallback and records nothing.** That is the
//     original defect wearing the right shape: `errorBuilder` is present, so
//     the argument check above is satisfied, and the failure is silent again.
//     Also three failures in `svg_load_failure_test.dart`, and it is the
//     reason that file exists rather than this one being thought sufficient.
//  3. **A builder that is present and correct and still never runs.** An
//     element that swaps a loaded asset for a broken one keeps painting the
//     old glyph, because `vector_graphics` holds its picture through the
//     failure and checks for it first. No rule over the source can see that;
//     it is pinned as known behaviour in `svg_load_failure_test.dart` and
//     filed as #510.
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:flutter_test/flutter_test.dart';

import 'ratchet.dart';

/// The file that owns the `errorBuilder`, and the only one allowed to omit it.
const Set<String> _exempt = <String>{'lib/components/icon.dart'};

/// Whether [name] is one of the `SvgPicture` constructors that loads bytes.
///
/// Every one of them can fail, and each fails in its own way - an asset the
/// bundle does not hold, a file that is gone, a network error, bytes that do
/// not parse. `SvgPicture.string` is in the list because an SVG assembled at
/// runtime is exactly as parseable-or-not as one read from disk.
bool _loadsBytes(String name) => const <String>{
  'SvgPicture',
  'asset',
  'file',
  'memory',
  'network',
  'string',
}.contains(name);

/// Whether [arguments] carries no `errorBuilder`.
bool _omitsBuilder(ArgumentList arguments) =>
    namedArgument(arguments, 'errorBuilder') == null;

/// The lines in [unit] holding a `SvgPicture` with no `errorBuilder`.
List<int> unguardedSvgIn(CompilationUnit unit, String path) {
  if (isExempt(path, _exempt)) return const <int>[];
  final visitor = _SvgVisitor(unit);
  unit.accept(visitor);
  return visitor.lines..sort();
}

/// Finds the sites in both of the shapes an unresolved construction takes.
///
/// `SvgPicture.asset(...)` is a *named constructor*, but nothing here resolves
/// types, and the parser cannot tell one from a static method on a class of
/// that name - so it hands back a [MethodInvocation] with `SvgPicture` as the
/// target. `SvgPicture(...)` arrives the same way with no target at all. Only
/// an explicit `const` or `new` produces an [InstanceCreationExpression].
///
/// All three are visited, which is the arrangement `client_reach_budget_test`
/// arrived at for the same reason and for the same ambiguity. Visiting only
/// the creation expression is the mistake this comment exists to stop being
/// made twice: it matches none of the 27 sites that prompted #506, and the
/// rule then passes by looking at nothing.
class _SvgVisitor extends RecursiveAstVisitor<void> {
  _SvgVisitor(this.unit);

  final CompilationUnit unit;
  final List<int> lines = <int>[];

  void _record(int offset) =>
      lines.add(unit.lineInfo.getLocation(offset).lineNumber);

  @override
  void visitMethodInvocation(MethodInvocation node) {
    final name = node.methodName.name;
    final isNamed = isCallOnClass(node, 'SvgPicture') && _loadsBytes(name);
    // The unnamed constructor, bare or behind an import prefix. The prefixed
    // spelling - `svg.SvgPicture(loader)` - arrives as this node with the
    // *prefix* as the target, so `isCallOnClass` reads `svg` as the class and
    // says no, and a `target == null` test says no as well. It slipped a
    // budget-zero guard until a review found it, and the comment two
    // paragraphs below claimed `as svg` could not hide a site - which held
    // for every other spelling and not for this one.
    final isUnnamed =
        name == 'SvgPicture' &&
        (node.target == null || node.target is SimpleIdentifier);
    if ((isNamed || isUnnamed) && _omitsBuilder(node.argumentList)) {
      _record(node.offset);
    }
    super.visitMethodInvocation(node);
  }

  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    // The `const`/`new` spelling. `isCreationOfClass` is the sibling of
    // `isCallOnClass` above and handles the prefixed import, so `as svg`
    // cannot zero out a file.
    if (isCreationOfClass(node, 'SvgPicture') &&
        _loadsBytes(node.constructorName.name?.name ?? 'SvgPicture') &&
        _omitsBuilder(node.argumentList)) {
      _record(node.offset);
    }
    super.visitInstanceCreationExpression(node);
  }
}

/// The lines in [unit] calling `recordSvgLoadFailure`.
///
/// A second rule, over the *reporter* rather than over the widget. The rule
/// below counts `SvgPicture`s with no `errorBuilder`; a hand-rolled builder
/// that calls the reporter directly passes it, so without this the claim in
/// `recordSvgLoadFailure`'s own doc - that a guard keeps it to its two call
/// sites - is not checkable. Budgeted rather than banned because the two that
/// exist are both legitimate: `QSvg` is the asset door and `SafeNetworkSvg`
/// renders bytes that cannot use it.
List<int> svgFailureReportersIn(CompilationUnit unit, String path) {
  final visitor = _ReporterVisitor(unit);
  unit.accept(visitor);
  return visitor.lines..sort();
}

class _ReporterVisitor extends RecursiveAstVisitor<void> {
  _ReporterVisitor(this.unit);

  final CompilationUnit unit;
  final List<int> lines = <int>[];

  @override
  void visitMethodInvocation(MethodInvocation node) {
    // Unqualified only. The declaration in `icon.dart` is not an invocation,
    // and nothing calls it through a prefix today; a prefixed call would be
    // invisible here, which is the same blind spot `isCallOnClass` names.
    if (node.target == null && node.methodName.name == 'recordSvgLoadFailure') {
      lines.add(unit.lineInfo.getLocation(node.offset).lineNumber);
    }
    super.visitMethodInvocation(node);
  }
}

void main() {
  test('the failure reporter keeps to its two call sites', () {
    final found = countAcrossLib(svgFailureReportersIn);
    expectWithinBudget(
      counted: found.counted,
      budget: const <String, int>{'components': 2},
      sites: found.sites,
      budgetFile: 'test/svg_error_builder_guard_test.dart',
      why:
          'recordSvgLoadFailure is public only because the bound it feeds '
          'lives on a private cache, and a third caller is the point at which '
          'that bound should move to LogService instead (#509). Render SVGs '
          'through QSvg, which reports for you. The two counted sites are '
          'QSvg itself and SafeNetworkSvg, whose downloaded bytes cannot use '
          'it.',
    );
  });

  test('every SvgPicture outside the icon component takes an errorBuilder', () {
    final found = countAcrossLib(unguardedSvgIn);
    expectWithinBudget(
      counted: found.counted,
      budget: const <String, int>{},
      sites: found.sites,
      budgetFile: 'test/svg_error_builder_guard_test.dart',
      why:
          'A SvgPicture with no errorBuilder renders nothing and records '
          'nothing when the asset will not load: vector_graphics stores the '
          'error and its build reads it only when a builder exists, so the '
          'icon silently vanishes (QUNLEASHED-2X, -2W). Use QSvg from '
          'components/icon.dart, which supplies the builder and keeps the '
          'failure once per asset through _RasterIconCache - a line at the '
          'call site cannot have that bound, because a failed load is '
          're-asked on every rebuild and LogService folds only a consecutive '
          'identical body (ADR 0013 section 5).',
    );
  });

  // The visitor's own cases. Over a tree that is already at zero the rule
  // above only ever runs its passing path, so without these nothing
  // demonstrates that it can see a site at all - the shape CLAUDE.md warns
  // about, where a test passes on a mechanism other than the one it names.
  group('the visitor', () {
    List<int> linesIn(String source) =>
        unguardedSvgIn(parseUnit(source, path: 'lib/x.dart'), 'lib/x.dart');

    test('counts a bare asset call', () {
      expect(linesIn("final w = SvgPicture.asset('a.svg');"), [1]);
    });

    test('counts the unnamed constructor', () {
      expect(linesIn('final w = SvgPicture(loader);'), [1]);
    });

    test('counts the unnamed constructor behind an import prefix', () {
      // The hole a review found. Every other case here resolves through
      // `isCallOnClass`, which reads the target as the class; this one has the
      // prefix there instead.
      expect(linesIn('final w = svg.SvgPicture(loader);'), [1]);
    });

    test('counts the const spelling, which is the creation-expression branch', () {
      // `SvgPicture`'s unnamed constructor is const, so this is legal and is
      // the only shape that reaches `visitInstanceCreationExpression`. Without
      // it that branch is dark and the shared `isCreationOfClass` is unproven
      // from this file.
      expect(linesIn('final w = const SvgPicture(loader);'), [1]);
    });

    test('counts the other loading constructors', () {
      expect(
        linesIn('''
final a = SvgPicture.file(f);
final b = SvgPicture.memory(bytes);
final c = SvgPicture.network(url);
final d = SvgPicture.string(svg);
'''),
        [1, 2, 3, 4],
      );
    });

    test('spares a call that passes an errorBuilder', () {
      expect(
        linesIn(
          "final w = SvgPicture.asset('a.svg', "
          'errorBuilder: (_, _, _) => const SizedBox.shrink());',
        ),
        isEmpty,
      );
    });

    test('a placeholderBuilder is not an errorBuilder', () {
      expect(
        linesIn(
          "final w = SvgPicture.asset('a.svg', "
          'placeholderBuilder: (_) => const SizedBox.shrink());',
        ),
        [1],
      );
    });

    test('spares the file that owns the builder', () {
      const source = "final w = SvgPicture.asset('a.svg');";
      expect(
        unguardedSvgIn(
          parseUnit(source, path: 'lib/components/icon.dart'),
          'lib/components/icon.dart',
        ),
        isEmpty,
      );
    });

    test('ignores an unrelated widget', () {
      expect(linesIn("final w = Image.asset('a.png');"), isEmpty);
    });
  });
}
