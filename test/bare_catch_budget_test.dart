// A ratchet on failures caught and then not written down anywhere.
//
// `catch (_) {}` is the shape: something failed, the catch ran, and nothing
// survives it - no log, no state, no exception. Whatever the UI was waiting on
// is still waiting, and a bug report has nothing in it. #118 was three
// firmware surfaces latched on "Checking…" until the app restarted, each
// behind one of these.
//
// This exists as much for what it stops as for what it counts. The log budget
// in `log_level_budget_test.dart` counts failures reported only at a level a
// release build drops, and its own header records the hole: deleting a counted
// log leaves a bare catch behind and lowers that number, so the cheapest way
// to go green was to make the code worse. It is not any more - the log falls,
// this rises, and the run is red either way. #117 asked for exactly this.
//
// ADR 0008 is the decision, and it is worth repeating here because the number
// invites the wrong reading: the target is the catches that leave a screen
// unresolved, not the count. A `mkdir` of a directory that already exists and
// a temp-file cleanup are both fine, and both are in the figures below.
//
// What it cannot see:
//
//  * A catch that logs at `info` and nothing else. That is a failure lost in a
//    release build just as surely, and it is the other ratchet's number.
//  * A catch that writes into a field nobody reads, or one the failure itself
//    prevents anyone from reaching. #110 is a whole area of those.
//  * `onError:` callbacks, `.catchError((_) => null)` and a `Future` simply
//    dropped. None of them is a catch clause, and all of them lose a failure.
//  * A `try` with no catch at all around something that cannot throw today.
//
// And one that makes it a shape rather than a measure: a body holding only a
// comment is empty to the parser. `pages/tools/infrared/local_repo.dart:612`
// is one, and its comment is the reason it is deliberate - a directory that
// cannot be created fails the files inside it, and those are counted where
// they are written.
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:flutter_test/flutter_test.dart';

import 'ratchet.dart';

