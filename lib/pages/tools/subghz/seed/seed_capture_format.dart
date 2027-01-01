import 'dart:convert' show LineSplitter;

import 'seed_models.dart';

/// Where the Flipper-side capture app writes its files.
///
/// It creates the folder itself, so a device that has never run the app has no
/// such directory - which the browse step has to read as "nothing captured
/// yet" rather than as an error.
const seedCaptureDir = '/ext/apps_data/subghz_seed_captures';

/// The extension those files carry. Deliberately not `.sub`: the file is a fix
/// and a set of hops, not a playable signal, and the capture app's own header
/// comment says so.
const seedCaptureExtension = '.txt';

/// Why a capture file cannot be used at all.
enum SeedRefusal {
  /// Another kind of file.
  notACapture,

  /// Written in a layout made after this build.
  newerFile,

  /// A manufacturer this build has no key for, or one it knows with a protocol
  /// it does not.
  unknownRemote,

  /// Two fixed codes in one file.
  twoRemotes,

  /// Fewer than [SeedCapture.minHops].
  tooFewHops,

  /// A capture that lost something no search can do without.
  damaged,
}

/// What there is to say about a capture file besides what it holds.
///
/// [damaged] and [repeatedHops] are apart because they are not the same news.
/// Damage can leave the hops with a gap too wide for the engine, which
/// [SeedCapture.maxCounterGap] explains, and the search then finds nothing for
/// a reason that is not the remote. A hop left out for repeating the one before
/// it is no fault: the capture is better off without it, and it is counted
/// because the hop count on screen would otherwise disagree with the file for
/// no visible reason. #293
class SeedCaptureNotes {
  const SeedCaptureNotes({
    this.refusal,
    this.remote,
    this.listedHops,
    this.hops = 0,
    this.repeatedHops = 0,
    this.reasons = const [],
  });

  /// Why there is no capture, or null when there is one.
  final SeedRefusal? refusal;

  /// What the file calls the remote, for a [SeedRefusal.unknownRemote].
  final String? remote;

  /// The number of hops the file says it has, if that could be read. Always null
  /// with a [refusal].
  final int? listedHops;

  /// The hops that were kept.
  final int hops;

  /// The hops left out for repeating the one before them.
  final int repeatedHops;

  /// What is wrong with the file, for the log, which is sent.
  ///
  /// A line that would not read and a field given twice are named without their
  /// values: the user is told that captures are never sent, and a line of one
  /// is a piece of one. The file type, version, manufacturer and protocol are
  /// quoted, because they say what kind of file it is - up to a colon, because
  /// a file whose line breaks were lost has the whole capture behind its first
  /// key.
  final List<String> reasons;

  bool get damaged => reasons.isNotEmpty;

  /// The hop lines that could be read.
  int get readHops => hops + repeatedHops;

  /// Whether the file lists hops that could not be read. The one kind of damage
  /// there are numbers for.
  bool get hopsMissing => (listedHops ?? 0) > readHops;
}

/// A parsed capture, and what there is to say about its file.
typedef SeedCaptureParse = ({SeedCapture? capture, SeedCaptureNotes notes});

/// Reads the capture files the `seed_capturer` app writes.
///
/// The format is Flipper's own key-value one: a `Filetype` header, then
/// `Key: value` lines, with `#` comments and repeated `Hop:` entries.
///
///     Filetype: Flipper SubGhz Seed Capture
///     Version: 1
///     Received: 2026-10-06 21:14:33
///     Manufacturer: Genius
///     Protocol: Faac SLH
///     Frequency: 868350000
///     Preset: FuriHalSubGhzPresetOok650Async
///     Fix: A0DC9330
///     Hops: 3
///     Hop: 29389EF7
///     Hop: 40101499
///     Hop: A1F9C88F
///
/// Tolerant by the same rule as the `.nested.log` parser: a line that does not
/// make sense is skipped and reported, rather than failing the whole file. The
/// file comes off a removable card written by a separate application, and one
/// bad line should not cost the user the other nine hops.
///
/// Two fields are not tolerated, because without either there is nothing to
/// attack: the fixed code, and at least [SeedCapture.minHops] hops.
class SeedCaptureFormat {
  const SeedCaptureFormat._();

