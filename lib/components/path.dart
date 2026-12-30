import 'dart:convert';
import 'dart:io' as io;

/// Joins [parts] with the host path separator, skipping empty segments.
String pathJoin(Iterable<String> parts) {
  final sep = io.Platform.pathSeparator;
  final out = <String>[];
  for (final raw in parts) {
    if (raw.isEmpty) continue;
    out.add(raw);
  }
  return out.join(sep);
}

/// The characters a name may not carry, written down once.
///
/// Two rules read it: [sanitizePathSegment] replaces them for a host path, and
/// [deviceNameProblem] reports them for a name on the Flipper. They
/// are the nine Windows reserves, and a single path segment cannot carry any
/// of them on the Flipper either — so the two rules were one set spelled
/// twice, in two files, with the English ARB sentence spelling it a third
/// time and nothing checking any of the three against each other. #266
///
/// What else each of them refuses is its own, because the two have different
/// names to judge and different people to answer. #276
///
/// "Cannot carry" is the volume's rule here: `create_name` in
/// `lib/fatfs/ff.c` rejects seven of the nine plus DEL, while `/` and `\`
/// break the segment instead of being rejected. The RPC layer above it
/// refuses eight of them too, which is [isNonAsciiNameChar]'s subject rather
/// than this one's.
///
/// Not every naming rule in the app: the paint editor's `_sanitizeName`
/// refuses far more and then collapses runs of `_`, which makes it a
/// different rule rather than a copy of this one.
///
/// Order is the order the ARB string listed them in, because
/// [reservedNameCharsSpelled] is what the user is shown.
const reservedNameChars = r'\/:*?"<>|';

/// [reservedNameChars] as a list to show a user: `\ / : * ? " < > |`.
///
/// Derived rather than typed into a translatable string, so that adding a
/// tenth character cannot leave the sentence behind.
///
/// It lists only the nine. Both rules also cover the control range, which this
/// cannot say — a name is refused for a control character through its own
/// message rather than this list. See [DeviceNameProblem].
final reservedNameCharsSpelled = reservedNameChars.split('').join(' ');

/// Whether [unit] is one of the nine [reservedNameChars].
bool isReservedNameChar(int unit) => reservedNameChars.codeUnits.contains(unit);

/// Whether [unit] is a character no name may carry and
/// [reservedNameCharsSpelled] cannot name: a C0 control, or DEL.
///
/// Apart from [isReservedNameChar] so that a rule reporting a problem to a user
/// can tell the two apart and say something they can act on — "a name cannot
/// contain \ / : * ? " < > |" names nothing a user who pasted a newline typed.
bool isControlNameChar(int unit) => unit <= 0x1f || unit == 0x7f;

/// Whether [unit] is outside ASCII, which a path on the **Flipper** may not
/// carry and a path on the host may.
///
/// Deliberately not applied by [sanitizePathSegment]: a host filename holds a
/// Cyrillic letter perfectly well, and replacing one with `_` would mangle names
/// this app has no reason to touch. The device is the one with the rule.
///
/// The rule is `path_contains_only_ascii` in the firmware's
/// `lib/toolbox/path.c`, which takes the segment after the last `/` and
/// refuses any byte outside `0x20`-`0x7e` — **and** the eight characters
/// `\<>*|":?`, which is [reservedNameChars] minus the `/` it has already
/// split on. So that one function owns both halves of what a name may not
/// carry, and the nine are refused at this layer as well as by the volume.
/// Only the charset half is new here; the nine were already refused.
///
/// `rpc_storage.c` calls it and answers `ERROR_STORAGE_INVALID_NAME` for a
/// Write, a Mkdir, a Rename (on `new_path` only - so a name that reached the
/// card by other means can be renamed *away* from) and a TarExtract (on
/// `out_path` only). Two read paths use it to drop rather than to fail: the
/// List filter, so such a file is not listed at all, and
/// `rpc_system_storage_is_dir_is_empty`, which makes a directory holding
/// nothing else report itself empty. A Stat does *not* check - it goes
/// straight to `storage_common_stat` - so one of these paths does stat
/// successfully. #282
///
/// Function names and not line numbers, here and below: the firmware is not
/// vendored and not a submodule, so a `:NNN` cannot be checked by anything in
/// CI and is wrong at the next release while still reading as precise.
///
/// A code unit rather than a byte, which is the same test: a string has a
/// code unit above `0x7f` exactly when its UTF-8 has a byte above `0x7f`.
/// Both halves of a surrogate pair are above it, so an emoji is caught by
/// either spelling. Nothing can hand either predicate a value above `0xffff`,
/// because every caller walks `codeUnits`, and those are UTF-16.
///
/// What this is *not* about is FatFS, which would take such a name: the
/// firmware sets `_LFN_UNICODE 0` and `_CODE_PAGE 850`, and the CP850 table
/// in `lib/fatfs/option/ccsbcs.c` maps all 128 high bytes injectively, so the
/// volume both accepts one and reads it back unchanged. The refusal is the RPC
/// layer's, one above the volume, and it is the only layer this app talks to.
bool isNonAsciiNameChar(int unit) => unit > 0x7f;

