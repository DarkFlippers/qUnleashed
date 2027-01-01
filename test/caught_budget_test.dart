// A ceiling on `LogService.caught`, the level ADR 0013 §5 adds.
//
// Unlike every other budget here, this number is meant to *rise*. §5's
// re-ruling of the `info`-in-a-catch sites was the bulk of it and has landed;
// what rises after is one site at a time, each judged against §5's own rule
// and named in the comment on the number. It counts something the project
// wants a bounded amount of rather than less of, which is why the failure
// message asks a different question.
//
// It exists because `caught` is a legitimate way to lower
// `log_level_budget_test.dart`: moving a genuine failure off `info` makes that
// failure survive a release build. Moving *commentary* lowers it by exactly as
// much and puts noise in a 500-entry buffer whose purpose is to still hold a
// failure's context when someone goes looking. CLAUDE.md lists the deletion
// version of that trade as an anti-pattern; this is the same trade with a
// different lever, and without a number nothing would notice.
//
// The rule a new entry passes is the one on `LogService.caught`: an operation
// did not do what was asked.
//
// Blind spots, shared with every per-file syntactic ratchet here: a `caught`
// behind a one-line wrapper.
//
// An `onError:` closure used to be listed here too, and it was never true -
// `_CaughtVisitor` counts a `caught` wherever it sits, as its own doc below
// says. #441's icon handler was the first site of that shape to arrive and the
// budget had to move for this test to pass, which is what settled it.
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:flutter_test/flutter_test.dart';

import 'ratchet.dart';

