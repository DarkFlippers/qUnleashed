// No future is dropped that can still fail.
//
// `test/dropped_futures.dart` says what that is and how it is told; this holds
// `lib/` to none. The lint `discarded_futures` cannot do this: it does not see
// a function handed over as a callback, and it flags the rest whether they can
// fail or not. Its cheap fix is a bare `unawaited(...)`, which
// `unawaited_budget_test.dart` holds down. #224
//
// When this fails, one of three is right, in this order:
//
//  1. Somebody is waiting for it: catch it where it happens and say so on
//     screen.
//  2. Nobody is: `guarded('[Area] what it was doing', ...)`, which names it in
//     the log.
//  3. It cannot fail, and this does not know: a line in `_cannotFail`, with
//     why. For a call into a package only - code in `lib/` is read.
import 'package:flutter_test/flutter_test.dart';

import 'dropped_futures.dart';
import 'ratchet.dart';

/// Pieces of code, each the body of a function of its own, and whether the
/// future dropped in it is one that can fail.
const Map<String, (bool, String)> _cases = {
  'a call that throws': (true, 'fails();'),
  'one that throws further down': (true, 'callsFails();'),
  'one that hands on what fails': (true, 'returnsFails();'),
  'a call that catches its own': (false, 'catches();'),
  'one whose catch is for something else': (true, 'catchesFormat();'),
  'one whose catch lets everything by': (true, 'rethrows();'),
  'one whose catch lets some by': (false, 'rethrowsSome();'),
  'one that throws from its finally': (true, 'failsInFinally();'),
  'a guarded one': (false, "guarded('x', fails);"),
  'one with catchError': (false, 'fails().catchError((_) {});'),
  'one with catchError for some': (
    true,
    'fails().catchError((_) {}, test: (e) => flag);',
  ),
  'one with an onError for then': (
    false,
    'fails().then((_) {}, onError: (_) {});',
  ),
  'one with a then only': (true, 'fails().then((_) {});'),
  'a then that fails itself': (true, 'catches().then((_) => fails());'),
  'a function by name for then': (true, 'catches().then(failsWith);'),
  'a function that returns nothing by name for then': (
    false,
    'catches().whenComplete(ChangeNotifier().dispose);',
  ),
  'one that ends in a call that never returns': (true, 'throwsOn();'),
  'a call nothing is known about': (true, "File('x').readAsString();"),
  'a dialog': (false, 'showDialog<void>(context: context, builder: page);'),

  // Nobody looks at what an arrow returns, or at a call in a cascade.
  'an arrow that returns nothing': (true, 'void f() => fails(); f();'),
  'a harmless one': (false, 'void f() => catches(); f();'),
  'an async body that returns nothing': (
    true,
    'void f() async { await fails(); } f();',
  ),
  'a call in a cascade': (true, 'Holder(fails)..run();'),

  // Handed over as a callback.
  'a function for a button': (true, 'button(fails);'),
  'an async closure for a button': (true, 'button(() async => fails());'),
  'an arrow for a button': (true, 'button(() => fails());'),
  'a harmless function for a button': (false, 'button(catches);'),
  'either of two for a button': (true, 'button(flag ? catches : fails);'),
  'an arrow for a button that can be off': (
    true,
    'button(flag ? null : () => fails());',
  ),
  'one of several for a button': (
    true,
    'button(switch (flag) { true => catches, false => fails });',
  ),
  'harmless ones for a button': (
    false,
    'button(switch (flag) { true => catches, false => () => catches() });',
  ),
  'a function that hands out one for a button': (
    true,
    'VoidCallback f() { return fails; } button(f());',
  ),
  'a function that hands out an arrow': (
    true,
    'VoidCallback f() => () => fails(); button(f());',
  ),
  'a function kept in a variable': (true, 'VoidCallback f = fails; f();'),

  'a pull to refresh': (
    true,
    'RefreshIndicator(onRefresh: fails, child: page(context));',
  ),
  'a harmless one to refresh': (
    false,
    'RefreshIndicator(onRefresh: () => catches(), child: page(context));',
  ),

  // Followed through what is passed on.
  'a function that is given one that fails': (true, 'runs(fails);'),
  'a function that is given a harmless one': (false, 'runs(catches);'),
  'one given through two calls': (true, 'runsTwice(() => runs(fails));'),
  'one that is not given anything': (false, 'mayRun();'),
  'one whose default fails': (true, 'runsDefault();'),
  'one given to a function inside another': (true, 'runsInside(fails);'),
  'a harmless one given to that': (false, 'runsInside(catches);'),
  'a wait for one that fails': (true, 'Future.wait([catches(), fails()]);'),
  'a wait for whichever it is': (
    true,
    'button(() => switch (flag) { true => catches(), false => fails() });',
  ),
  'a wait for harmless ones': (false, 'Future.wait([catches(), catches()]);'),
  'a wait for one of each': (true, 'Future.wait(names.map(failsWith));'),
  'a wait for a harmless one of each': (
    false,
    'Future.wait(names.map((_) => catches()).toList());',
  ),
  'a wait for a list with a loop': (
    true,
    'Future.wait([for (final _ in names) if (flag) catches() else fails()]);',
  ),
  'a harmless list with a loop': (
    false,
    'Future.wait([for (final _ in names) catches(), ...[catches()]]);',
  ),
  'a wait for a list that was filled': (
    true,
    'final all = [catches()]; all.add(fails()); Future.wait(all);',
  ),
  'a field that was given one': (true, 'Holder(fails).run();'),
  'a harmless field': (false, 'Quiet(catches).run();'),
  'a field that was set in the constructor': (true, 'Given(fails).run();'),
  'a harmless one set there': (false, 'QuietGiven(catches).run();'),
  'a getter that hands one out': (true, 'handedOut();'),
  'a future kept in a map': (true, 'kept[1] = fails(); waitsForKept();'),
  'a harmless one kept there': (
    false,
    'quiet[1] = catches(); waitsForQuiet();',
  ),
  'one that calls itself': (false, 'callsItself();'),
  'a wait that is only ever let go': (false, 'waitsForOpened();'),
  'a wait that is ended with an error': (true, 'waitsForFailed();'),
};

