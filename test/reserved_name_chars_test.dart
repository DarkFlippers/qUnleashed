// One declaration of what a name may not contain, and everything that reads it.
//
// Before #266 there were two regexes for one set - a host one in `path.dart`
// that replaced nine characters, a device one in `seed_sub_file.dart` that
// reported the same nine plus the control range - and the English
// `seedNameIllegal` spelling the nine out a third time as words. (Only the
// English: `app_ru.arb` and `app_uk.arb` have never held a `seed` key.) The
// device regex was the correct one, and only its drift against its own test
// was caught by anything.
//
// So this file does two jobs. It restates the nine literally - a test is where
// an expectation is allowed to be spelled a second time, which is what makes a
// change to the constant a deliberate edit in two files rather than a typo. And
// it holds both rules that read the constant to that set and the control range,
// over every ASCII character rather than a sample. To the set and not to each
// other: where a name may start and end, and what else it may hold, is each
// rule's own. #276
//
// What it cannot see: the paint editor's `_sanitizeName`, which refuses far
// more (`[^A-Za-z0-9_-]`) and then collapses runs of `_`. That is a different
// rule rather than a third copy of this one - what it produces is a Dolphin
// animation folder name, and the collapsing is tidiness and not a storage
// limit - so #266 leaves it where it is.
//
// What it also cannot see, structurally: whether a rule holds its own private
// copy of the set. Giving `deviceNameProblem` back its old `_illegalInName`
// leaves every test here green, because an identical copy gives identical
// answers. These tests catch divergence, which is the failure
// that matters; the single-sourcing itself is held by review.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/path.dart';
import 'package:qunleashed/services/localization/l10n.dart';