/// What each area may record at `caught`.
///
/// §5's re-ruling has landed: 23 of the 42 `LogService.info`-inside-a-catch
/// sites moved; the other 19 stayed, each on a volume argument its own
/// comment makes. A rise after it is one site with its reason written here.
///
/// `services` is 9: the two `build_identity.dart` sites and the two in
/// `telemetry.dart` that were here before, plus a launcher refusing a
/// home-widget pin and an HTTP request the network responder could not carry.
/// The relay reply beside that second one runs per frame and stayed at `info`,
/// which is the distinction the level is for.
///
/// The seventh is the replay switch's restart in `telemetry.dart`, and it is
/// not a failure at all - it is the one line that makes a deliberate gap in
/// reporting visible. The SDK reads the replay rates once, at `init`, so
/// applying one means taking the SDK down and bringing it back, and in that
/// window all six sinks are off and the native handler is down. A crash lost
/// there is indistinguishable from no crash, so the gap is named once, at
/// `caught`, and shows up in the timeline of the next report. Once per tap on
/// one switch, which is as bounded as this level gets.
///
/// The eighth is `RemoteBuildService.ensureClientId`, which rose it from 7:
/// the client id was not remembered for the next launch, because the store
/// would not open or would not take it. That is an operation that did not do
/// what was asked, and deliberately not the `warn` `persistSetting` would
/// have logged - the id is returned either way and serves the session, so
/// there is nothing for anyone to do about it and the cost is a fresh id next
/// launch. One line whichever of the two happened, and once per process,
/// since the field is set on the way out regardless. #313.
///
/// Two sites in `pages/archive` did **not** move: the per-node `list` of a
/// whole-SD walk, and the per-file `md5 check`, which §5 excludes by name
/// because the per-sync summary at `warn` already covers it (#194).
///
/// `pages/tools` is 5: the IR library's download, delete and search, and the
/// pixel editor's load and send. The two Dolphin walks stayed — one entry per
/// folder wants a tally at the caller, not a level here.
///
/// It rose to 8 for the two import pickers, after QUNLEASHED-E. All three are
/// failures of a file the user chose, which is the user's environment rather
/// than a defect, so none of them is worth an alert — and none of them had
/// any record at all before. The plotter counts two: a read or a pick that
/// threw, and a pick that came back with no path, which every target this app
/// ships does supply. They show the user the same sentence, so the log line
/// is the only thing that can tell a report about one from a report about the
/// other. Pixel Draw counts one, for the same `catch` reaching the same kind
/// of failure; its toast prints the exception and kept nothing.
///
/// It rose to 10 for the two listings the IR library cannot make of its own
/// folder, after QUNLEASHED-J. Android answers `exists()` on a shared-storage
/// folder and then refuses the listing with errno 1 when
/// MANAGE_EXTERNAL_STORAGE is not granted, and both sites used to let that
/// out: the recovery pass, where `guarded` reported a permission the user
/// declined as a failure of the IR library - and where the same rejection,
/// awaited by `IrLibController.initialize` with no catch of its own, left the
/// IR page in its initial state for the session - and `exists()`, a query
/// returning `bool` that the page awaits and that has no third answer. Both
/// now read as "nothing here this process can get at", which is the one state
/// where the library the user can see and the library the app can use differ.
/// Each line carries the errno, because that is the whole of what tells a
/// report about an absent library from a report about a declined permission.
///
/// Neither is once per process, and the fold does not save them: the startup
/// pass is memoised, but `download()` and `deleteAll()` reach the same listing
/// outside it, and the two bodies name different folders, so a refresh
/// alternates them and each breaks the other's run. What bounds them is that
/// every one of those is a tap - `initialize`, `updateSettings`, a refresh, a
/// delete - so the ceiling is two lines per thing the user asked for, nothing
/// like the burst Section 5 of the ADR was written for.
///
/// A third site was deliberately not added. `_supersededTrees` throws the
/// refusal rather than answering it, because `_deleteAll` needs it to: a short
/// list there takes the library out while leaving the trees that make the next
/// recovery pass hand it back. Only `_recoverInterrupted` catches, and only
/// `PathAccessException` - ENOTDIR, EIO and a descriptor leak reach the same
/// `list`, are not a declined permission, and still belong in a report.
///
/// `pages/apps` is 1 and `pages/archive` 17 for the same operation: a launch
/// refused because one of the same app is already in flight (#244). The tap
/// did nothing, and the page deliberately shows nothing for it - so without a
/// line kept in every build, a tap that was swallowed cannot be told from one
/// that was never delivered, which is the question a bug report about a dead
/// button asks. Its six other `pages/apps` sites are one-per-app loops or a
/// cancel the user asked for, and none of them moved.
///
/// `pages/archive` also counts every `list`, `write`, `delete`, `mkdir`,
/// `rename` and `appStart` the user asked for, plus `refresh`, `sync` and
/// `syncCategory`. The per-file `read` inside a sync is **no longer one of
/// them** - §5's table carries the amendment and the reason, which is that
/// that one site produced 94% of the project's entire log volume and the burst
/// evicted error events out of the SDK's cache. A `read` the user asked for by
/// opening one file is still counted.
///
/// It rose to 18 for the line that records a whole scope reading as deleted.
/// That is not a failure at all: an absent directory is now treated as the
/// empty listing it is, which is right, and the consequence is that every
/// local key under it is marked `deleted` - #109's outcome, reinstated
/// deliberately for one status code. The argument rests on
/// `ERROR_STORAGE_NOT_EXIST` meaning the firmware looked, and these codes are
/// a firmware contract this repo does not own while the app ships against
/// forks. One line, in a build that does not print, is the difference between
/// diagnosing a fork that answers the wrong code and guessing at it. Once per
/// walk, and only when keys actually moved.
///
/// The ninth is ADR 0013 §2's connect-failure hook: reporting runs inside a
/// `catch` that still has a user waiting, so the call is wrapped, and the one
/// line is what keeps a lost report from being silent. `connect_report.dart`
/// has which two things in there can throw.
///
/// The tenth through thirteenth are the pickers that had no `try` at all,
/// after QUNLEASHED-K - two in `pages/archive`, one in `pages/tools`, and the
/// new `pages/flibler`. They are one rule, not four judgements: a picker the
/// user opened answered with an error instead of a selection, so the upload,
/// the save or the export never started. That is an operation that did not do
/// what was asked, and it is the user's environment rather than a defect, so
/// none of them is worth an alert - and none of them had any record at all
/// before, because the rejection was going to the zone as a fatal instead.
///
/// The cause differs by site and by platform, which is why the line carries
/// `describe` rather than a sentence of its own. The file pick is Android's
/// `unknown_path`, the one in the incident. The three folder picks cannot be:
/// `getDirectoryPath` swallows its own `PlatformException` on Android and iOS
/// and answers null, so what reaches them is a desktop refusal - a Linux
/// portal that will not answer - or a missing plugin.
///
/// The line is also the only thing that can tell those apart, because all four
/// show `commonPickFailed` and it deliberately does not guess at a cause. The
/// four bodies differ, so no two sites fold into each other. **What the fold
/// does drop is a repeat at one site** - the same tap, the same broken
/// provider, twice - and nothing counts the drop. That is acceptable here
/// because the second line would say exactly what the first one said.
///
/// `test/unguarded_pick_test.dart` does assert `hasLength(1)` on this area's
/// lines, which is CLAUDE.md's named anti-pattern everywhere the fold is live -
/// and is safe there for one reason worth writing down: the fold is a static
/// that `test/flutter_test_config.dart` resets before every test, so inside one
/// test a count of one means said once. It would not be safe across two.
///
/// Six pickers already caught before this and were left alone. Three of them
/// recorded nothing - two in the file browser and the archive's save dialog -
/// and that was a smaller fault than a crash and not this issue's. The two in
/// the file browser were folder picks, and #353 took them into the shim
/// below, which records; the save dialog still does not. The other
/// three do keep a line, and one of them disagrees with these four:
/// `firmware_update_button.dart` records the same mechanism at `error` and
/// shows the user the exception. Under §5's rule these four are right and that
/// one is the outlier, but moving it is its own change - it would lower
/// `log_level_budget_test.dart` and raise this, and the sentence it shows the
/// user would have to change with it.
///
/// Then #351, which is the block below. It landed against the four pickers
/// above rather than before them, so `pages/tools` carries one from each: the
/// infrared search walk here, and the pixel editor's export pick there.
/// `services` rose from 9 to 17 for #351, and every one of the eight is an
/// operation that did not do what was asked. They are listed because the
/// number invites the wrong reading: this is a permission layer whose whole
/// job is to stop a failure being absorbed, so the places it cannot get an
/// answer are exactly the places worth a kept line.
///
/// None is `warn`. In every case the app still works and what the user is
/// told is true — it is the *completeness* or the *timeliness* that suffers,
/// which is what `caught` is for. And none is `info`: the whole defect #351
/// fixes is a failure reported nowhere, and `info` const-folds away in a
/// release build, so it would reproduce the bug inside its own fix.
///
///  * `permissions/center.dart` ×2 — the dismissal store refusing to open
///    (every dismissible notice then returns at the next launch, for the life
///    of the install), and a permission that could not be re-read on resume
///    (its notice will not clear when the user grants it, which is the half of
///    #351 the widget cannot supply).
///  * `storage/asked_store.dart` — the asked flag unreadable. While that
///    fails, a standing storage denial cannot be reported at all, so three
///    screens stay silent about a permission the user refused.
///  * `storage/permissions.dart` ×3 — the Android version read, the
///    permission status read, and the prompt itself. Each used to be a bare
///    catch folded into "not granted", and the caller then reported that as a
///    *refusal*: a plugin hiccup during startup put a non-dismissible gate on
///    three screens and disabled the IR download button.
///  * `connection/foreground_service.dart` ×2 — the location read (it was a
///    `catch (_)` to false; the service started without
///    `ForegroundServiceTypes.location` and nothing said why) and the
///    notification prompt, which moved up *from* `info` because its outcome
///    stopped being ignored. On the `widgetMain()` path that throw is routine,
///    and after it the background link can die with the user told nothing.
///
/// `pages/tools` rose to 11 for `infrared/api.dart`'s search walk. A folder
/// that will not list prunes its entire subtree, so one failure near the root
/// can cost most of the library, and the `catch (_) { continue; }` it replaces
/// handed the short result back as though it were whole. One line after the
/// walk with the count and the first cause, not one per folder — a line per
/// folder is a log burst, and bodies differing by path defeat `LogService`'s
/// consecutive fold.
///
/// Both replaced catches had non-empty bodies (`return false;` and
/// `continue;`), so neither was ever counted by `bare_catch_budget_test.dart`
/// and its figures do not move. The exchange that file's header describes is
/// between itself and `log_level_budget_test.dart`; this is not that trade.
///
/// `services` rose to 18 for `rpc/gps/geolocator_gps_provider.dart` — a
/// platform error the plugin could not classify, which used to escape
/// `ensureReady` entirely. On the desktop pre-warm that reached `guarded`,
/// which filed an issue *and* an error log on every launch of an affected
/// machine; those become this one line, so the ledger goes down and not up.
/// `caught` because no alert could prompt anyone to act — the machine cannot
/// do GPS — while it stays worth reading afterwards, which is §5's audience
/// split. The on-demand caller's blanket catch simply stops firing for this
/// class, because nothing throws any more. QUNLEASHED-B.
///
/// `pages/archive` rose to 23 for three sites in the archive controller, all
/// of them failures that previously reached nobody. #373/#374.
///
/// The twenty-first is `_refusedWithoutDevice`, which covers three refusals -
/// a restore, a bulk restore and a save with no device to talk to. Each told
/// the user in a localized sentence and recorded nothing at any level, so
/// "restore does nothing" arrived as a report with no trace to read, and this
/// ledger could not see the gap because there was no call to count. One site
/// and not three, with the operation's name as the body rather than the
/// sentence: the three stay distinguishable in a report without any of them
/// grouping per language.
///
/// The twenty-second is `_reportNoLocalCopy`, the same symptom reached a
/// different way: `readBytes` answers null for a file that is gone rather
/// than throwing, so a restore whose local copy had been purged had no catch
/// to be reported from at all. Keyed on the category and not the file name,
/// so a selection of forty is one body.
///
/// The twenty-third is `_linkIsBack`, and it is the only one of the three that
/// guards a promise rather than a known failure: `waitForRpcSession` answers a
/// timeout instead of throwing it, but it does that by subscribing to
/// `connectionStream`, where an error does not end the stream. A throw there
/// abandons the delete queue with nothing set and nothing logged, and the
/// sheet's `onTap` is a `VoidCallback`, so it would land as an unlabelled
/// `[uncaught]`.
///
/// The level is §5's audience split for all three: nobody can act on a Flipper
/// that is not connected or a file the user already moved, while the rate of
/// either says whether the connection state is wrong.
/// ## #353 and #354, which move three of these into one file
///
/// The four picker lines above are two sites now. Every folder pick in `lib/`
/// goes through `components/folder_pick.dart`, which reports the failure
/// itself rather than leaving each surface to do it, so `pages/flibler` falls
/// to 0 and `pages/tools` to 11. `pages/archive` does not move: it loses the
/// archive category's folder pick and gains a second line in the file
/// browser's *file* pick, which is #354.
///
/// `components` is 8. Three are the shim's:
///
///  * **the folder pick failed** - the four lines above arriving in one place.
///    The body is the caller's `what` plus `describe`, so the six surfaces
///    stay apart in a report (`[Archive]`, `[Flibler]`, `[Paint]`, `[Paths]`,
///    and the file browser's download and upload), and the fold drops a repeat
///    at one of them exactly as the paragraph above describes for the four;
///  * **the pick fell back to the plugin** - the fix going quiet. On Android
///    the shim talks to the plugin's own channel, named from its 8.x source,
///    because the plugin's Dart layer catches the refusal and answers null. A
///    rename in a major bump leaves folder picks working and refusals
///    invisible again, which is the state #353 describes and nothing else
///    would report. It cannot fire on a build where the channel is there.
///  * **the sentence could not be shown** - the innermost fallback, and the
///    same shape as `guarded.dart`'s and the pair in `logging.dart`:
///    `showNotification` reads the root `Overlay` and the theme off the
///    context it was handed, and six callers with no `try` between them rely
///    on `pickFolder` answering rather than rejecting. The failure itself is
///    already on the record one line up, so what this adds is that the user
///    was told nothing - which is the part a report cannot otherwise show.
///
/// **The cause paragraph above now reads differently on mobile.** The three
/// folder picks could not carry `unknown_path` because `getDirectoryPath`
/// swallowed it; the shim's own call sees it, so a refused tree URI on Android
/// is as reportable as the file pick's. The desktop refusals are unchanged.
///
/// The file browser's new line was the other half of #354: a pick that came
/// back with none of the chosen files, which used to return silently beside the
/// cancellation. It is gone since: files that could not be read are the
/// forty-ninth in `services`.
///
/// **The fourth is `icon.dart`'s** - *a raster the engine refused*, in
/// `_RasterIconCache._keepOnce`, which both recorders go through. Rasterizing
/// an icon is an operation and a surface `dart:ui` will not allocate is it
/// failing, so the rule is met; what makes it worth a number is that the same
/// handler also sees a bundled asset that is missing or will not parse, and
/// that one goes to `warn` instead, because a packaging defect has an owner.
/// §5's volume question is answered in the cache rather than in the comment:
/// the record is once per key, not once per widget, because every later
/// `QIcon` with that key re-asks and sixteen icons on a cold start are sixteen
/// bodies that cannot fold. #441.
///
/// **The fifth is `clipboard.dart`'s** - *the clipboard refused a copy*, in
/// `copyTextToClipboard`. Android carries the write over a Binder
/// transaction capped near a megabyte, and since #594 the CLI's Copy all
/// hands it a whole scrollback, so the refusal arrives exactly when the
/// payload is biggest. Once per copy the user asked for, with the length.
///
/// **The sixth is `hex_input_controller.dart`'s** - *the clipboard could not
/// be read* for a paste into hex cells: the hex pad's Paste, or Ctrl/Cmd+V,
/// in a key dictionary's key or Classic for registration's UID. The platform
/// threw, so nothing went in; the cells say they could not read it, the line
/// says why, under the area's own tag. Once per paste asked for: a held
/// Ctrl+V reads once. It came from `pages/tools` with the hex input (#679).
///
/// **The seventh is `clipboard.dart`'s too** - *the clipboard could not be
/// read* for a paste into the command line, either editor or the app
/// builder's link, in `readClipboardText`. Nothing was pasted, and the user is
/// told why. Once per paste asked for. It came from `pages/tools` as well,
/// where only the command line had it (#594, #224).
///
/// **The eighth is `save_file.dart`'s** - *what the user asked to save could
/// not be written*, in `saveToPickedFile`: the device logs, the command line's
/// session, or a copy of a key from the archive. The toast has the reason, the
/// line the exception. Once per save. From `pages/tools` too (#224).
///
/// **`services` is 19.** The nineteenth is *Windows would not name Documents*,
/// which lived in `storage/paths.dart` when it was written and moved to
/// `storage/documents_root.dart` with the rest of the resolution in #514.
/// Asking the OS for `FOLDERID_Documents` is an operation, and a machine that
/// refuses it gets the `%USERPROFILE%\Documents` guess instead - a usable
/// answer, so the user sees nothing. That is exactly why the refusal has to be
/// on the record: when the guess fails too, this line is the first failure and
/// the one that says which branch produced the path. QUNLEASHED-5.
///
/// **`services` is 22.** All three of the new ones are in
/// `known_devices.dart`, and each is a remembered device being thrown away
/// where the user asked for nothing:
///
///  * *an entry the store could not read*. `_load` reads entry by entry, and
///    the next mutation writes the whole array back from what it kept - so an
///    entry `KnownDevice.fromJson` refuses is gone from disk, and what the
///    user sees is a Flipper they paired absent from the list. It is also the
///    gate the #444 id migration passes through, so a silent drop is that
///    migration not applying.
///  * *duplicate entries merged*. Canonicalising a stored id can make two
///    entries equal, and `_load` sorts newest-first before `_replace` folds
///    on the id keeping the first, so the newer survives. It is *not*
///    evidence that the migration ran - a store written by one build on
///    universal_ble 2.x holds one spelling per device, so nothing collides on
///    the ordinary upgrade.
///  * *entries over the cap*. `_maxEntries` was applied in `remember` and in
///    none of the other three assignments to `_devices`, so an oversized
///    store loaded whole and stayed that way. Since #456 there is one
///    assignment and it caps, so what is left here is reporting the drop
///    rather than remembering to make it. `remember`'s own trim is silent and
///    is not the precedent: there the user tapped connect and displaced one
///    entry they chose, where this is unbounded and unasked. The cut runs
///    after the sort, so `lastDevice` cannot change - which makes it the
///    least of the three, not a non-loss. #453
///
/// All three are counts rather than ids, because an id here is a Bluetooth
/// address. None can repeat in a shipped build: `load()` memoises, and the
/// only thing that clears the memo is the test-only
/// `KnownDevicesStore.debugReset`. #444
///
/// **`services` is 23.** The twenty-third is in the same method and is the
/// same charter at its largest scale: *a stored list that is not a list*.
/// Valid JSON that is not an array - a `{"v":2,"devices":[...]}` envelope from
/// a future build, a restored backup, a hand-edited prefs file - emptied the
/// whole store without a word in any build, which left the picker blank and
/// `lastDevice` null, and `lastDevice` is the Bluetooth auto-connect's target.
/// The first `remember` afterwards wrote the emptiness over the stored array,
/// so the loss is durable exactly as the three above it are.
///
/// The level is the one question this site had to settle, because it loses as
/// much as the `FormatException` beside it, which is a `warn`. The split is
/// exception against data: a throw is a fault, where this is a file `_load`
/// could read and declined to trust - so it is the same judgement, and the
/// same level, as its three neighbours. What it carries is the decoded
/// *shape* in words and never the value, one store being a bare JSON string
/// that can decode to an address. Once per launch, by the same memo. #466
///
/// **`services` is 29.** Three of them are `storage/picker_memory.dart`, and
/// each is a picker that opened in the wrong folder: the place's remembered folder
/// could not be read from the store, the system would not name Downloads for
/// the firmware picker, or `user-dirs.dirs` could not be read for Pictures.
/// None stops the pick - each falls through to the next candidate and the
/// user sees a dialog either way - and that is why `caught` and not `warn`.
/// They are what answers "the app forgets my folder" when a report says it
/// for a folder that could not be *read*: the dialog opening in home looks
/// like a fresh install. A folder that did not *stick* is the other half, and
/// `persistSetting` already answers that one with a `warn`. Desktop only, and
/// at most once per pick.
///
/// **Three more are `storage/documents_root.dart` (#514)**, where every path
/// in the app begins. With the moved line above that makes four counted sites
/// in that one file, which is what a reader auditing the budget per file
/// finds; these are the three that are new, and each is a failed operation
/// with a different consequence:
///
///  * **a candidate that cannot hold the app folder.** The diagnostic the
///    issue is about: QUNLEASHED-5 arrived from three Windows installs for
///    seven weeks and nothing recorded *which* candidate produced the path, so
///    "the known folder failed and the environment guess is broken" and "the
///    known folder answered the broken folder" were indistinguishable from a
///    report. Bounded by `_reported`, keyed on the candidate and its cause,
///    because `appDocumentsDirectory` runs on every file operation and the
///    resolution memo holds a success only - unbounded it is ADR 0013 §5
///    exactly. The *chosen* folder losing goes to `warn` instead and is not
///    counted here: the user asked for that one.
///  * **no application support folder either.** Normally the last candidate
///    being unavailable, which changes the diagnosis of the throw that
///    follows. On an install already set up outside Documents it is the
///    *first* candidate, and losing it means the app no longer knows where the
///    user's existing files are. Bounded by the same set.
///  * **the preference store would not open at all**, so the app resolves as
///    a fresh install would: the folder the user chose is not applied, and
///    whether this install is set up outside Documents is not known. One line
///    for one fault, because both facts are read in one pass.
///
/// That last line is the second shape this took. The reads were key by key
/// first, each with its own catch, its own `caught` line and its own
/// say-once bound - and `shared_preferences` reads are per-key casts over an
/// already-open store, so one wrong-typed value throws while the other key
/// reads fine. A shared bound then meant a failing read of one key silenced
/// the *different* sentence the other's failure should have printed. They go
/// through `PrefsReader` now, which reads both in one pass and reports a
/// wrong-typed value at `warn` under its own tag, so that case is not counted
/// here at all. `permissions/center.dart` is the precedent, with the same
/// comment and the same reason.
/// **`pages/archive` is 24**, for the share sheet. Two calls, one operation,
/// and neither is commentary.
///
/// `shareLocalFile`'s catch is the one that was reporting nowhere: the file
/// carried no logging import at all, and its only report was a notification
/// behind `context.mounted` - so a user who left the page while the share
/// sheet was up took the failure with them, and the causes worth having back
/// are ours. A `FileUriExposedException` for a path outside the Android file
/// provider is a packaging bug on this side; the `ArgumentError` that
/// `ShareParams` validates with is a programming one.
///
/// The second is not a throw at all. `share_plus` reports a missing result by
/// *returning* `ShareResultStatus.unavailable` - the platform declining to
/// say whether the share happened, which Android also answers to a second
/// `share` while one is pending. The app used to call that a success; it now
/// says nothing, which makes this line the only thing that answers "I tapped
/// share and nothing happened". At most one per tap, and the body carries the
/// raw status rather than a path the user chose.
///
/// The thirtieth is `KeyDictStorage._loadDict` naming the dictionary lines it
/// did not read as keys.
///
/// A real failure rather than commentary: a line in a key dictionary that is
/// not a key of that dictionary's width cannot be deduplicated against, and
/// which line it was is the whole diagnosis - either a key of another protocol in the wrong file
/// or an edit that lost a character, and a count cannot tell those apart. Two
/// dictionaries now share that folder and extension, which is what made it
/// possible to put one in the other.
///
/// At most one line per dictionary read, naming the first five, so a file of
/// the wrong protocol costs two lines and not one per key.
/// `spawnAttackIsolate`'s relay used to be counted here, as the `caught` arm
/// of a switch that passed a spawned isolate's line back through
/// `LogService.caught` - which prefixed it a second time (#580). It goes
/// through `LogService.relay` now, which this rule does not count, and the
/// isolate's own call is counted in its own area. The last test below keeps
/// `relay` to that one caller, since a line kept through it is one no budget
/// sees.
///
/// The thirty-first to thirty-fourth are the Windows app update (ADR 0018),
/// each a fallback that changes what the user is offered:
///
///  * `AppUpdateSettings.onLoadFailed` - the stored channel could not be
///    read, so the channel falls back to the build's own.
///  * `AppUpdateController._isInstalled` - the marker beside the executable
///    could not be checked, so an installed copy is treated as portable and
///    sent to the release page instead of updating in place.
///  * `_check` naming what went wrong without stopping it: no dev release at
///    the moment (at most once per Development check until one is published), a
///    `SHA256SUMS` line that is not the shape this build expects, or one of
///    the two tracks the Development channel reads failing. The last two
///    would otherwise show up only as an update nobody was offered.
///  * `_check` failing outright. The timer adds at most four a day on an
///    offline machine, plus one per launch, Check now or channel switch.
///
/// The thirty-fifth is `install` finding the release it was about to
/// download gone - the `dev` one is replaced on every push to `main`, so an
/// update found hours ago can be a 404 now. It checks again, which offers
/// the replacement; the line is the record that the first attempt went
/// nowhere.
///
/// The thirty-sixth is `WindowsUninstallController.windowIsOpen` unable
/// to delete the file the uninstaller waits on - usually because it stopped
/// waiting and deleted it first. The stock uninstall goes on without the
/// window, as designed, and the window closes; the line is the record that
/// a copy took that long to open it, or of what else stood in the way.
///
/// The thirty-seventh is `WindowsSetupController.startUpdate` unable to take
/// the app's own update from the app, which waits for its window and gives up
/// by deleting the file the window would have: usually because it did that
/// first. The window closes without installing, as designed, and the app
/// reports the failed update; the line is the record that a window came, and
/// too late, or of what else stood in the way.
///
/// The thirty-eighth is `AppUpdateController.loadNotes` failing to read the
/// release notes the update prompt shows, or reading notes that do not hash
/// to what `SHA256SUMS` gives. The prompt then shows none, which is what it
/// showed before there were any, and nothing on screen says notes were meant
/// to be there. A mismatch is routine on `dev` - the release replaced
/// between the check and the read - and is logged once per build and run;
/// one that repeats for a build across runs is the pipeline uploading the
/// wrong file. A read that fails otherwise is retried and logged once per
/// check that answers with a newer build, plus once per opening of the
/// prompt.
///
/// The thirty-ninth and fortieth are `FileBuiltInDictCache`, the copy of a
/// firmware's built-in key dictionary kept under its MD5, through which the
/// stock MIFARE list - 67 KB, half a minute over Bluetooth - is read off the
/// Flipper once per firmware. `get` failing, or finding a copy that no longer
/// matches its MD5, means this visit reads it off the Flipper; `put` failing
/// means the next one does too. Once per dictionary opened.
///
/// The forty-first is `EmulateService.launchApp` finding that the app a file
/// is handed to is not on the SD card - a .fap that ships in the firmware's
/// resources: the T5577 app for a `.t5577` dump, JS Runner for a script. The
/// user is told exactly that, so it alerts nobody, but the open they asked
/// for did not happen and this line is the only record of why. Once per tap.
///
/// The forty-second and forty-third are `PositionFeed`, the app's one
/// subscription to the platform's position stream. One is Android having
/// stopped the updates without a word - five intervals with no fix and never
/// under five seconds, on a stream asked for a fixed rate, while the app is
/// on screen or the Flipper's GPS feed is listening - and the feed reopening
/// it: the map and the Flipper went without a position until then, and this
/// line is the only record that they did (#649). Once per silence, never
/// again until a fix has come. The other is the stream ending, which
/// geolocator's does not do by itself; it is reopened when a listener comes,
/// or leaves while another remains.
///
/// The forty-fourth is `readNativeInstallId`, unable to read the installation
/// ID sentry-native keeps in its database folder, which the Dart side puts on
/// its reports from Windows and Linux (#698). Those reports still go, without
/// a user, as every one of them did before - so nothing is broken that anyone
/// should be told about, and this line is the only record of why a Windows or
/// Linux install is missing from the user counts of what the Dart side sends.
/// A sentry-native bump that changes the file's shape shows up here too. Once
/// per start.
///
/// The forty-fifth is the fourth in `storage/picker_memory.dart`:
/// `folderAnswers`, for a folder on the network that did not answer (#489).
/// The picker opens in the next candidate, which looks exactly like the app
/// having forgotten the folder. At most once per such folder and pick.
///
/// The forty-sixth is `_probeServer`, whose build server did not answer. The
/// catalog then offers no builds from source and does not say why, and what it
/// printed instead reached no log at all (#357). At most once in five minutes,
/// which is how long the answer is kept, and only while the catalog asks.
///
/// The forty-seventh is `IncomingFiles.take`, for a file another app opened or
/// shared with this one that could not be read (#737). The message on screen
/// says only that; the line has the type of what the other app's side threw, or
/// on iOS its domain and code, which tells a refused permission from a file that is gone. Never the file's
/// name. At most once per file.
///
/// The forty-eighth is `overwriteSync`, when the system refuses to put back
/// what a file held after a save that failed. Only then can the user's file be
/// left damaged, and the message on screen does not say so: the editor says
/// only why the save failed, and the map does not say even that. By the type of
/// the error, at most twice per failed save.
///
/// The forty-ninth is `PickedFiles.open`, for files picked for an upload that
/// Android would not let the app read (#354). The message on screen names them
/// and cannot say why; the line has the types of the causes and how many of the
/// chosen files it was, and no names. Once per pick, and for a document that
/// never comes as well.
const Map<String, int> kBudget = {
  'services': 49,
  // `_openSetupWindow` unable to tell what the Windows download should do -
  // the uninstall entry or the build's own version would not read - so the
  // download runs the app, as it did before the setup window existed, instead
  // of offering to install it. At most once per start of a download.
  'main.dart': 1,
  // `LinuxWindowSize.restore` refusing the size the last run kept, so
  // the window opens at the default size instead of the one it was left at.
  // Not a value of the wrong type - `PrefsReader` reports those - but a
  // string that is not a size this build would keep: written by hand, or by a
  // build that kept it in another shape. At most once per launch, on Linux.
  //
  // The second is `openIncomingFile` unable to read a file from outside the
  // app - its copy, or on a computer the user's own - by the type of the error.
  // For a copy the message on screen does not say why. At most once per file.
  'app': 2,
  // The twenty-fifth is `_runJobs` stopping a batch whose Flipper is gone:
  // once per batch that had files left, naming the file it stopped after and
  // how many were not tried. No per-file line says so, because those files
  // are never attempted (#615).
  // The twenty-sixth and twenty-seventh are the map's location request: the
  // request failing outright, and its current position failing for a reason
  // other than the time limit. The location picker answers both with a fixed
  // "could not get your location", so the platform's words are kept here or
  // nowhere. At most once per request; a request starts when the map opens,
  // on a tap of the follow-me button, the picker's button or the panel's
  // location link, and on a resume after one that ended denied, with the
  // service off or in error; a call while one runs joins it (#620).
  // The twenty-eighth is `IncomingFilePage` unable to save a file from another
  // app to the phone, by the type of the error, once per Save.
  // The twenty-ninth is the map's position stream failing, for example because
  // location was switched off while the map was open. The position on the map
  // then stands still and the page does not say why. An error that repeats is
  // the same body, so it is one line until something else is kept (#103).
  'pages/archive': 29,
  // The twelfth, thirteenth and fourteenth are Ultralight-C key recovery, one
  // each:
  //
  //  * `UlcChallengeFile.parse` naming why a challenge file could not be used.
  //    One line per call, written at the single exit point rather than at each
  //    of the seven refusals - the problem enum is what the page turns into a
  //    sentence, and this carries the value that was wrong, which the enum
  //    cannot. A damaged file here means a card is sitting with its key erased
  //    and no way back, so which field it was is the whole diagnosis.
  //
  //  * `UlcController._restoreFolderNames` when the restore folder will not
  //    list. Best-effort by design - it only decides whether a row says a key
  //    is already waiting - but a listing that fails for a reason other than
  //    the folder being absent is worth a line, because the row then
  //    understates what is on the device.
  //
  //  * `UlcLfsr.fromCode` when the engine names a generator this build has no
  //    name for. The C side and this enum are two lists of the same thing, so
  //    that is a build disagreeing with itself - and the value it is about to
  //    be reported as, `none`, is a sentence about the user's card ('no
  //    generator this app knows is behind these challenges'). There is no
  //    better value to return, which makes the line the only record that the
  //    answer was manufactured rather than measured.
  //
  // 15. `ulc_controller._save` mkdir of `/ext/nfc/.ulc_restore`. Best-effort by
  //    design - CLAUDE.md's own example of a catch that stays - and the write
  //    that follows reports anything that actually matters. It is recorded
  //    rather than dropped because it was the absence of this mkdir that made
  //    the app's key hand-back land nothing on a card whose folder had never
  //    been created, with the card's key already erased.
  //
  // 16. `DeviceLogsPage._checkStarted`: a `log` command the device never
  //    answered, so the log the user asked for did not start. Once per start.
  //
  // 17. `_recoverReader`'s crack in `recover_controller.dart`: more than one
  //    key fits a pair of reader attempts, so none is reported. Not a
  //    failure, and to the user the same as no key - but the only record of a
  //    key the reader surely used and the run never gave. At most once per
  //    crack, naming the sector key (#577).
  //
  // 18-25. Key Dictionaries, each an operation that did not do what was asked;
  //    the line carries the exception the page's sentence cannot:
  //
  //    * `KeyDictsPage._list` unable to list the folders the dictionaries
  //      live in, so the page has nothing to show.
  //    * `KeyDictController.reload` unable to list a user dictionary's folder
  //      or read the dictionary or a copy beside it.
  //    * `KeyDictController._readUser` taking in a copy left by a write that
  //      did not finish - the `.tmp` of a rename cut short, the recovery
  //      tools' `.bak` - and saving the keys it put back. Not a failure of
  //      this visit's, and the page shows only the result; the line is the
  //      record of where those keys came from, and says what was seen - which
  //      save left a `.tmp` cannot be known once its page is gone.
  //    * `KeyDictController._write` finding the file cut short by its own
  //      rename, which failed or whose answer was lost, and writing it again.
  //    * `KeyDictController.loadBuiltIn` unable to read the built-in one.
  //    * `KeyDictController._readChanged` after the file was found changed on
  //      the Flipper since it was read - a key added or deleted there, the
  //      file removed - and reloading it instead of undoing that: the changes
  //      made on the page since the last save were not saved. Not a file a
  //      rename of this page's cut short, which the line above writes again.
  //    * `KeyDictController._failed`, a save that did not land: the MD5
  //      check, the write, the rename, or the read after a change, which
  //      names the change.
  //    * `KeyDictController._write` unable to delete the recovery tools' copy
  //      after a save landed. Not shown - the save did what was asked - but
  //      until it goes, a recovery run would put back keys deleted here, so
  //      the line is the record of why one came back.
  //
  //    At most three per save - a file cut short, the write over it refused,
  //    the reload taking in the recovery tools' copy - and two otherwise; saves
  //    are coalesced to one per burst of edits.
  //
  // The key sheet's paste moved to `components` with the hex input (#679), and
  // the command line's paste and save with `readClipboardText` and
  // `saveToPickedFile` (#224).
  'pages/tools': 25,
  'pages/flibler': 0,
  // The second and third are `InstallFilePage`, when the Flipper did not say
  // which app folders it has, and when it did not say whether the app is there
  // already. The page offers another try and gives no reason. Once per try.
  //
  // The fourth is `DeviceSource._settleCopies` stopped by the disk while it
  // moved the saved copies of apps to the folders the apps are in. The scan
  // goes on and downloads what is missing there, so nothing is shown, and an
  // app can have two copies until the next one. At most once per scan or
  // install (#807).
  'pages/apps': 4,
  // `FirmwareInstaller` when the Flipper refuses to stage the update it was
  // sent, naming the reason the firmware gave. The sentence the user is shown
  // covers several reasons at once, so the exact one is kept here and on the
  // install's span. Kept rather than raised for a file the user picked and
  // for the Flipper's own storage; a feed package the Flipper refuses is
  // raised as an error instead. Nothing was flashed, and the exception
  // carries no stack. Once per install (#617).
  //
  // The second is the same installer when the user disconnected the Flipper
  // while it was being installed on. The install did not finish, and it is
  // their own doing, so it is not the error it was. Once per install (#752).
  'pages/devices': 2,
  'components': 8,
};

