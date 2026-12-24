import 'dart:io' as io;

import 'package:flutter/foundation.dart' show visibleForTesting;

import '../../components/path.dart' show reservedNameChars;

/// Takes out of a message what can be taken out mechanically.
///
/// [ADR 0013 §6](../../../docs/adr/0013-observability-with-sentry.md) asks for
/// one scrubber rather than one per destination, and this is it. It lives in
/// `telemetry/` because that is where the ADR puts it and because Sentry is
/// the destination that made it load-bearing — but it imports nothing from the
/// SDK, so `LogService` can call it without the app growing a vendor
/// dependency outside this folder.
///
/// One level, and it used to be two.
///
/// The split existed because the app kept its own on-screen log: scrubbing a
/// Flipper's name and a card filename at the sink would have handed the user a
/// log about `<redacted>` failing to read `<redacted>`, so [outbound]'s
/// aggressive patterns were held back for what left the device while a milder
/// `paths` ran on what stayed.
///
/// ADR 0013 §1 removed the local log, so there is no "what stayed" any more.
/// Everything `LogService` forwards leaves, which means everything pays - and
/// the two-level distinction became a seam with one side.
///
/// The console is the exception, and it is not this function's business: a
/// talking build prints the real path, because that build is a developer's own
/// machine.
///
/// **Two rules were removed rather than lost, and what they covered is now
/// sent whole.** A learned Flipper name, which used to become `<device>`, and
/// a long hex run - a UID, a key, a MAC, a serial, a block - which used to
/// become `<hex>`. The project looked at both and decided they are not worth
/// hiding: a Flipper's name is generated unless its owner changed it, and a
/// key or a UID is the thing the app exists to recover and the thing a bug
/// report about it has to contain. A report that says what went wrong on
/// screen beside a log that says `<hex>` was the worst of both. That is what
/// this lets through, not leave for a call site to log a key: the user is told
/// that keys are never sent, and §6.4 is what holds the call sites to it.
///
/// **The replay does not follow all the way**, and the exception matters
/// before the rest is read as a principle: a recovered key and a card UID
/// stay masked there, because `diagnosticsShareSubtitle` and §1's notice
/// promise the user that keys are never sent. ADR 0013 §6.4 has the
/// argument. Device name, serial, BLE MAC and the `device info` dump are open
/// on all three channels.
///
/// One consequence worth knowing, since the hex rule was broad: the FAAC
/// `fix` is logged in hex by `tools/subghz/seed/seed_controller.dart`, at
/// `[Seed] searching ...` on every run and `[Seed] search failed for ...`
/// when one fails, so that identifier now leaves intact. It names a remote
/// rather than opening one, and the seed beside it is never logged - only
/// `seed=<bool>`. The old rule did not reliably take it either, since
/// `toRadixString(16)` drops leading zeros and the rule wanted eight
/// characters with a letter among them. It was not part of the decision, and
/// those two call sites are the place to change if it should be.
abstract final class Scrub {
  /// Home directories replaced with `~` wherever they appear.
  ///
  /// Not sorted. Order does not matter here because each pattern is anchored
  /// against continuing a name, so a home that is a prefix of another cannot
  /// leave the remainder behind - the anchor carries what sorting would.
  ///
  /// Absolute paths are the one category that leaks every time it fires: the IR
  /// recovery names the tree it could not clear — at every launch — and any
  /// FileSystemException prints `path = '<absolute>'`. All of them begin with
  /// the account name.
  static List<RegExp> _homes = _resolveHomes(_environmentHomes());

  static List<String> _environmentHomes() => [
    for (final key in const ['USERPROFILE', 'HOME'])
      ?io.Platform.environment[key],
  ];

