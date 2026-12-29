// The parser for the files the Flipper-side `seed_capturer` app writes.
//
// The sample below is the format that app actually emits - the field order and
// spelling are taken from its `seed_save()`, not invented here.
//
// What it cannot see: whether the capture app still writes this. The two are
// separate repositories, so the only thing that notices a format change is a
// user whose capture stops parsing - which is why the parser says what it could
// not use rather than failing silently.
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/tools/subghz/seed/seed_capture_format.dart';
import 'package:qunleashed/pages/tools/subghz/seed/seed_models.dart';

/// The two lines every capture has to carry, for fixtures that are about
/// something else.
const _header = 'Filetype: Flipper SubGhz Seed Capture\nVersion: 1\n';

const _capture = '''
Filetype: Flipper SubGhz Seed Capture
Version: 1
# Fix + Hop set for offline seed recovery, not a playable .sub
Received: 2026-10-06 21:14:33
Manufacturer: Genius
Protocol: Faac SLH
Frequency: 868350000
Preset: FuriHalSubGhzPresetOok650Async
Fix: A0DC9330
Hops: 3
# Hops in the order they were received
Hop: 29389EF7
Hop: 40101499
Hop: A1F9C88F
''';

/// That there is nothing to say about the file [notes] are on.
void _expectNothingSaid(SeedCaptureNotes notes) {
  expect(notes.refusal, isNull);
  expect(notes.damaged, isFalse);
  expect(notes.hopsMissing, isFalse);
  expect(notes.repeatedHops, 0);
  expect(notes.reasons, isEmpty);
}

/// That [text] cannot be used, for [refusal] and with [reason] in the log.
SeedCaptureNotes _expectRefused(
  String text,
  SeedRefusal refusal,
  Object reason,
) {
  final parsed = SeedCaptureFormat.parse(text);
  expect(parsed.capture, isNull);
  expect(parsed.notes.refusal, refusal);
  expect(parsed.notes.reasons.last, reason);
  return parsed.notes;
}