const String kAdr = 'docs/adr/0013-observability-with-sentry.md';

/// Collects `LogService.caught(...)` calls, wherever they are.
///
/// Not restricted to a catch clause, unlike the log budget's visitor. `caught`
/// is *for* a catch, so a call outside one is a misuse this should count rather
/// than overlook - and the analyzer is what decides, for the reason that file
/// gives: `on Type {` is also how Dart spells an extension target.
class _CaughtVisitor extends RecursiveAstVisitor<void> {
  _CaughtVisitor(this.unit);

  final CompilationUnit unit;
  final List<int> lines = [];

  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (node.methodName.name == 'caught' && isLogServiceCall(node)) {
      lines.add(unit.lineInfo.getLocation(node.offset).lineNumber);
    }
    super.visitMethodInvocation(node);
  }
}

/// The lines of the counted calls in [unit], in source order.
List<int> caughtLinesIn(CompilationUnit unit) {
  final visitor = _CaughtVisitor(unit);
  unit.accept(visitor);
  return visitor.lines;
}

/// Parses [source] and counts, for the rule's own tests.
List<int> caughtLines(String source, {String? path}) =>
    caughtLinesIn(parseUnit(source, path: path));

void main() {
  group('the rule', () {
    test('counts a caught call inside a catch', () {
      expect(
        caughtLines(
          "void f() { try { g(); } catch (e) { LogService.caught('x'); } }",
        ),
        hasLength(1),
      );
    });

    // Counted anyway, and deliberately: `caught` outside a catch is a level
    // used for something it is not for, which is what the ceiling is about.
    test('counts one outside a catch too', () {
      expect(caughtLines("void f() { LogService.caught('x'); }"), hasLength(1));
    });

    test('is only LogService.caught, by whatever name it was imported', () {
      expect(
        caughtLines("void f() { log.LogService.caught('x'); }"),
        hasLength(1),
      );
      expect(caughtLines("void f() { Other.caught('x'); }"), isEmpty);
      expect(caughtLines("void f() { caught('x'); }"), isEmpty);
    });

    test('is not another level', () {
      expect(caughtLines("void f() { LogService.warn('x'); }"), isEmpty);
      expect(caughtLines("void f() { LogService.info('x'); }"), isEmpty);
    });

    test('reports the line the call is on', () {
      expect(caughtLines("void f() {\n  g();\n  LogService.caught('x');\n}"), [
        3,
      ]);
    });
  });

  test('no area records more caught failures than its budget', () {
    final result = countAcrossLib((unit, _) => caughtLinesIn(unit));

    expectWithinBudget(
      counted: result.counted,
      budget: kBudget,
      sites: result.sites,
      budgetFile: 'test/caught_budget_test.dart',
      why:
          'LogService.caught is kept in every build, so a commentary line put '
          'here is noise in front of whoever reads a bug report - and it '
          'lowers log_level_budget_test.dart by exactly as much as a real '
          'failure would.\n'
          'If an operation did not do what was asked, raise kBudget in '
          'test/caught_budget_test.dart and say which operation. If it is '
          'commentary, it belongs at info.\n'
          'See $kAdr',
    );
  });

  // `relay` keeps a line at any level and is counted by no budget, which is
  // right for the one line that was already counted where an isolate wrote it
  // and a way around every budget anywhere else.
  test('nothing but spawnAttackIsolate relays a line', () {
    final result = countAcrossLib(
      (unit, _) => linesWhere(
        unit,
        (node) => node.methodName.name == 'relay' && isLogServiceCall(node),
      ),
    );
    expect(
      [
        for (final site in result.sites.values.expand((sites) => sites))
          site.substring(0, site.lastIndexOf(':')),
      ],
      ['lib/services/native.dart'],
      reason:
          'LogService.relay keeps a line no level budget counts; only '
          'spawnAttackIsolate, forwarding a line already counted where an '
          'attack isolate wrote it, may call it',
    );
  });
}
