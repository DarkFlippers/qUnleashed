// A guard on `SvgPicture` constructions that pass no `errorBuilder`. Budget
// zero everywhere but the one file that owns the builder.
//
// No ordinal, for the reason `picker_guard_test.dart` gives: the checkable
// claim is `budget: const <String, int>{}` in `main`, not a number in a
// comment that nothing reads.
//
// **What goes wrong without it.** `SvgPicture`'s `errorBuilder` is optional,
// and with it null a failed load is kept and then dropped. `vector_graphics`
// catches the error into `_handleError`, which stores it in state, and its
// `build` reads that state only in the branch guarded by
// `widget.errorBuilder != null`. So the picture is simply absent: nothing
// renders, nothing is written down, in any build. That is the catch that
// records nothing - CLAUDE.md's first anti-pattern - and before #506 every one
// of the 27 `SvgPicture.asset` calls under `lib/` was one.
//
// **It used to fail loudly instead, which is how it was found.** Up to
// `vector_graphics` 1.2.2 - the version 0.17.2 shipped - `_loadPicture` left
// the future its `whenComplete` returns unlistened, and that future carries
// the same rejection. With no listener it reached the zone, so
// `PlatformDispatcher.onError` filed a missing icon as a fatal crash once per
// paint: 406 of them on one release from three Windows machines, QUNLEASHED-2X
// and -2W. 1.2.6 added the `.ignore()` that stops it and #492 brought it in.
// The flood was upstream's; the silence it left behind is ours, and a
// dependency bump can take the loud half away again without anybody noticing
// the quiet half is still there. Hence a guard rather than a fixed test.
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
// not a pattern: `QSvg` is the one place that supplies the builder, and
// `QIcon`'s unsized branch goes through it. A second exemption is a design
// change and should be argued for in a pull request, not added here.
//
// **Two things this rule cannot catch, both covered elsewhere, and both found
// by mutating the code rather than by reading it.** Neither is a gap in the
// suite, but each is a gap here, and a reader who assumes otherwise will trust
// a green run further than it goes:
//
//  1. **The builder being deleted from the exempt file.** Removing it from
//     `QSvg` leaves this rule green by construction - it is the one file not
//     counted - and `svg_load_failure_test.dart` fails three cases.
//  2. **A builder that renders a fallback and records nothing.** That is the
//     original defect wearing the right shape: `errorBuilder` is present, so
//     the argument check above is satisfied, and the failure is silent again.
//     Also three failures in `svg_load_failure_test.dart`, and it is the
//     reason that file exists rather than this one being thought sufficient.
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
    final isUnnamed = node.target == null && name == 'SvgPicture';
    if ((isNamed || isUnnamed) && _omitsBuilder(node.argumentList)) {
      _record(node.offset);
    }
    super.visitMethodInvocation(node);
  }

  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    // The `const`/`new` spelling. A prefixed import carries the type's own
    // name here too, so `as svg` cannot zero out a file.
    if (node.constructorName.type.name.lexeme == 'SvgPicture' &&
        _loadsBytes(node.constructorName.name?.name ?? 'SvgPicture') &&
        _omitsBuilder(node.argumentList)) {
      _record(node.offset);
    }
    super.visitInstanceCreationExpression(node);
  }
}

void main() {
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