/// Makes [input], a name some machine supplied - a release tag, an app folder, a
/// device name - into one the host can write, with `_` for what it cannot.
///
/// That is the nine [reservedNameChars]; the control range, because Windows
/// refuses all of it but DEL, and on a POSIX host nothing can comfortably quote
/// such a name (#266); and a dot at the end, because Windows drops it. There
/// `gate.` is written as `gate`, over a `gate` that is there already, and
/// nothing can be written into a folder called `...`. #276
///
/// Not every rule Windows has: it still refuses `CON`, `NUL` and the other names
/// it keeps for its own devices, with an extension too. #823
///
/// Trimmed before replacing, not after. A name ending in a newline used to
/// have it trimmed away, and replacing first would turn it into a trailing `_`
/// — a different directory from the one an existing install already has, for
/// the call sites that derive a persistent per-device folder.
String sanitizePathSegment(String input) {
  final name = String.fromCharCodes([
    for (final unit in input.trim().codeUnits)
      isReservedNameChar(unit) || isControlNameChar(unit) ? 0x5f : unit,
  ]);
  return name.endsWith('.') ? '${name.substring(0, name.length - 1)}_' : name;
}

/// Resolves an archive entry name under [rootPath]. Returns `null` when the
/// entry would escape it, and equally when cleaning leaves nothing to write
/// (`''`, `'/'`, `'./.'`) — callers skip both cases alike.
///
/// Entry names come out of an archive downloaded from somewhere else, so a
/// `..` segment is a hostile entry rather than a path to repair: it is refused
/// instead of being normalized away. A Windows drive prefix is not a
/// separator and survives splitting, so `C:` is defused by
/// [sanitizePathSegment] into a plain `C_` rather than reaching another volume.
///
/// A segment is trimmed before it is compared, so `'.. '` is refused like
/// `'..'`. #29
///
/// `dartufbt` has a rule of its own for the zip of an SDK or a toolchain: it
/// renames nothing, because one renamed file breaks either of them.
///
/// The containment check is lexical: it does not resolve symlinks, so a caller
/// that turns entries into links can still escape [rootPath].
String? resolveArchivePath(
  String rootPath,
  String entryName, {
  String? separator,
}) {
  final segments = <String>[];
  for (final raw in entryName.split(RegExp(r'[/\\]'))) {
    final part = raw.trim();
    if (part.isEmpty || part == '.') continue;
    if (part == '..') return null;
    segments.add(sanitizePathSegment(part));
  }
  if (segments.isEmpty) return null;
  return [rootPath, ...segments].join(separator ?? io.Platform.pathSeparator);
}

/// Resolves an archive entry that sits inside a single wrapper folder — the
/// shape GitHub's source archives come in — under [rootPath].
///
/// The wrapper is whatever the first segment happens to be rather than a name
/// worth checking, so it is stripped and an entry sitting beside it at the
/// archive root is skipped. Containment is [resolveArchivePath]'s.
String? resolveWrappedArchivePath(
  String rootPath,
  String entryName, {
  String? separator,
}) {
  final name = entryName.replaceAll('\\', '/');
  final slash = name.indexOf('/');
  if (slash < 0) return null;
  return resolveArchivePath(
    rootPath,
    name.substring(slash + 1),
    separator: separator,
  );
}

/// Last segment of a `/`-separated path, e.g. `/ext/apps/foo.fap` -> `foo.fap`.
String basename(String path) {
  final slash = path.lastIndexOf('/');
  return slash < 0 ? path : path.substring(slash + 1);
}

/// Everything before the last `/`, empty when the path has no directory part.
String dirname(String path) {
  final slash = path.lastIndexOf('/');
  return slash < 0 ? '' : path.substring(0, slash);
}