/// What each area held when the ratchet went in. Lower one when a slice lands.
///
/// No triage behind these yet, unlike the log budget's. They are a ceiling
/// taken on the day, and the first pass through them is #118's shape: a catch
/// on a path the UI is waiting on.
const Map<String, int> kBudget = {
  // Was 21, then 17. Four went from `archive/storage.dart` - the last device
  // and the two favourites lists are the user's own choices, and each used to
  // vanish between launches with nothing said anywhere. Three more went from
  // `http/app_http.dart`: reading the cache, writing it, and the legacy file
  // left behind by a migration.
  //
  // The two that stay in each are the ones the code earns. An icon is fetched
  // again when it is missing; a 304 re-stamp that fails costs one revalidation
  // round trip and the body on disk is valid either way; and the temp file a
  // failed store tries to clean up is already being reported by the rethrow
  // above it.
  //
  // Then three more from `storage/paths.dart`: the walk behind Settings ->
  // Storage reported a size short by whatever it could not read, and the
  // clear beside it reported success over files it had left. Both count and
  // say so once now.
  //
  // What is left is eleven, and two of them are as deliberate as a bare catch
  // gets. `localization/controller.dart` adds a `WidgetsBinding` observer
  // that a plain unit test has no binding for, and reporting it would fire in
  // every one of them. `storage/fap_icons.dart` caches an app icon that is
  // fetched again when it is missing - the same trade the archive's icon
  // cache makes.
  // And three from `assembler/remote_build_service.dart`: a cancel the server
  // never heard, a reply that could not be read, and a refusal the server
  // would not explain. The user was told a build failed in all three; what
  // was missing every time was why.
  //
  // Five left, and none is a screen left waiting: the two above, two in
  // `logging.dart` that cannot report a failure to report, and the temp file
  // a failed cache write tries to clean up, which its own rethrow already
  // covers.
  //
  // Then a sixth, `guarded.dart`'s innermost fallback, which is the same kind
  // as the two in `logging.dart`: it wraps the `LogService.error` that reports
  // an error whose `toString()` threw, so reaching it means the logger itself
  // is gone and there is nowhere left to write. Without it that second throw
  // escapes the `catchError` callback and rejects the future four queues are
  // promised cannot reject - losing the whole chain rather than one line,
  // which is the loss `guarded`'s own doc says the guard exists to prevent.
  //
  // And a seventh of the same kind, in `telemetry.dart`'s `_run`: the pair
  // `guarded.dart` has, around the `LogService.error` that reports a failure
  // to report. It was the one of the two that had no guard, and #333 widened
  // what reaches it - the `guarded` sink's string building is synchronous now,
  // so a throw there lands in `_run` rather than in `_record`'s sink-catch.
  // `_run` is `async` and `_guard` drops its future, so an unguarded throw
  // becomes the unlabelled `[uncaught]` that `_guard` exists to prevent.
  //
  // The eleventh is the temp-file cleanup this header calls fine:
  // `WindowsInstaller._deleteIfPossible`, for the update's files in %TEMP% -
  // old setups, one that failed its checksum, the last update's log, the note
  // of an update. Each is a file something may still hold for a moment (the
  // setup that installed this version, a scanner reading a fresh download),
  // and nothing waits on the delete. A file left behind costs disk; for the
  // note, it repeats a report that is still true; for the log, it may be
  // quoted for a later setup that died before writing its own.
  //
  // The twelfth is temp-file cleanup on the Flipper's card:
  // `FlipperKeyDictDevice._discard`, the `<dictionary>.tmp` a key dictionary
  // save wrote and then did not rename - because the dictionary changed on
  // the Flipper, or the rename's copy found it still there and never wrote
  // it. Both are rethrown to the page, which says so; that is the failure
  // that matters. A `.tmp` left behind is read back only when the dictionary
  // is missing or the start of it, which is what a rename cut short leaves
  // and seldom what a changed one is, and the next save's rename consumes it.
  'services': 12,
  // Was 12. Five went: a display that would not come up and said nothing
  // while the screen sat blank, a preview that failed the same way, a draft
  // folder left behind by "save as" and listed beside its own copy, and a
  // recording saved but not copied to the clipboard the user pressed for.
  //
  // The seven left are cleanup and retries, and each says so where it sits:
  // closing an API client before rebuilding it, two temp files deleted in a
  // `finally`, a `mkdir` of a folder that already exists, a directory that
  // could not be created and is counted where its files are written, and two
  // media-remote calls whose own bridge already logs.
  'pages/tools': 7,
  // The apps catalog and installer. Was 11 - the cached-catalogue loop in
  // `manifest_registry.dart` reads entry by entry now and says what it
  // dropped, which is the first half of #138. The four all-or-nothing list
  // decodes in `catalog_api.dart` are the other half and are not these.
  //
  // Then four more, and every one of them left a screen saying something that
  // was not so. The mirror walk behind the apps list showed whatever it had
  // reached as the whole list, so an app it never got to read as uninstalled,
  // and a file it could not stat read as zero bytes with no date. The
  // catalogue icon queue failed every icon in silence, one reason at a time.
  // And a delete the Flipper refused left a file on the card the app had
  // already forgotten.
  //
  // The six left are cleanup and second chances, and none of them is a screen
  // left waiting: a `mkdir` of a folder that already exists, a cached app
  // icon that is fetched again when it is missing, an embedded ATP icon that
  // renders as no icon, a temp zip deleted in a `finally`, the backup copy of
  // a .fap removed after the app itself is gone, and an `awaitName` that
  // falls through to the name the client already holds.
  'pages/apps': 6,
  // Was 3. The one that went is the copy of a map pin on the Flipper: the
  // save patched the file on the phone, pushed it to the device, and reported
  // success whether or not the push landed - so the pin moved on screen and
  // the Flipper kept the old coordinates with nothing saying the two had come
  // apart.
  //
  // The two left are both commented where they sit: a `mkdir` of a
  // destination that may already exist, and a location fix that has not
  // arrived yet, which the position stream behind it keeps asking for.
  //
  // Then 3, for `overview/controller.dart`'s
  // `on FlipperRpcStorageNotExistException` in the recursive walk. It is a
  // body holding only a comment, which this file's own header calls a shape
  // rather than a measure - and this is the shape that case wants. The clause exists
  // so the path is **not** added to `unread`, and doing nothing is the whole
  // of that: the firmware looked and there is no such directory, so there is
  // no failure to record and nothing further to do with it. A line here would
  // say a healthy Flipper is healthy, 13 times in three days, which is the
  // whole reason this clause exists.
  //
  // It would also raise no ratchet, which is worth saying so the number is not
  // read as bought: `log_level_budget_test.dart` counts `info` and
  // `caught_budget_test.dart` counts `caught`, and the level this would have
  // used is `warn`. The silence is argued, not traded.
  //
  // What the *consequence* costs is recorded instead, at `caught`, by
  // `_reportBulkDelete` - once per walk, and only when an absent directory
  // actually moved local keys to deleted.
  //
  // The sibling clause in the same change is not here, because it has a
  // statement to make: `_verifyScope` sets `ok = true` so the reconcile runs
  // on the empty listing the absent directory implies.
  'pages/archive': 3,
  // Was 2, and now empty. The temp directory was tens to hundreds of
  // megabytes of extracted firmware left in the system temp folder for good,
  // once per install whose cleanup failed; and the `mkdir` made "it is
  // already there" indistinguishable from a read-only /ext, a full card or
  // no card at all, which the upload two steps later then failed on with a
  // confusing write error. The second one is narrowed rather than removed -
  // a directory that exists still says nothing. #119.
  'pages/devices': 0,
  // A `mkdir` per path segment, walking down to the folder a write needs. Any
  // failure that is not "it is already there" fails that write, which reports.
  'pages/flibler': 1,
  // Was 1, and it was the last link in a chain with nothing after it: the
  // in-app browser falls back to the external one, and the external one fell
  // back to nothing at all. The user tapped a link and the app carried on as
  // though they had not.
  'components': 0,
};