/// The nine, spelled out. Windows reserves them and a FAT volume cannot hold
/// them, which is why one list serves a host path and a path on the Flipper.
const _nine = [r'\', '/', ':', '*', '?', '"', '<', '>', '|'];

/// Characters outside ASCII, which the host rule keeps and the device rule
/// refuses. One list, because the two tests that use it assert *opposite*
/// answers on it - a character added to only one copy leaves the half it was
/// added for untested.
const _nonAscii = ['я', 'Ї', 'ß', '漢', '🙂'];

/// `U+00a0`, the way every `reason` in this file spells a code unit. Decimal
/// is unreadable for the thing being asserted here.
String _u(int unit) => 'U+${unit.toRadixString(16).padLeft(4, '0')}';

/// A string from the English ARB, read as text.
///
/// The ARB and not the generated class, because the assertion is about what
/// the source says: a translator reading `commonNameIllegal` must not find the
/// nine spelled out in it. What the *generated* class does with the
/// placeholder is a separate assertion, and that one does go through `l10n`.
String _arbString(String key) {
  final arb = jsonDecode(
    File('translations/app_en.arb').readAsStringSync(),
  ) as Map<String, dynamic>;
  final value = arb[key];
  if (value is! String) {
    throw StateError('$key is not a string in app_en.arb');
  }
  return value;
}

void main() {
  group('the declaration', () {
    test('is exactly the nine', () {
      expect(reservedNameChars.split(''), _nine);
    });

    test('spells each of them once, for the user to read', () {
      expect(reservedNameCharsSpelled, _nine.join(' '));
    });
  });

  test('both rules cover that set and the control range, and no other ASCII '
      'character', () {
    // Every code unit below 0x80, not a sample. Refusing too much is as much a
    // fault as refusing too little - a dash, a bracket, a space - and in a rule
    // written as a character class a `-` added to the constant would open a
    // range and swallow everything between its neighbours.
    //
    // A control character is a problem of its own on the device, because the
    // message for the nine lists what it refuses: a user who pasted a newline
    // and is shown that list has been told nothing about what they typed.
    //
    // In the middle of a name, because that is where the rules are about
    // characters alone.
    for (var unit = 0; unit < 0x80; unit++) {
      final char = String.fromCharCode(unit);
      final control = unit <= 0x1f || unit == 0x7f;
      final reserved = _nine.contains(char);
      expect(
        sanitizePathSegment('gate${char}1'),
        control || reserved ? 'gate_1' : 'gate${char}1',
        reason: 'the host rule on ${_u(unit)}',
      );
      expect(
        deviceNameProblem('gate${char}1', maxBytes: deviceNameMaxBytes),
        control
            ? DeviceNameProblem.controlCharacter
            : reserved
            ? DeviceNameProblem.illegalCharacter
            : null,
        reason: 'the device rule on ${_u(unit)}',
      );
    }
  });

  group('isNonAsciiNameChar', () {
    test('is every code unit above 0x7f and none below', () {
      // The boundary rather than a sample of letters, because the firmware's
      // `path_contains_only_ascii` draws it at `> '~'` - and `0x7f` itself is
      // on the refused side there, reached by `isControlNameChar` here. An
      // off-by-one that moved this to `>= 0x7f` or `> 0x80` would leave every
      // other test in this file green.
      expect(isNonAsciiNameChar(0x7e), isFalse);
      expect(
        isNonAsciiNameChar(0x7f),
        isFalse,
        reason:
            'DEL is the control '
            "rule's, so that the user gets the message about an invisible "
            'character rather than the one about English letters',
      );
      expect(isNonAsciiNameChar(0x80), isTrue);
      // No loop under these three: the partition test below walks every code
      // unit and is strictly stronger. These name the boundary for a reader
      // and fail readably; that is their whole job.
    });

    test('catches both halves of a surrogate pair', () {
      // An emoji is two code units, neither of which is the character itself,
      // and `deviceNameProblem` walks `codeUnits` - so this is the spelling the
      // implementation actually depends on. A `runes` assertion beside it
      // would pass for any threshold between 0x7f and 0x1f641 and so pins
      // nothing; it is deliberately not here.
      expect('🙂'.codeUnits, hasLength(2));
      expect('🙂'.codeUnits.every(isNonAsciiNameChar), isTrue);
    });

    test('partitions every code unit with the control rule', () {
      // One assertion in two halves, over the whole UTF-16 range because that
      // is what `codeUnits` can produce and nothing can hand either predicate
      // more.
      //
      // No gap: the firmware's `path_contains_only_ascii` accepts exactly
      // 0x20-0x7e, so every other code unit must be caught by one of the two
      // or `deviceNameProblem` passes a name the RPC layer will refuse. A gap here
      // is the whole of #282.
      //
      // No overlap: the two decide which of two messages the user is shown, so
      // a code unit matching both would make that depend on the order the
      // checks happen to run in. 0x7f is the only value where it could, which
      // is why this walks every unit rather than striding - a sparse sweep
      // skips the one case the rule exists for.
      final gaps = <String>[];
      final overlaps = <String>[];
      for (var unit = 0; unit <= 0xffff; unit++) {
        final refused = isControlNameChar(unit) || isNonAsciiNameChar(unit);
        if (refused == (unit >= 0x20 && unit <= 0x7e)) gaps.add(_u(unit));
        if (isControlNameChar(unit) && isNonAsciiNameChar(unit)) {
          overlaps.add(_u(unit));
        }
      }
      // Collected rather than asserted per unit, so a failure names every
      // offending code unit instead of aborting on the first.
      expect(gaps, isEmpty, reason: 'judged wrongly against 0x20-0x7e');
      expect(overlaps, isEmpty, reason: 'claimed by both predicates');
    });
  });

  group('the host rule', () {
    test('trims a control character off the ends rather than leaving a '
        'stand-in for it', () {
      // The edge case that covering the control range introduced (#266).
      // `.trim()` used to remove a trailing newline that nothing else touched;
      // replacing first would leave `name_` instead - and some call sites derive
      // a persistent per-device folder, so an install made under the old
      // spelling would look up a directory that no longer matches and read
      // empty. Trimming first keeps the old answer.
      expect(sanitizePathSegment('name\n'), 'name');
      expect(sanitizePathSegment('\rname'), 'name');
      expect(sanitizePathSegment('\n\n'), '');
      expect(sanitizePathSegment('  name  '), 'name');
      // A NUL is not whitespace, so `trim` does not reach it and `_` is the
      // answer. Pinned because it is the one edge where the two differ, and
      // because before #266 a NUL survived into the file name untouched.
      expect(sanitizePathSegment('name\u0000'), 'name_');
    });

    test('replaces a dot at the end, which Windows would drop', () {
      // One is enough: the dots before it are no longer at the end.
      expect(sanitizePathSegment('gate.'), 'gate_');
      expect(sanitizePathSegment('gate...'), 'gate.._');
      expect(sanitizePathSegment('gate. '), 'gate_');
      // Neither may be left for a path to act on.
      expect(sanitizePathSegment('.'), '_');
      expect(sanitizePathSegment('..'), '._');
    });

    test('keeps every other dot', () {
      // An archive holds names like `.gitignore`, and is unpacked by this rule.
      expect(sanitizePathSegment('.gate'), '.gate');
      expect(sanitizePathSegment('gate..v2.sub'), 'gate..v2.sub');
    });
  });

  group('the device rule', () {
    test('parts company with the host rule above ASCII, on purpose', () {
      // A place where the two rules are *meant* to disagree, so it is pinned
      // rather than left to the reader: the firmware's RPC layer refuses the
      // name and a host filesystem does not. Asserting both halves, because a
      // "fix" that shared the refusal would quietly start replacing these
      // with `_` at every `sanitizePathSegment` call site - some of which
      // derive a persistent per-device folder, so the rename would strand an
      // existing install. #282
      for (final char in _nonAscii) {
        expect(
          deviceNameProblem('gate${char}1', maxBytes: deviceNameMaxBytes),
          DeviceNameProblem.nonAscii,
          reason: '"$char" must be refused for the device',
        );
        expect(
          sanitizePathSegment('gate${char}1'),
          'gate${char}1',
          reason: '"$char" must survive into a host file name',
        );
      }
    });
  });

  group('the sentence shown to the user', () {
    test('takes the list rather than spelling it out', () {
      final english = _arbString('commonNameIllegal');
      expect(
        english,
        contains('{chars}'),
        reason: 'the ARB must interpolate the list, not restate it',
      );
      for (final bad in _nine) {
        expect(
          english,
          isNot(contains(bad)),
          reason:
              'the ARB still names "$bad" itself, so removing it from '
              'reservedNameChars would leave this sentence behind',
        );
      }
    });

    test('does not name the nine in the control sentence either', () {
      // The sentence that cannot list what it refuses. If it grew the nine it
      // would be pointing the user at characters that are not the problem.
      final english = _arbString('commonNameControlChar');
      for (final bad in _nine) {
        expect(english, isNot(contains(bad)), reason: bad);
      }
    });

    test('interpolates what it is given', () {
      // The placeholder existing is not the same as it reaching the string:
      // gen-l10n is happy to generate a method whose argument is unused, which
      // is exactly what a translation that spells the nine out produces.
      expect(l10n.commonNameIllegal('ZZTOP'), contains('ZZTOP'));
    });
  });
}