/// [name] as the card keeps it, without the dots and spaces at its end: to the
/// card, `gate.sub.` is `gate.sub` (`create_name` in the firmware's
/// `lib/fatfs/ff.c`).
///
/// A name with nothing else in it is left as it is, for the Flipper to refuse.
String nameOnCard(String name) {
  final kept = name.replaceFirst(RegExp(r'[. ]+$'), '');
  return kept.isEmpty ? name : kept;
}

/// [name] with the lowest number, from 2 up, that makes it free:
/// `gate (2).sub`.
String numberedName(String name, bool Function(String name) isTaken) {
  final dot = name.lastIndexOf('.');
  final stem = dot > 0 ? name.substring(0, dot) : name;
  final ext = dot > 0 ? name.substring(dot) : '';
  for (var n = 2; ; n++) {
    final candidate = '$stem ($n)$ext';
    if (!isTaken(candidate)) return candidate;
  }
}

/// [path] on the Flipper, spelled one way for every name the card has for it.
///
/// Two paths with the same answer are one file there: the card is blind to
/// case, `/any` is another name for `/ext` (`storage_get_data` in the
/// firmware), and `/int` is its folder `.int` (`storage_process_alias`). Older
/// firmware kept `/int` on a storage of its own, so there `/int/a` and
/// `/ext/.int/a` are two files. Use a match only as a reason to leave a file
/// alone.
///
/// For comparing. A request is sent the path as it was listed. #725
String devicePathKey(String path) {
  final lower = path.toLowerCase();
  for (final (alias, folder) in const [
    ('/any', '/ext'),
    ('/int', '/ext/.int'),
  ]) {
    if (lower == alias || lower.startsWith('$alias/')) {
      return '$folder${lower.substring(alias.length)}';
    }
  }
  return lower;
}

/// Why a name the user typed cannot be written to the Flipper, or null when
/// nothing is.
///
/// An enum rather than a message, so that the rule can live here - where the
/// character set it reads already does - while the sentence lives where the
/// localizations are. `NameRule.describe` is the mapping, and it is exhaustive,
/// so a member added here is a compile error there rather than a name refused
/// with nothing said. It began as `SeedNameProblem`, in a feature folder four
/// directories down, which is why the prompts that write a user-named file to
/// the device did not call it. #277
enum DeviceNameProblem {
  /// Nothing, or nothing but space.
  ///
  /// Rendered where a prompt has somewhere to put it - the replace dialog's
  /// rename field says so while the field is empty - and reported by
  /// `SeedController.save`, which can be reached with any string. The two
  /// prompts that do *not* render it refuse it another way: `QNameDialog`
  /// keeps its confirm button disabled, because an error on a field the user
  /// has just cleared reads as a complaint about their typing, and the inline
  /// rename closes its editor.
  empty,

  /// Longer than the caller's byte budget. In bytes, not characters: no name
  /// this accepts can tell the two apart, because [nonAscii] is refused first,
  /// but `length` got it wrong once at 126 bytes and relaxing that rule would
  /// make them differ again.
  tooLong,

  /// One of the nine [reservedNameChars]. Separate from [controlCharacter]
  /// because the message for this one can list what it refuses and the message
  /// for that one cannot.
  illegalCharacter,

  /// A C0 control character or DEL, which a paste can carry in and a keyboard
  /// cannot type.
  controlCharacter,

  /// Anything outside ASCII. Its own problem rather than [illegalCharacter]
  /// because that message lists nine characters, none of which is the one the
  /// user typed, and the fix is different: there is no escaping or quoting
  /// that gets a Cyrillic letter onto the device, the name has to be written
  /// in ASCII. See [isNonAsciiNameChar].
  ///
  /// Refusing it was #266's open question and #282 is the answer: accepting
  /// one bought nothing except a write that failed afterwards, saying only
  /// that it had failed.
  nonAscii,

  /// Starts or ends with a dot.
  dotEdge,
}

