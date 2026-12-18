// A Flipper key dictionary as the line list it is on the SD card, read the way
// the firmware reads it.
//
// The firmware's reader is `keys_dict_read_key_line` in
// `lib/toolbox/keys_dict.c`, and it is more permissive than the files it is
// meant for. A line not starting with `#` is cut to the key's width *before*
// its length is checked, with the newline counted as one more character - so a
// line one digit short is accepted with the newline parsed as its last digit,
// a line one digit long is accepted with the digit dropped, an indented
// comment is read as a key, and a pair of characters that is not hex is read
// as whatever byte the pair before it left in the buffer (`keys_dict_str_to_int`
// reuses one; for the first pair, whatever was there). None of that is visible
// on the Flipper's own screen, which caps its list at 100 keys and prints the
// bytes it parsed.
//
// So this classifies every line twice: what a person reading the file meant,
// and what the Flipper will actually try. Where the two agree the line is a
// key; where they do not it is a problem the page shows. Two disagreements are
// not shown but corrected on the next save, because what was meant is not in
// doubt: an indented comment is written back in column 0, and a line of
// nothing but spaces - long enough for the Flipper to try as a key - is
// written back empty. Comments and blank lines are not listed, and stay where
// they are - the app moves and deletes key lines only, which is exactly what
// the Flipper's own Delete does.
//
// Lengths here are counted in UTF-16 code units where the firmware counts
// bytes, and a byte that is not UTF-8 is read as U+FFFD. A dictionary is
// ASCII; only a problem line with other text in it can come out differently.
//
// The other half is the write. The firmware deletes a key in place by seeking
// back exactly `width + 1` bytes from the end of its line
// (`keys_dict_delete_key`), so a line that is anything other than the key and
// `\n` - CRLF, trailing spaces, a note after the key - makes the Flipper's
// Delete eat the wrong bytes and run the next key into what is left. Every line
// this writes is therefore one of: an upper-case key and `\n`, a comment
// starting in column 0, an empty line, or a problem line exactly as it was
// read. A problem line is never rewritten behind the user's back: it is shown,
// and fixed or deleted by hand.
import 'dart:convert';

/// What one line of a dictionary is.
enum KeyLineKind {
  /// A key the Flipper tries exactly as written.
  key,

  /// A line that looks like it was meant to be a key, and that the Flipper
  /// does not try as written. [KeyLine.problem] says what it does instead.
  problem,

  /// A `#` comment. Hidden in the app, kept in place in the file.
  comment,

  /// Nothing but whitespace.
  blank,
}

/// What the Flipper does with a [KeyLineKind.problem] line.
enum KeyLineProblem {
  /// It reads a key from the line, but not the one written there.
  /// [KeyLine.flipperReads] is that key when it can be told.
  misread,

  /// It skips the line: too short to be a key.
  skipped,
}

/// One line of a dictionary file.
final class KeyLine {
  const KeyLine._({
    required this.kind,
    required this.text,
    this.problem,
    this.flipperReads,
  });

  /// A key. Callers upper-case it: the only spelling this writes.
  const KeyLine._key(String key) : this._(kind: KeyLineKind.key, text: key);

  const KeyLine._comment(String text)
    : this._(kind: KeyLineKind.comment, text: text);

  static const KeyLine _blank = KeyLine._(kind: KeyLineKind.blank, text: '');

  final KeyLineKind kind;

  /// What is written back for this line: the key for [KeyLineKind.key], the
  /// comment from its `#` on, and for a problem the line exactly as it was
  /// read - minus any `\r`, which the firmware discards wherever it appears.
  final String text;

  /// Set when [kind] is [KeyLineKind.problem].
  final KeyLineProblem? problem;

  /// The key the Flipper reads from a [KeyLineProblem.misread] line, when the
  /// characters it reads are all hex. Null when one pair is not: that byte is
  /// then whatever the buffer held, and the key is nothing worth printing.
  final String? flipperReads;

  /// The key, for a [KeyLineKind.key] line.
  String? get key => kind == KeyLineKind.key ? text : null;

  /// Whether this line is one the page lists: a key or a problem.
  bool get isEntry => kind == KeyLineKind.key || kind == KeyLineKind.problem;

  // No value equality, on purpose. Two copies of one key are two lines, and
  // the page tells rows apart by which line object they are; a `==` on the
  // text would invite a `ValueKey(line)` that makes them one row again.

  @override
  String toString() => 'KeyLine(${kind.name}, $text)';
}

final _hex = RegExp(r'^[0-9A-Fa-f]+$');