void main() {
  group('a capture the app wrote', () {
    test('parses every field', () {
      final parsed = SeedCaptureFormat.parse(_capture);
      _expectNothingSaid(parsed.notes);

      final capture = parsed.capture!;
      expect(capture.fix, 0xA0DC9330);
      expect(capture.hops, [0x29389EF7, 0x40101499, 0xA1F9C88F]);
      expect(capture.manufacturer, SeedManufacturer.genius);
      expect(capture.frequencyHz, 868350000);
      expect(capture.isSolvable, isTrue);
    });

    test('keeps the hops in the order they were received', () {
      // Not presentation: the engine accepts only counters running in one
      // direction, so a shuffled list does not solve and an exact reversal
      // solves with the wrong counter. See `SeedCapture.hops`; the native probe
      // pins both.
      final capture = SeedCaptureFormat.parse(_capture).capture!;
      expect(capture.hops.first, 0x29389EF7);
      expect(capture.hops.last, 0xA1F9C88F);
    });

    test('survives CRLF, which is how the file arrives off some cards', () {
      final capture = SeedCaptureFormat.parse(_capture.replaceAll('\n', '\r\n'))
          .capture;
      expect(capture, isNotNull);
      expect(capture!.hops, hasLength(3));
    });
  });

  group('what it tolerates', () {
    test('skips an unreadable hop and says so, keeping the rest', () {
      final parsed = SeedCaptureFormat.parse(
        _capture.replaceFirst('Hop: 40101499', 'Hop: ZZZZZZZZ'),
      );
      expect(parsed.capture!.hops, [0x29389EF7, 0xA1F9C88F]);
      expect(parsed.notes.damaged, isTrue);
      expect(parsed.notes.reasons.first, 'unreadable hop of length 8');
    });

    test('a damaged file that lost no hop is damaged all the same', () {
      // The two cases there are no numbers for: a line that is none, and more
      // hops than the file says it has.
      for (final text in [
        '${_capture}29389EF\n',
        '${_capture}Hop: 29389EF7\n',
      ]) {
        final notes = SeedCaptureFormat.parse(text).notes;
        expect(notes.refusal, isNull);
        expect(notes.damaged, isTrue);
        expect(notes.hopsMissing, isFalse);
      }
    });

    test('drops a hop that repeats the one before it', () {
      // The engine refuses a step of zero, so the whole-capture sweep is lost
      // in every case - and the answer with it whenever neither side of the
      // repeat keeps enough hops for a window, which is this four-hop fixture
      // with the repeat in the middle.
      final parsed = SeedCaptureFormat.parse(
        _capture
            .replaceFirst('Hops: 3', 'Hops: 4')
            .replaceFirst('Hop: 40101499', 'Hop: 40101499\nHop: 40101499'),
      );
      expect(parsed.capture!.hops, [0x29389EF7, 0x40101499, 0xA1F9C88F]);
      expect(parsed.notes.repeatedHops, 1);
      // Not a fault, and it did not become one through the count: four lines
      // are listed and four were read.
      expect(parsed.notes.damaged, isFalse);
      expect(parsed.notes.hopsMissing, isFalse);
    });

    test('a capture of nothing but one press repeated is refused', () {
      // The only case where the drop changes the shape of the return rather
      // than the hops: two lines in, one hop left, which is below the engine's
      // minimum. Not damage: every line is there and reads.
      final notes = _expectRefused(
        '''
${_header}Manufacturer: Genius
Fix: A0DC9330
Hops: 2
Hop: 29389EF7
Hop: 29389EF7
''',
        SeedRefusal.tooFewHops,
        contains('only 1 hop(s)'),
      );
      expect((notes.hops, notes.repeatedHops), (1, 1));
    });

    test('keeps a hop that repeats one further back', () {
      // Not a repeated write but a direction break: counters that go up and
      // come back down. The engine has to see it and refuse - the probe pins
      // that case - so the parser must not quietly make the capture look
      // solvable.
      final parsed = SeedCaptureFormat.parse(
        _capture
            .replaceFirst('Hops: 3', 'Hops: 4')
            .replaceFirst('Hop: A1F9C88F', 'Hop: A1F9C88F\nHop: 29389EF7'),
      );
      expect(parsed.capture!.hops, [
        0x29389EF7,
        0x40101499,
        0xA1F9C88F,
        0x29389EF7,
      ]);
      _expectNothingSaid(parsed.notes);
    });

    test('says so when the declared count and the hops disagree', () {
      // A truncated write. Worth reporting because the hops that survived can
      // be left with a gap wider than the engine tolerates, and the search
      // would then find nothing for a reason that is not about the remote.
      final parsed = SeedCaptureFormat.parse(
        _capture.replaceFirst('Hops: 3', 'Hops: 9'),
      );
      expect(parsed.capture, isNotNull);
      expect(parsed.notes.hopsMissing, isTrue);
      expect((parsed.notes.listedHops, parsed.notes.readHops), (9, 3));
      expect(parsed.notes.reasons, ['file says 9 hop lines, read 3']);
    });

    test('ignores comments, blank lines and unknown fields', () {
      final parsed = SeedCaptureFormat.parse(
        '$_capture\n\n# a comment\nSomethingNew: 42\n',
      );
      expect(parsed.capture, isNotNull);
      _expectNothingSaid(parsed.notes);
    });

    test('works without the optional fields', () {
      final parsed = SeedCaptureFormat.parse('''
Filetype: Flipper SubGhz Seed Capture
Version: 1
Manufacturer: Erreka
Fix: 20345678
Hop: BA072EA1
Hop: 6BD12D54
''');
      final capture = parsed.capture!;
      expect(capture.manufacturer, SeedManufacturer.erreka);
      expect(capture.frequencyHz, isNull);
      // A file that does not say how many hops it has is not missing any.
      _expectNothingSaid(parsed.notes);
    });

    test('accepts a manufacturer however it is spaced or cased', () {
      for (final spelling in ['FAAC SLH', 'faac_slh', 'FaacSlh']) {
        final parsed = SeedCaptureFormat.parse('''
Filetype: Flipper SubGhz Seed Capture
Version: 1
Manufacturer: $spelling
Fix: 12345674
Hop: D6661744
Hop: 674875BE
''');
        expect(parsed.capture, isNotNull, reason: '"$spelling" should resolve');
        expect(parsed.capture!.manufacturer, SeedManufacturer.faacSlh);
      }
    });
  });

  group('a capture longer than the engine takes', () {
    test("is kept whole; the limit is the search's, not the file's", () {
      // More presses is a *better* capture. Trimming here would throw away
      // hops a shorter window could have used to step over a gap, so the
      // engine's limit is applied where the windows are built instead - the
      // parser's job is to say what the file contains.
      final hops = [
        for (var i = 0; i < SeedCapture.maxHops + 3; i++)
          'Hop: ${(0x10000000 + i).toRadixString(16).toUpperCase()}',
      ].join('\n');
      final parsed = SeedCaptureFormat.parse('''
Filetype: Flipper SubGhz Seed Capture
Version: 1
Manufacturer: Genius
Fix: A0DC9330
$hops
''');
      expect(parsed.capture!.hops, hasLength(SeedCapture.maxHops + 3));
      _expectNothingSaid(parsed.notes);
    });
  });

  group('what it refuses', () {
    test('a file with no fixed code', () {
      _expectRefused(
        '${_header}Hop: 29389EF7\nHop: 40101499\n',
        SeedRefusal.damaged,
        'no usable Fix',
      );
    });

    test('a manufacturer this build has no key for', () {
      // Named rather than guessed: picking a mode would not fail, it would
      // sweep the whole space and report that no seed exists - the one answer
      // a user must not be given wrongly.
      final notes = _expectRefused(
        _capture.replaceFirst('Manufacturer: Genius', 'Manufacturer: Nice'),
        SeedRefusal.unknownRemote,
        'unknown Manufacturer "Nice"',
      );
      expect(notes.remote, 'Nice');
    });

    test('hops that were lost, which is not a remote pressed once', () {
      _expectRefused(
        _capture.replaceFirst('Hop: 40101499\nHop: A1F9C88F\n', 'Hop: 401\n'),
        SeedRefusal.damaged,
        contains('only 1 hop(s)'),
      );
    });

    test('an empty file, which the capture app leaves on a full card', () {
      _expectRefused('', SeedRefusal.damaged, contains('not a seed capture'));
    });

    test('a file that names no manufacturer, which is not an unknown one', () {
      for (final line in ['', 'Manufacturer:\n']) {
        _expectRefused(
          _capture.replaceFirst('Manufacturer: Genius\n', line),
          SeedRefusal.damaged,
          'unknown Manufacturer ""',
        );
      }
    });

    test('a single hop, which cannot be checked against anything', () {
      _expectRefused(
        '''
Filetype: Flipper SubGhz Seed Capture
Version: 1
Manufacturer: Genius
Fix: A0DC9330
Hop: 29389EF7
''',
        SeedRefusal.tooFewHops,
        contains('at least 2'),
      );
    });

    test('a file with no Filetype header at all', () {
      // Checked only when present before, so a headerless file was accepted
      // and attacked.
      _expectRefused(
        _capture.replaceFirst('Filetype: Flipper SubGhz Seed Capture\n', ''),
        SeedRefusal.notACapture,
        contains('not a seed capture'),
      );
    });

    test('a version this build does not read', () {
      // The capture app's own statement that the layout moved. Ignoring it is
      // how a v2 file parses cleanly under v1 rules and comes back "no seed
      // matched", sending the user to re-record a remote that was fine.
      _expectRefused(
        _capture.replaceFirst('Version: 1', 'Version: 2'),
        SeedRefusal.newerFile,
        contains('version 2'),
      );
    });

    test('a version that says nothing, which is not a newer one', () {
      // An update of the app would not read it either.
      for (final version in ['Version: 1x\n', 'Version: 0\n', '']) {
        _expectRefused(
          _capture.replaceFirst('Version: 1\n', version),
          SeedRefusal.damaged,
          contains('this build reads version 1'),
        );
      }
    });

    test('a protocol that disagrees with the manufacturer', () {
      // The file says both, and this build knows the pairing - a disagreement
      // is the strongest signal available that the format changed.
      final notes = _expectRefused(
        _capture.replaceFirst('Protocol: Faac SLH', 'Protocol: KeeLoq'),
        SeedRefusal.unknownRemote,
        contains('Protocol "KeeLoq" for Genius'),
      );
      expect(notes.remote, 'Genius, KeeLoq');
    });

    test('a truncated hex word, which is not a short number', () {
      // `Hop: 2938` would parse as 0x00002938, join the capture and poison it,
      // and the declared-count check cannot see it because the line is there.
      final parsed = SeedCaptureFormat.parse(
        _capture.replaceFirst('Hop: 40101499', 'Hop: 4010'),
      );
      expect(parsed.capture!.hops, [0x29389EF7, 0xA1F9C88F]);
      // The other half of what the hop-line counter means: a line that did not
      // parse is not a hop line read, so this *is* the truncated write the
      // declared count exists to catch - where a dropped duplicate is not.
      expect(parsed.notes.hopsMissing, isTrue);
      expect((parsed.notes.listedHops, parsed.notes.readHops), (3, 2));
      expect(parsed.notes.reasons, [
        'unreadable hop of length 4',
        'file says 3 hop lines, read 2',
      ]);
    });

    test('some other Flipper file that happens to be here', () {
      _expectRefused(
        '''
Filetype: Flipper SubGhz Key File
Version: 1
Protocol: Faac SLH
''',
        SeedRefusal.notACapture,
        contains('not a seed capture'),
      );
    });

    test('two different fixed codes in one file', () {
      // Two remotes in range, or a file appended to. Keeping the first and
      // merging both sets of hops produces a capture whose hops are not all
      // from one remote, which sweeps the whole space and ends on "nothing
      // matched" - the one answer this feature must not give wrongly.
      //
      // The reason is what is sent, and it carries neither code.
      _expectRefused(
        '$_capture\nFix: 11111111\n',
        SeedRefusal.twoRemotes,
        'Fix given twice',
      );
    });

    test('a file with carriage returns for line ends still reads', () {
      // Split on `\n` alone it was one line, and the refusal quoted all of it
      // as the file type - into the log as well.
      final parsed = SeedCaptureFormat.parse(_capture.replaceAll('\n', '\r'));
      expect(parsed.capture, isNotNull);
      _expectNothingSaid(parsed.notes);
    });

    test('a file whose lines ran together says so without its contents', () {
      // No line break at all: everything after the first colon is the file
      // type, hops included.
      for (final text in [
        _capture.replaceAll('\n', ' '),
        _capture.replaceFirst('Version: 1\n', 'Version: 1 '),
        _capture.replaceFirst(
          'Manufacturer: Genius\n',
          'Manufacturer: Genius ',
        ),
        '${_header}Fix: A0DC9330\nManufacturer: Genius Hop: 29389EF7 Hop: '
            '40101499\n',
        '${_header}Fix: A0DC9330\nManufacturer: Genius\nProtocol: Faac SLH '
            'Hop: 29389EF7 Hop: 40101499\n',
      ]) {
        final notes = _expectRefused(
          text,
          SeedRefusal.damaged,
          isNot(matches(RegExp('[0-9A-F]{8}'))),
        );
        expect(notes.reasons, hasLength(1));
      }
    });

    test('a frequency that is not one', () {
      // int.tryParse alone takes `0` and `-1`, and a .sub written with either
      // transmits into the void - which is the whole reason the field is held
      // as nullable rather than defaulted.
      for (final bad in ['0', '-1', '12', 'nonsense', '']) {
        final parsed = SeedCaptureFormat.parse(
          _capture.replaceFirst('Frequency: 868350000', 'Frequency: $bad'),
        );
        // Both halves, and not through `?.`: with the null-aware operator this
        // passed whenever the whole file was refused, which is a different
        // behaviour under the same assertion - and this group is called "what
        // it refuses", so it would have read as covering it.
        expect(
          parsed.capture,
          isNotNull,
          reason: '"$bad" should not refuse the file',
        );
        expect(
          parsed.capture!.frequencyHz,
          isNull,
          reason: '"$bad" is not a frequency',
        );
      }
    });
  });
}