const String _code = '''
import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:qunleashed/services/guarded.dart';

late bool flag;
late List<String> names;
late BuildContext context;
Widget page(BuildContext _) => const SizedBox();
void button(VoidCallback? onPressed) {}

Future<void> fails() async => throw StateError('x');
Future<void> failsWith(Object? _) => fails();
Future<void> throwsOn() async {
  try { await fails(); } catch (e, st) { Error.throwWithStackTrace(e, st); }
}
Future<void> callsFails() async { await fails(); }
Future<void> returnsFails() { return fails(); }
Future<void> catches() async { try { await fails(); } catch (_) {} }
Future<void> catchesFormat() async {
  try { await fails(); } on FormatException catch (_) {}
}
Future<void> rethrows() async {
  try { await fails(); } catch (_) { flag = true; rethrow; }
}
Future<void> rethrowsSome() async {
  try { await fails(); } catch (e) { if (e is OutOfMemoryError) rethrow; }
}
Future<void> failsInFinally() async {
  try { await fails(); } catch (_) {} finally { await fails(); }
}

Future<void> runs(Future<void> Function() body) async { await body(); }
Future<void> runsTwice(Future<void> Function() body) => runs(body);
Future<void> mayRun([Future<void> Function()? body]) async => body?.call();
Future<void> runsDefault({Future<void> Function() body = fails}) => body();
Future<void> runsInside(Future<void> Function() body) {
  Future<void> run() async { await body(); }
  return run();
}

class Holder {
  Holder(this.body);
  final Future<void> Function() body;
  Future<void> run() => body();
}
class Quiet {
  Quiet(this.body);
  final Future<void> Function() body;
  Future<void> run() => body();
}
class Given {
  Given(Future<void> Function() body) : _body = body;
  final Future<void> Function() _body;
  Future<void> run() => _body();
}
class QuietGiven {
  QuietGiven(Future<void> Function() body) : _body = body;
  final Future<void> Function() _body;
  Future<void> run() => _body();
}

Future<void> Function() get handedOut => fails;
final Map<int, Future<void>> kept = {};
Future<void> waitsForKept() async { await kept[1]; }
final Map<int, Future<void>> quiet = {};
Future<void> waitsForQuiet() async { await quiet[1]; }
Future<void> callsItself() async { if (flag) await callsItself(); }

final opened = Completer<void>();
Future<void> waitsForOpened() async { await opened.future; }
final failed = Completer<void>()..future.ignore();
Future<void> waitsForFailed() async { await failed.future; }
void ends() { opened.complete(); failed.completeError('x'); }
''';

void main() {
  // Not on disk: it is read as if it were, beside the code it calls.
  const casesPath = 'lib/dropped_future_cases.dart';

  late List<DroppedFuture> found;
  Iterable<DroppedFuture> inCase(int index) => found.where(
    (future) => future.path == casesPath && future.within == 'case$index',
  );

  setUpAll(() async {
    final bodies = [
      for (final (index, (_, body)) in _cases.values.indexed)
        'void case$index() { $body }',
    ];
    found = await findDroppedFutures(
      dartFilesUnderLib(),
      extra: {
        casesPath: [_code, ...bodies].join('\n'),
      },
    );
  });

  group('the rule', () {
    for (final (index, MapEntry(key: name, value: (counted, body)))
        in _cases.entries.indexed) {
      test('${counted ? 'counts' : 'leaves'} $name', () {
        final dropped = inCase(index);
        // Or it was not looked at.
        expect(dropped, isNotEmpty, reason: body);
        expect(
          dropped.where((future) => future.failure != null),
          counted ? isNotEmpty : isEmpty,
          reason: body,
        );
      });
    }

    test('names the calls that lead to the failure', () {
      expect(
        inCase(1).single.failure,
        "callsFails > fails > throw StateError('x')",
      );
    });
  });

  test('no future in lib/ is dropped that can still fail', () {
    final inLib = found.where((future) => future.path != casesPath);
    // A walk that read nothing would find nothing wrong.
    expect(inLib.length, greaterThan(200));

    final counted = <String, int>{};
    final sites = <String, List<String>>{};
    for (final future in inLib) {
      if (future.failure == null) continue;
      final area = areaOf(future.path);
      counted.update(area, (n) => n + 1, ifAbsent: () => 1);
      sites.putIfAbsent(area, () => []).add('$future');
    }
    expectWithinBudget(
      counted: counted,
      budget: const {},
      sites: sites,
      budgetFile: 'test/dropped_future_guard_test.dart',
      why:
          'a future nobody holds still fails, and then the log says '
          '[uncaught] with no operation, Sentry gets a crash and the user sees '
          'nothing.\n'
          'Catch it where it happens and say so on screen, or wrap it in '
          'guarded with the operation it was doing. Under each is the way it '
          'can fail; the head of this file says what to do when it cannot.',
    );
  });
}