bool _isHex(String s) => s.isNotEmpty && _hex.hasMatch(s);

/// Classifies one line, \r already removed, into the lines it is written back
/// as - two when a note after a key is moved onto its own line above it.
List<KeyLine> _classify(String line, int keyChars) {
  // Column 0 only, as the firmware tests it.
  if (line.startsWith('#')) return [KeyLine._comment(line)];

  final trimmed = line.trim();
  if (trimmed.isEmpty) return const [KeyLine._blank];

  // An indented comment is a comment to anyone reading the file and a key to
  // the Flipper, once it is long enough. Written back from its `#`, which is
  // what it was meant to be - nothing is lost, and the Flipper stops trying it.
  if (trimmed.startsWith('#')) return [KeyLine._comment(trimmed)];

  final hash = trimmed.indexOf('#');
  final body = (hash < 0 ? trimmed : trimmed.substring(0, hash)).trimRight();

  if (body.length == keyChars && _isHex(body)) {
    final key = body.toUpperCase();
    // The Flipper takes the first `keyChars` characters of the line, so it
    // reads this key exactly when the line starts with it. What follows - a
    // space, a note - it never sees.
    if (!line.startsWith(body)) {
      return [
        KeyLine._(
          kind: KeyLineKind.problem,
          text: line,
          problem: KeyLineProblem.misread,
        ),
      ];
    }
    if (hash < 0) return [KeyLine._key(key)];
    // A note after a key reads fine, and is what breaks the Flipper's own
    // Delete. Kept on a line of its own above the key. Like any comment it
    // stays where it is after that, so a key later put in between, or this one
    // moved, leaves it beside another.
    return [KeyLine._comment(trimmed.substring(hash)), KeyLine._key(key)];
  }

  // Not a key to a person. What the Flipper makes of it: the line and its
  // newline, cut to the width - and anything shorter than the width is skipped.
  final withNewline = '$line\n';
  if (withNewline.length < keyChars) {
    return [
      KeyLine._(
        kind: KeyLineKind.problem,
        text: line,
        problem: KeyLineProblem.skipped,
      ),
    ];
  }
  final read = withNewline.substring(0, keyChars);
  return [
    KeyLine._(
      kind: KeyLineKind.problem,
      text: line,
      problem: KeyLineProblem.misread,
      flipperReads: _isHex(read) ? read.toUpperCase() : null,
    ),
  ];
}

/// A dictionary: every line of the file, in order.
///
/// Immutable. An edit returns a new document, which is what lets a page show
/// one while the previous one is still being written. Lines are carried over
/// by reference, so a line keeps its identity through every edit.
final class KeyDictDocument {
  KeyDictDocument._(this.keyChars, List<KeyLine> lines)
    : lines = List.unmodifiable(lines);

  /// An empty dictionary: what a file that does not exist yet reads as.
  KeyDictDocument.empty({required int keyChars}) : this._(keyChars, const []);

  /// Reads [text] the way the firmware does.
  ///
  /// A last line without a newline is a line: `keys_dict_alloc` appends the
  /// missing newline before it reads anything.
  factory KeyDictDocument.parse(String text, {required int keyChars}) {
    final parts = text.split('\n');
    if (parts.last.isEmpty) parts.removeLast();
    return KeyDictDocument._(keyChars, [
      for (final part in parts)
        ..._classify(part.replaceAll('\r', ''), keyChars),
    ]);
  }

  /// Reads a file's bytes. Not strict about UTF-8: a dictionary is ASCII, and
  /// a stray byte in a comment is no reason to refuse to show the keys.
  factory KeyDictDocument.decode(List<int> bytes, {required int keyChars}) =>
      KeyDictDocument.parse(
        utf8.decode(bytes, allowMalformed: true),
        keyChars: keyChars,
      );

  /// Hex characters in one key: 12 for MIFARE Classic, 32 for the 16-byte
  /// keys, 8 for a T5577 password.
  final int keyChars;

  /// Every line, comments and blanks included.
  final List<KeyLine> lines;

  /// Where each entry - each key or problem line - sits in [lines].
  late final List<int> _entryLines = [
    for (var i = 0; i < lines.length; i++)
      if (lines[i].isEntry) i,
  ];

  /// The keys and problem lines, in file order: what the page lists, and the
  /// order the Flipper tries them in.
  late final List<KeyLine> entries = List.unmodifiable([
    for (final i in _entryLines) lines[i],
  ]);

  /// Every key, upper-cased, once each.
  late final Set<String> keys = Set.unmodifiable({
    for (final line in lines) ?line.key,
  });