  static const _fileType = 'Flipper SubGhz Seed Capture';
  static const _fileVersion = 1;

  /// Parses [text]. Returns a null capture when the file cannot be used at all,
  /// with [SeedCaptureNotes.refusal] saying why.
  static SeedCaptureParse parse(String text) {
    final reasons = <String>[];
    final fields = <String, String>{};
    final hops = <int>[];
    var repeatedHops = 0;

    SeedCaptureParse refuse(
      SeedRefusal refusal,
      String reason, {
      String? remote,
    }) => (
      capture: null,
      notes: SeedCaptureNotes(
        refusal: refusal,
        remote: remote,
        hops: hops.length,
        repeatedHops: repeatedHops,
        reasons: List.unmodifiable([...reasons, reason]),
      ),
    );

    for (final raw in const LineSplitter().convert(text)) {
      final line = raw.trim();
      if (line.isEmpty || line.startsWith('#')) continue;

      final colon = line.indexOf(':');
      if (colon <= 0) {
        reasons.add('no key');
        continue;
      }
      final key = line.substring(0, colon).trim();
      final value = line.substring(colon + 1).trim();

      // `Hop` repeats; everything else is one value. A second `Fix` would mean
      // two remotes in one file, which is a file worth refusing rather than
      // silently attacking the first.
      if (key == 'Hop') {
        final hop = _hex(value);
        if (hop == null) {
          reasons.add('unreadable hop of length ${value.length}');
          continue;
        }
        if (hops.isNotEmpty && hops.last == hop) {
          // The engine refuses a step of zero: the same frame twice is a break
          // in the counter march, not a small one. The probe's `the same hop
          // twice` vector pins that refusal, and says there what produces it -
          // a capture app that wrote one press twice.
          //
          // So a capture that keeps the repeat cannot solve as a whole, which
          // costs the first sweep in every case. It costs the *answer* when
          // neither side of the repeat keeps [seedHopsConfident] hops, because
          // then no window the ladder offers avoids it: a three-hop capture, or
          // a four-hop one with the repeat in the middle. The user then sees
          // "no seed matched" and a hint that sends them to record the same
          // file again.
          //
          // Dropping it changes nothing else: an adjacent pair is one press
          // retransmitted, so no step between distinct hops moves. Only the
          // adjacent case, deliberately - a hop repeating one further back is a
          // direction break the engine has to see. #289
          repeatedHops++;
          continue;
        }
        hops.add(hop);
        continue;
      }
      if (fields.containsKey(key) && fields[key] != value) {
        // A second Fix is two remotes in one file. Keeping the first and
        // merging both sets of hops produces a capture whose hops are not all
        // from one remote, which sweeps the whole space and ends on "nothing
        // matched" - the one answer this feature is careful not to give
        // wrongly. Refused rather than attacked.
        final reason = '$key given twice';
        if (key == 'Fix') return refuse(SeedRefusal.twoRemotes, reason);
        reasons.add(reason);
        continue;
      }
      fields[key] = value;
    }

    // Required, not merely checked when present: a file with no header at all
    // was being accepted and attacked.
    final fileType = fields['Filetype'] ?? '';
    if (fileType != _fileType) {
      // Two that are the capture app's own: an empty file, which is what it
      // leaves on a full card, and one that lost its line breaks.
      final own = text.trim().isEmpty || fileType.startsWith(_fileType);
      return refuse(
        own ? SeedRefusal.damaged : SeedRefusal.notACapture,
        'not a seed capture: Filetype "${_header(fileType)}"',
      );
    }

    // The version is the capture app's own statement that the layout changed.
    // Ignoring it is how a v2 file - a renamed field, a different byte order, a
    // button split out of the fix - parses cleanly under v1 rules, sweeps the
    // whole space and comes back "no seed matched this capture", sending the
    // user to re-record a remote that was never the problem.
    final version = int.tryParse(fields['Version'] ?? '');
    if (version != _fileVersion) {
      return refuse(
        (version ?? 0) > _fileVersion
            ? SeedRefusal.newerFile
            : SeedRefusal.damaged,
        'capture is version ${_header(fields['Version'] ?? '?')}, '
        'this build reads version $_fileVersion',
      );
    }

    final fix = _hex(fields['Fix']);
    if (fix == null) return refuse(SeedRefusal.damaged, 'no usable Fix');

    final named = fields['Manufacturer'] ?? '';
    final manufacturer = SeedManufacturer.fromLabel(named);
    if (manufacturer == null) {
      // Named rather than guessed. The mode decides which manufacture key the
      // search uses, so picking one would not fail - it would sweep the whole
      // space and report that no seed exists, which is the one answer a user
      // must not be given wrongly.
      return refuse(
        _unknownOrDamaged(named),
        'unknown Manufacturer "${_header(named)}"',
        remote: named,
      );
    }

    final protocol = fields['Protocol'];
    if (protocol != null && protocol != manufacturer.protocol.inFile) {
      return refuse(
        _unknownOrDamaged(protocol),
        'file says Protocol "${_header(protocol)}" for '
        '${manufacturer.label}, which this build pairs with '
        '"${manufacturer.protocol.inFile}"',
        remote: '${manufacturer.label}, $protocol',
      );
    }

    // The declared count is a cross-check, not the source of truth: the `Hop`
    // lines are. It counts lines that parsed rather than hops kept, so a file
    // with a repeated press is not also reported as a truncated write. A line
    // that did *not* parse is not counted: calling it present would hide a
    // truncated final hop, which is what `_hex` refuses short words for.
    final listed = int.tryParse(fields['Hops'] ?? '');
    final read = hops.length + repeatedHops;
    if (listed != null && listed != read) {
      reasons.add('file says $listed hop lines, read $read');
    }

    if (hops.length < SeedCapture.minHops) {
      // Few because they were lost is not few because the button was pressed
      // once.
      return refuse(
        reasons.isEmpty ? SeedRefusal.tooFewHops : SeedRefusal.damaged,
        'only ${hops.length} hop(s); at least '
        '${SeedCapture.minHops} are needed',
      );
    }

    return (
      capture: SeedCapture(
        fix: fix,
        hops: List.unmodifiable(hops),
        manufacturer: manufacturer,
        frequencyHz: _frequency(fields['Frequency']),
        preset: fields['Preset'],
      ),
      notes: SeedCaptureNotes(
        listedHops: listed,
        hops: hops.length,
        repeatedHops: repeatedHops,
        reasons: List.unmodifiable(reasons),
      ),
    );
  }