/// The longest name the Flipper's own storage will carry, in bytes.
///
/// FatFS long-file-name entries hold as many characters as `_MAX_LFN`, which
/// the firmware sets to 255. A macro name and no path, for the reason
/// [isNonAsciiNameChar] gives: the firmware is not vendored here, so nothing
/// in CI can check one.
///
/// Characters there and bytes here, which is the same number only because
/// [isNonAsciiNameChar] is refused first - the firmware builds FatFS with
/// `_LFN_UNICODE 0`, so one byte is one character on the volume too.
///
/// It is the rule's widest setting because it is the volume's limit rather
/// than any feature's: a caller whose own layer is stricter passes its own
/// number, as the Sub-GHz name does at 63.
const deviceNameMaxBytes = 255;

/// The budget for a base name that [extension] will be appended to, dot
/// included.
///
/// Here rather than at the prompt that needs it, because the prompt is not
/// where the extension is added: the archive controller composes
/// `'$name.$extension'` and the field holds only the first half, so a prompt
/// computing this for itself is reverse-engineering another layer's
/// composition - and the arithmetic goes quietly wrong the day that layer
/// appends anything else. #277
///
/// Counted through UTF-8 like every other budget here, even though no
/// extension in this app is anything but ASCII: the one place a byte count
/// must not be a character count is the type whose whole discipline is bytes.
int deviceNameBudgetFor(String extension) =>
    deviceNameMaxBytes - utf8.encode(extension).length - 1;

/// What is wrong with [raw] as one path segment on the Flipper.
///
/// These are the storage layer's rules, not the on-screen keyboard's. The
/// Flipper's own text input offers `a-z`, `A-Z`, `0-9`, `_` and the space that
/// its shifted `_` produces (`text_input.c`, `char_to_uppercase`), but a file
/// written over RPC lands on a FAT volume and is listed by a browser that is
/// perfectly happy with a dash too - so refusing one would be this app
/// inventing a rule the device does not have.
///
/// Three layers own the refusals, and which owns what is worth keeping
/// straight because it is re-derived every time someone asks whether a rule is
/// too strict. Two of them are described where their characters are:
/// [reservedNameChars] for the volume's, [isNonAsciiNameChar] for the RPC
/// layer's - and it is eight of the nine there, not nine, because `/` has
/// already been split on by the time it looks.
///
/// The third is this app's own, and nothing else here states it:
/// [DeviceNameProblem.dotEdge], which both layers below would accept. A
/// leading dot hides the file from the Flipper's own browser -
/// `browser_filter_by_name` in `file_browser_worker.c` skips any name starting
/// with one while `hide_dot_files` is set - so the file writes and the user
/// then cannot find what they just saved, which is worse than being told no. A
/// trailing dot is dropped by the volume (`create_name`), so the saved name is
/// not the typed one. It is refused before an extension too, to keep one rule
/// for every prompt.
///
/// Takes one segment, not a path: a `/` in [raw] is one of
/// [reservedNameChars] and is refused rather than read as a separator.
///
/// **The order is user-facing policy, not an implementation detail.** A name
/// that breaks two rules has to report the one whose fix the next refusal
/// would not undo: a long non-ASCII name reported as
/// [DeviceNameProblem.tooLong] sends the user to shorten something that is
/// refused at any length, and a Cyrillic name starting with a dot reported as
/// [DeviceNameProblem.dotEdge] does one problem over. So the order is: a
/// control character first, for the reason [isControlNameChar] gives; then
/// non-ASCII; then the nine; then the dot rule; and the length last of all.
/// `test/device_name_rule_test.dart` holds that order as a table, with the
/// reasoning for each pair.
///
/// [maxBytes] is required rather than defaulted: no caller in `lib/` wants
/// "whatever the volume takes" without saying so, and a forgotten argument
/// would quietly mean 255 - which for a Sub-GHz name is one that writes fine
/// and is truncated by the first rename on the device. [deviceNameRule] is the
/// named way to ask for the volume's own limit.
DeviceNameProblem? deviceNameProblem(String raw, {required int maxBytes}) {
  final name = raw.trim();
  if (name.isEmpty) return DeviceNameProblem.empty;
  if (name.codeUnits.any(isControlNameChar)) {
    return DeviceNameProblem.controlCharacter;
  }
  if (name.codeUnits.any(isNonAsciiNameChar)) {
    return DeviceNameProblem.nonAscii;
  }
  if (name.codeUnits.any(isReservedNameChar)) {
    return DeviceNameProblem.illegalCharacter;
  }
  if (name.startsWith('.') || name.endsWith('.')) {
    return DeviceNameProblem.dotEdge;
  }
  if (utf8.encode(name).length > maxBytes) return DeviceNameProblem.tooLong;
  return null;
}