  /// For each of [entries], whether its key is on an entry above it too.
  late final List<bool> repeats = _repeats(entries);

  static List<bool> _repeats(List<KeyLine> entries) {
    final seen = <String>{};
    return List.unmodifiable([
      for (final line in entries) line.key != null && !seen.add(line.key!),
    ]);
  }

  /// The file this document writes. Empty for an empty dictionary, and
  /// otherwise every line followed by `\n` - the last one included, which
  /// `keys_dict_alloc` would otherwise have to add on the Flipper.
  String serialize() => _text;

  late final String _text = lines.isEmpty
      ? ''
      : '${lines.map((l) => l.text).join('\n')}\n';

  List<int> encode() => utf8.encode(serialize());

  /// Where a line goes to become entry number [at].
  ///
  /// Directly before the entry it is to precede - below any comment above
  /// that entry, so a header comment at the top of the file stays on top -
  /// or directly after the last entry when it is to be last. With no entries
  /// at all, at the end of the file.
  static int _insertionLine(List<KeyLine> lines, int at) {
    var seen = 0;
    var lastEntry = -1;
    for (var i = 0; i < lines.length; i++) {
      if (!lines[i].isEntry) continue;
      if (seen == at) return i;
      seen++;
      lastEntry = i;
    }
    return lastEntry < 0 ? lines.length : lastEntry + 1;
  }

  /// Adds [key] as entry number [at]: 0 is the top, [entries]`.length` the
  /// bottom. [key] must already be a valid key of this dictionary - see
  /// [parseKeyInput].
  KeyDictDocument insertKey(String key, int at) {
    _checkKey(key);
    final next = [...lines];
    next.insert(_insertionLine(next, at), KeyLine._key(key.toUpperCase()));
    return KeyDictDocument._(keyChars, next);
  }

  /// Without the entries [at] names, in one edit: a delete of one or more,
  /// or a clean-up. Comments stay, the one above a removed entry too.
  KeyDictDocument removeEntries(Set<int> at) {
    if (at.isEmpty) return this;
    final drop = {for (final i in at) _entryLines[i]};
    return KeyDictDocument._(keyChars, [
      for (var i = 0; i < lines.length; i++)
        if (!drop.contains(i)) lines[i],
    ]);
  }

  /// Moves entry [from] so that it becomes entry [to], counted in the list
  /// after the move. Comments do not move with it.
  KeyDictDocument move(int from, int to) {
    if (from == to) return this;
    final next = [...lines];
    final line = next.removeAt(_entryLines[from]);
    next.insert(_insertionLine(next, to), line);
    return KeyDictDocument._(keyChars, next);
  }

  /// Moves the entries [at] names to the top of the list, or to the bottom,
  /// in their order, as one edit: what moving them one by one, top first,
  /// with [move] does - the n-th to entry n, or each to the bottom - in one
  /// pass. Comments do not move with them.
  ///
  /// To the top, they go directly above the first entry that is not moving,
  /// and those above it already stay where they are. To the bottom, they go
  /// directly after the place of the last entry, whether or not that one
  /// moves. Itself when nothing moves, so that no edit is counted.
  KeyDictDocument moveEntries(Set<int> at, {required bool top}) {
    if (at.isEmpty) return this;
    final moving = {for (final i in at) _entryLines[i]};
    final int anchor;
    final List<KeyLine> block;
    if (top) {
      anchor = _entryLines.firstWhere(
        (i) => !moving.contains(i),
        orElse: () => -1,
      );
      if (anchor < 0) return this;
      moving.removeWhere((i) => i < anchor);
      if (moving.isEmpty) return this;
      block = [
        for (final i in _entryLines)
          if (moving.contains(i)) lines[i],
      ];
    } else {
      anchor = _entryLines.last;
      block = [
        for (final i in _entryLines)
          if (moving.contains(i)) lines[i],
      ];
    }
    final next = [
      for (var i = 0; i < lines.length; i++) ...[
        if (top && i == anchor) ...block,
        if (!moving.contains(i)) lines[i],
        if (!top && i == anchor) ...block,
      ],
    ];
    for (var i = 0; i < next.length; i++) {
      if (!identical(next[i], lines[i])) {
        return KeyDictDocument._(keyChars, next);
      }
    }
    return this;
  }

  /// Puts [key] in place of entry [at] - a typo fixed, or a problem line
  /// turned into the key it was meant to be.
  KeyDictDocument replaceAt(int at, String key) {
    _checkKey(key);
    final next = [...lines];
    next[_entryLines[at]] = KeyLine._key(key.toUpperCase());
    return KeyDictDocument._(keyChars, next);
  }