  /// What a [value] this build does not know says about the file. None at all,
  /// or one with the next line behind it, is not the name of something new.
  static SeedRefusal _unknownOrDamaged(String value) =>
      value.isEmpty || value.contains(':')
      ? SeedRefusal.damaged
      : SeedRefusal.unknownRemote;

  /// A header [value] as a reason quotes it.
  static String _header(String value) => value.split(':').first;

  /// A 32-bit hex word, with or without `0x`.
  ///
  /// Exactly eight digits, because that is what the capture app writes
  /// (`%08lX`) and because a shorter one is a truncated write rather than a
  /// small number: `Hop: 2938` would otherwise parse as `0x00002938`, join the
  /// capture, and poison it - and the declared-count cross-check cannot see it,
  /// since the line is present.
  ///
  /// `int.tryParse` on its own would also accept a leading sign and values too
  /// wide to be a frame half, so the shape is checked first either way.
  static int? _hex(String? value) {
    if (value == null) return null;
    final text = value.trim().replaceFirst(RegExp('^0[xX]'), '');
    if (!RegExp(r'^[0-9A-Fa-f]{8}$').hasMatch(text)) return null;
    return int.parse(text, radix: 16);
  }

  /// Hertz, or null for anything that is not a usable frequency.
  ///
  /// `int.tryParse` alone accepts `0` and `-1`, and a `.sub` written with
  /// either transmits into the void - which is the whole reason this field is
  /// held as nullable rather than defaulted. The range is deliberately loose:
  /// the point is to reject a truncated or corrupt line, not to police which
  /// bands the radio supports.
  static int? _frequency(String? value) {
    final parsed = int.tryParse(value?.trim() ?? '');
    if (parsed == null || parsed < 1000000 || parsed > 2000000000) return null;
    return parsed;
  }
}