  /// Builds the patterns for [homes], in both the spellings a message can
  /// carry them in.
  ///
  /// A path reaches the log two ways and they do not look alike. A
  /// FileSystemException prints the native form — `C:\Users\Myte\...` — while
  /// a stack frame prints a URI, `file:///C:/Users/Myte/...`, with the
  /// separators flipped and the drive behind a scheme. Matching only the
  /// environment value catches the first and misses the second, which is
  /// exactly backwards: the entries carrying stacks are the ones most worth
  /// sending.
  ///
  /// Each is anchored so that the next character cannot continue a name.
  /// Without that, a HOME of `/root` — ordinary in a container — would rewrite
  /// `/rootfs` to `~fs` and corrupt messages that had no path in them at all.
  static List<RegExp> _resolveHomes(List<String> homes) {
    final spellings = <String>{};
    for (final home in homes) {
      // Too short to be a home directory, and long enough to appear inside
      // unrelated text.
      if (home.length <= 3) continue;
      spellings.add(home);
      // The separator flipped, which is how a stack frame spells it. A URI
      // form — `file:///C:/Users/Myte/...` — contains this string, so the one
      // spelling covers both it and a bare forward-slash path. On POSIX it is
      // the same string as above and the set drops it.
      spellings.add(home.replaceAll(r'\', '/'));
    }
    return [
      for (final spelling in spellings)
        RegExp('${RegExp.escape(spelling)}(?![A-Za-z0-9_.-])'),
    ];
  }

  /// Points redaction at [homes] for the duration of a test.
  ///
  /// The real list comes from the environment, which a test cannot vary — and
  /// the cases worth pinning are all about unusual environments: a Windows
  /// home reached through a URI, one that is a prefix of an unrelated word,
  /// two that are the same string.
  @visibleForTesting
  static void debugUseHomes(List<String>? homes) =>
      _homes = _resolveHomes(homes ?? _environmentHomes());

  /// How many patterns redaction scans for. Behaviour cannot show a duplicate
  /// — replacing the same thing twice is the same answer — so the cost is the
  /// only way to see one, and on Windows under Git Bash both environment keys
  /// hold the same string.
  @visibleForTesting
  static int get debugHomePatternCount => _homes.length;

  /// [msg] with the account name out of every path in it.
  ///
  /// Private now. It was the public first level of a two-level scrubber; with
  /// the local log gone, the only entry point is [outbound], and a second
  /// public one would be an invitation to send something half-scrubbed.
  static String _paths(String msg) {
    var out = msg;
    for (final home in _homes) {
      out = out.replaceAll(home, '~');
    }
    return out;
  }

  /// Everything after a `?` in a URL.
  ///
  /// The host and the path stay, because which endpoint failed is the whole
  /// value of the line. The query goes because the map's tile URLs carry
  /// `QU_CARTO_KEY` in it - a paid key, in a message produced by every tile
  /// that will not load.
  ///
  /// Stops at whitespace and at the quote characters a message wraps a URL in,
  /// so a URL mentioned mid-sentence does not swallow the rest of the
  /// sentence.
  static final RegExp _query = RegExp(
    r'(\bhttps?://[^\s"\x27<>?]*)\?[^\s"\x27<>]*',
  );

  /// One character of a file or folder name inside a path.
  ///
  /// What the Flipper's card cannot hold in a name ends it, and so does
  /// ` failed` where a message goes on after it: `failed: $e`, `failed (...)`,
  /// `failed, see`. A name can hold the word too - `Login failed.txt` - and
  /// that one goes whole. **Everything else belongs to the name** - spaces,
  /// commas, dots, apostrophes - even where that takes a few words of prose
  /// with it. A lost word can be asked for, a sent name cannot be taken back.
  static final String _inName =
      r'(?:(?! failed(?:[:,;\n]| \(|$))[^\n'
      '${reservedNameChars.split('').map(RegExp.escape).join()}])';

  /// A path on the Flipper, from `/ext` or `/int` to where it ends.
  static final RegExp _flipperPath = RegExp(
    '/(?:ext|int)(?:[/\\\\]$_inName+)+',
  );

  /// A key dictionary, for the rules to pass over: the firmware names it and
  /// not the user, and which one could not be read is the report.
  ///
  /// By its whole name, because the dictionary the app makes for one card,
  /// `mf_classic_dict_5bcbb2e4.nfc`, has that card's UID in it.
  static const String _dictionary =
      r'(?<=/assets/)(?:mf_(?:classic|plus|ultralight_(?:c|aes))|t5577)_dict'
      r'(?:_user)?\.(?:nfc|lfrfid)(?:\.bak)?(?![-\w]|\.\w)';

  /// A file in a [_flipperPath]: the name, then the extension.
  ///
  /// The directory says what kind of thing failed - `/ext/nfc`, `/ext/subghz` -
  /// and that is diagnostic; the filename is the user's own and is often the
  /// whole leak: a card called `Office badge.nfc`, a dictionary named after a
  /// UID, a `.sub` named after a gate.
  ///
  /// The extension is **required**, which is what tells a file from a
  /// directory: matching a bare `/ext/subghz` would replace the diagnostic half
  /// and keep nothing. It has to start with a letter, so that `3/7 files in
  /// 2.5 s` and `HTTP/1.1` are not files - except where the path ends, which
  /// is what `alarm.7z` and `alarm.001` need. The *last* one ends the name,
  /// because a name can hold a dot of its own: `433.92 garage.txt`.
  static final RegExp _fileInPath = RegExp(
    '$_dictionary|(?<=[/\\\\])$_inName{1,255}'
    r'(\.(?:[A-Za-z][A-Za-z0-9]{0,7}(?![A-Za-z0-9])|[0-9][A-Za-z0-9]{0,7}'
    r"(?=$|')))",
  );

  /// The extensions the Flipper stores, for the rules with no `/ext` to go by.
  ///
  /// An allow-list rather than `\.[a-z]+`, because these patterns match a
  /// filename **wherever it is** - so anything looser would also rewrite
  /// `main.dart`, `pubspec.yaml` and every sentence ending in a word with a
  /// dot in it.
  ///
  /// **`txt` and `log` are deliberately absent**, though the Flipper stores
  /// both. They are too ordinary to claim bare: `CMakeLists.txt` is not a
  /// card, and a bare `.log` is more often a host file than a nonce log. The
  /// instances that matter - `/ext/nfc/.mfkey32.log` and its siblings - are
  /// written with their path, and [_fileInPath] takes any extension, because
  /// the directory is the evidence there. [_hostFile] adds `txt` for itself.
  static const List<String> _flipperExtensions = [
    'nfc',
    'sub',
    'ir',
    'rfid',
    't5577',
    'ibtn',
    'picopass',
    'nfcdict',
    'keys',
    'fap',
    'fal',
    'fim',
    'u2f',
  ];

  /// What a person's own files are, beside the Flipper's: any file can be
  /// uploaded to the card, and Paint opens a picture. `Passport Olena.pdf` says
  /// more about somebody than a capture does.
  ///
  /// Firmware packages are left out on purpose - which build would not install
  /// is the report, and the name is where it says so.
  static const List<String> _personalExtensions = [
    'txt', 'js', 'csv', 'rtf', 'pdf', 'doc', 'docx', 'odt', 'xls', 'xlsx', //
    'png', 'jpg', 'jpeg', 'gif', 'bmp', 'webp', 'heic', 'svg', //
    'mp3', 'wav', 'm4a', 'mp4', 'mov', 'zip', 'rar', '7z',
  ];

  /// A URL, for the rules to pass over: a file on a server is named by whoever
  /// published it, and which one could not be fetched is the report.
  static const String _url = 'https?://[^\\s"\\x27<>]*';

  /// A file the app was built with, to pass over for the same reason:
  /// `Unable to load asset: "assets/icons/nfc.svg"`.
  static const String _asset =
      '(?<![-\\w/\\\\.])(?:assets|packages)/[^\\s"\\x27]*';

  /// A file of the user's at the end of a path that is not the Flipper's: the
  /// copy in the phone's or the computer's own storage, or a file being
  /// uploaded.
  ///
  /// `path = '/storage/emulated/0/Download/Office badge.nfc'` is how one
  /// arrives. The separator in front says where the name starts, so it goes
  /// whole, which [_bareFile] cannot do. It is also what makes `txt` and `js`
  /// safe to claim here: those are Bad USB and JavaScript scripts, and there is
  /// no other sign of one once it has left the Flipper. The rest of
  /// [_personalExtensions] is what else a person picks to upload.
  ///
  /// Any other file stays - `http_cache/9f3f.body.tmp` is the app's own, and
  /// which one failed is the report. An infrared library's file goes, though it
  /// is nobody's secret: `TVs/Samsung/BN59.ir` cannot be told from the user's
  /// own folders.
  static final RegExp _hostFile = RegExp(
    '$_url|$_asset|$_dictionary|(?<=[/\\\\])$_inName{1,255}'
    '(\\.(?:${[..._flipperExtensions, ..._personalExtensions].join('|')}))'
    '(?![-\\w])',
    caseSensitive: false,
  );

  /// A Flipper file named without its directory, **in quotes**.
  ///
  /// The quotes are what make a multi-word name safe to match: they delimit
  /// the stem, so spaces inside it cannot run backwards across the sentence.
  /// `[Seed] refused "Garage gate.sub"` is the shape this is for. Only the
  /// quote that opened it closes it, so `"Bob's gate.sub"` goes whole. A
  /// separator of either kind ends the match: a quoted path is the rules' above,
  /// and its folders stay.
  static final RegExp _quotedFile = RegExp(
    '(["\\x27])(?:(?!\\1)[^"/\\\\\\n]){1,255}?'
    '\\.(${_flipperExtensions.join('|')})\\1',
    caseSensitive: false,
  );

  /// A Flipper file named without its directory and without quotes.
  ///
  /// The path rules need a separator in front of the name, which is how
  /// `[Archive] restore Office badge.nfc failed` went out with the name
  /// intact - the directory case working is what made the gap easy to miss.
  ///
  /// **No spaces in the stem, unlike the other rules**, and that is a
  /// deliberate under-reach: nothing says where a bare name starts, so allowing
  /// them would take the sentence in front of it too. A name of several words
  /// loses its last one and keeps the rest - `restore Office badge.nfc` becomes
  /// `restore Office <name>.nfc`. Quote the name at the call site and it goes
  /// whole.
  static final RegExp _bareFile = RegExp(
    '$_url|(?<![-\\w/.])[^\\s/\\\\"\\x27<>,;:]{1,64}?'
    '(\\.(?:${_flipperExtensions.join('|')}))'
    '(?![-\\w])',
    caseSensitive: false,
  );

  /// A decimal with four or more places, which is what a coordinate is.
  ///
  /// Sub-GHz captures and the map both carry them. Four places is about 11
  /// metres, so nothing with fewer is locating anybody; it also keeps this off
  /// a version (`0.15.0` has none) and off the one- and two-place decimals
  /// a percentage is written with.
  ///
  /// **The lookbehinds are for `Duration.toString()`,** which writes `H:MM:SS`
  /// and then *six* places - so every duration in every outbound line was over
  /// the four-place floor, and a timeout arrived with `0:00:<coord>` where its
  /// seconds had been: the one number the reader needed, gone. This was shipped
  /// and measured. It reached Sentry on the firmware **directory fetch**'s
  /// timeout (`pages/devices/firmware/repository.dart`, not `installer.dart`,
  /// whose 30-second budget is the post-recovery reconnect wait) and on
  /// `reconnect failed` - two failures whose whole content is how long
  /// something waited.
  ///
  /// The comment above used to say this rule stayed off "the one- and
  /// two-place decimals that durations and percentages are written with",
  /// and `test/scrub_test.dart` asserted it with `took 1.25s` - a format
  /// nothing in the app produces. Two places was never the shape at risk.
  ///
  /// **Two lookbehinds, and both are load-bearing.** `(?<!\d:\d\d:)` rejects
  /// a decimal sitting immediately after `H:MM:`, which is `30.000000`. On its
  /// own that is not enough: `replaceAll` simply advances one character and
  /// matches `0.000000` instead, so the line came out as `0:00:3<coord>` -
  /// worse than before, because it looks like a number rather than a
  /// redaction. `(?<!\d)` is what closes that, by refusing to start the
  /// integer part in the middle of a digit run. The first version of this fix
  /// had only the first one and its own test caught it.
  ///
  /// Narrow on purpose: neither excludes every colon, so `lat:50.4501` is
  /// still redacted.
  ///
  /// What `(?<!\d)` also does, which is worth knowing before widening the
  /// floor: a decimal whose integer part runs past three digits is now left
  /// alone entirely, where the old rule redacted its tail. `1234.5678` used to
  /// come out `1<coord>`, which was never the intent. The cost is that a
  /// coordinate written NMEA-style - `5027.0067,N`, degrees and minutes run
  /// together - passes through whole. Nothing in the app produces that today:
  /// the map parses decimal degrees (`lat:`/`latitude:`), which cap at three
  /// integer digits. A raw GPS line quoted into an exception message would be
  /// the way it arrives, and this rule would not catch it.
  static final RegExp _coordinate = RegExp(
    r'(?<!\d)(?<!\d:\d\d:)-?\d{1,3}\.\d{4,}',
  );

  /// The user's own address, quoted back by a server that is refusing them.
  ///
  /// GitHub answers whoever is over its hourly limit with `API rate limit
  /// exceeded for 203.0.113.7`, the infrared library and the ATP app list
  /// report that body with the failure, and the address then sat in the log
  /// text - where Sentry's "Prevent Storing of IP Addresses" does not look,
  /// because it is prose by then.
  ///
  /// **This sentence and not every address.** The other ones a message carries
  /// are the far end's - `Connection refused, address = 104.21.4.1` - and
  /// which server could not be reached from where is the whole of a report
  /// about a blocked CDN.
  static final RegExp _refusedAddress = RegExp(
    r'(rate limit exceeded for )[0-9a-f]*[.:][0-9a-f.:]*[0-9a-f]',
    caseSensitive: false,
  );

  /// [msg] made fit to leave the device.
  ///
  /// §6.2's whole list, and the order is part of it. The query goes before the
  /// file rules, because a `<name>` inside one would end it early and leave the
  /// key behind it. Coordinates go after them, because a `<coord>` inside a name
  /// would end the name. The two rules that can match without a dot go first:
  /// a hundred breadcrumbs come through here with every screen that opens, and
  /// most of them have none.
  ///
  /// Every rule replaces rather than drops. A scrubber that returned null on
  /// something it did not recognise would lose exactly the failures nobody has
  /// seen before, and `beforeSend` reads null as "drop this event".
  static String outbound(String msg) {
    var out = _paths(msg);
    out = out.replaceAllMapped(_query, (m) => '${m[1]}?<query>');
    out = out.replaceAllMapped(_refusedAddress, (m) => '${m[1]}<address>');
    if (!out.contains('.')) return out;
    String unlessKept(Match m) => m[1] == null ? m[0]! : '<name>${m[1]}';
    // The path first and the names inside it second, so that a folder that
    // looks like a file (`v.beta pack`) cannot hide the file behind it.
    out = out.replaceAllMapped(
      _flipperPath,
      (path) => path[0]!.replaceAllMapped(_fileInPath, unlessKept),
    );
    out = out.replaceAllMapped(_hostFile, unlessKept);
    out = out.replaceAllMapped(
      _quotedFile,
      (m) => '${m[1]}<name>.${m[2]}${m[1]}',
    );
    out = out.replaceAllMapped(_bareFile, unlessKept);
    return out.replaceAll(_coordinate, '<coord>');
  }
}