const String kAdr =
    'https://github.com/DarkFlippers/qUnleashed/blob/main/docs/adr/'
    '0008-swallowed-errors.md';

/// Collects catch clauses whose body does nothing.
class _BareCatchVisitor extends RecursiveAstVisitor<void> {
  _BareCatchVisitor(this.unit);

  final CompilationUnit unit;
  final List<int> lines = [];

  @override
  void visitCatchClause(CatchClause node) {
    // The analyzer decides what a catch clause is, which is why this parses.
    // Dart spells an extension target and a mixin constraint `on Type {`,
    // exactly like a typed catch, and a text scan would count those too.
    if (node.body.statements.isEmpty) {
      lines.add(unit.lineInfo.getLocation(node.offset).lineNumber);
    }
    super.visitCatchClause(node);
  }
}

/// The lines of the counted clauses in [unit], in source order.
List<int> bareCatchLines(CompilationUnit unit) {
  final visitor = _BareCatchVisitor(unit);
  unit.accept(visitor);
  return visitor.lines;
}

/// Parses [source] and counts, for the rule's own tests.
List<int> linesIn(String source) => bareCatchLines(parseUnit(source));

void main() {
  group('the rule', () {
    test('is a catch that does nothing', () {
      expect(linesIn('void f() { try { g(); } catch (_) {} }'), hasLength(1));
      expect(linesIn('void f() { try { g(); } catch (e) {} }'), hasLength(1));
      expect(
        linesIn('void f() { try { g(); } on E catch (_) {} }'),
        hasLength(1),
      );
      expect(linesIn('void f() { try { g(); } on E {} }'), hasLength(1));
    });

    test('is not a catch that does something with it', () {
      expect(
        linesIn('void f() { try { g(); } catch (e) { log(e); } }'),
        isEmpty,
      );
      expect(
        linesIn('void f() { try { g(); } catch (_) { return; } }'),
        isEmpty,
      );
      expect(
        linesIn('void f() { try { g(); } catch (_) { rethrow; } }'),
        isEmpty,
      );
    });

    // A comment is not a statement, so a body that only explains itself is
    // empty here. That is the right answer - the explanation is why a budget
    // entry stays, not a reason the failure was recorded.
    test('counts a body that holds only a comment', () {
      expect(
        linesIn('void f() { try { g(); } catch (_) { /* on purpose */ } }'),
        hasLength(1),
      );
    });

    test('is not a finally that does nothing', () {
      expect(
        linesIn('void f() { try { g(); } finally {} }'),
        isEmpty,
        reason: 'a finally catches nothing, so it loses nothing',
      );
    });

    // `on Type {` is also how Dart spells an extension target and a mixin
    // constraint, and both are commonly empty.
    test('is not something that merely reads like one', () {
      expect(linesIn('extension E on S {}'), isEmpty);
      expect(linesIn('mixin M on B {}'), isEmpty);
    });

    test('follows the catch wherever it is nested', () {
      expect(
        linesIn('void f() { h(onTap: () { try { g(); } catch (_) {} }); }'),
        hasLength(1),
      );
      expect(
        linesIn(
          'void f() { try { g(); } catch (_) { try { h(); } catch (_) {} } }',
        ),
        hasLength(1),
        reason: 'the outer one does something: it tries again',
      );
    });

    test('reports the line the catch is on', () {
      expect(linesIn('void f() {\n  try { g(); }\n  catch (_) {}\n}'), [3]);
    });
  });

  test('no area swallows more failures than its budget', () {
    final result = countAcrossLib((unit, _) => bareCatchLines(unit));

    expectWithinBudget(
      counted: result.counted,
      budget: kBudget,
      sites: result.sites,
      budgetFile: 'test/bare_catch_budget_test.dart',
      why:
          'a catch with an empty body loses the failure entirely - no log, no '
          'state, no exception - so whatever the UI was waiting on waits '
          'forever and a bug report has nothing in it.\n'
          'If the failure is worth reporting, use warn or error. If it is '
          'genuinely best-effort, say which in a comment and raise kBudget in '
          'test/bare_catch_budget_test.dart.\n'
          'See $kAdr',
    );
  });
}