  /// Puts back entries [removeEntries] took out, each as entry `at`, in one
  /// pass: what putting them back one by one, top first, would do - each
  /// directly above the entry now at `at`, or after the last entry when `at`
  /// is past the end. One that is here already stays where it is: a line is
  /// in a document once. Itself when none is missing.
  KeyDictDocument restoreEntries(Iterable<({KeyLine line, int at})> removed) {
    final present = Set<KeyLine>.identity()..addAll(lines);
    final missing = [
      for (final r in removed)
        if (!present.contains(r.line)) r,
    ]..sort((a, b) => a.at.compareTo(b.at));
    if (missing.isEmpty) return this;
    final next = <KeyLine>[];
    var pending = 0;
    var entries = 0;
    var afterLastEntry = -1;
    for (final line in lines) {
      if (line.isEntry) {
        while (pending < missing.length && missing[pending].at <= entries) {
          next.add(missing[pending++].line);
          entries++;
        }
        entries++;
      }
      next.add(line);
      if (line.isEntry) afterLastEntry = next.length;
    }
    // Past the last entry: after it, or at the end of a file with none.
    next.insertAll(afterLastEntry < 0 ? next.length : afterLastEntry, [
      for (final r in missing.skip(pending)) r.line,
    ]);
    return KeyDictDocument._(keyChars, next);
  }

  /// This document with the entries of [older] that it lacks put back at the
  /// top, in [older]'s order. Itself when there are none.
  ///
  /// For the copy the recovery tools keep while they rewrite a dictionary, and
  /// leave behind when the rewrite fails: every entry in it either is here
  /// already or belongs here. In front, as `KeyDictStorage._absorbBackup` puts
  /// them, because the copy is the older file - but below a header comment,
  /// and without the copy's comments, which `_absorbBackup` brings back too.
  /// A key is compared by its
  /// upper-case digits, a problem line trimmed and upper-cased; `_absorbBackup`
  /// compares whole lines, a note after a key included.
  KeyDictDocument absorb(KeyDictDocument older) {
    String identity(KeyLine line) => line.key ?? line.text.trim().toUpperCase();
    final have = {for (final line in entries) identity(line)};
    final missing = [
      for (final line in older.entries)
        if (have.add(identity(line))) line,
    ];
    if (missing.isEmpty) return this;
    final next = [...lines]..insertAll(_insertionLine(lines, 0), missing);
    return KeyDictDocument._(keyChars, next);
  }

  void _checkKey(String key) {
    if (key.length != keyChars || !_isHex(key)) {
      throw ArgumentError.value(key, 'key', 'not a $keyChars-digit hex key');
    }
  }
}

/// Why typed text is not a key of a dictionary yet.
enum KeyInputProblem { empty, notHex, tooShort, tooLong }

final _separators = RegExp(r'[\s:\-]');

/// [input] without the spaces, colons and dashes keys get written with -
/// in notes, readers' logs and the Flipper's own screens - and upper-cased.
String normalizeKeyInput(String input) =>
    input.replaceAll(_separators, '').toUpperCase();

/// What a person typed or pasted, as a key of a [keyChars]-digit dictionary.
///
/// Spaces, colons and dashes are dropped - they are how keys get written in
/// notes, readers' logs and the Flipper's own screens - and the rest is
/// upper-cased. [key] is set only when what is left is exactly one key.
({String digits, String? key, KeyInputProblem? problem}) parseKeyInput(
  String input,
  int keyChars,
) {
  final digits = normalizeKeyInput(input);
  final KeyInputProblem? problem;
  if (digits.isEmpty) {
    problem = KeyInputProblem.empty;
  } else if (!_isHex(digits)) {
    problem = KeyInputProblem.notHex;
  } else if (digits.length < keyChars) {
    problem = KeyInputProblem.tooShort;
  } else if (digits.length > keyChars) {
    problem = KeyInputProblem.tooLong;
  } else {
    problem = null;
  }
  return (
    digits: digits,
    key: problem == null ? digits : null,
    problem: problem,
  );
}

/// A key the way the page prints it: groups of four, so a 32-digit key can be
/// checked against a note by eye.
String groupKey(String key) {
  final out = StringBuffer();
  for (var i = 0; i < key.length; i += 4) {
    if (i > 0) out.write(' ');
    out.write(key.substring(i, i + 4 > key.length ? key.length : i + 4));
  }
  return out.toString();
}
