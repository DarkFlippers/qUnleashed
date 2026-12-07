import 'dart:collection';

/// The levels the page offers, each the argument `log` takes on the device.
///
/// Debug and trace are left out on purpose: the firmware's own help warns they
/// may slow the device, and a bug report needs no more than info.
enum DeviceLogLevel {
  error('error'),
  warning('warn'),
  info('info');

  const DeviceLogLevel(this.argument);

  /// What follows `log ` on the command line. Unleashed and official firmware
  /// both accept these three.
  final String argument;
}

/// What a line is, which is what decides its colour.
enum DeviceLogLineKind {
  error,
  warning,
  info,

  /// Debug or trace, which arrives only if the device's log level is raised
  /// while the stream runs. Shown muted rather than dropped.
  verbose,

  /// Device output without a level: a raw print, or a log message that runs on
  /// over several lines.
  plain,

  /// Written by this app, not the device - a disconnect, a write that failed.
  notice,
}

class DeviceLogLine {
  const DeviceLogLine(this.text, this.kind);

  final String text;
  final DeviceLogLineKind kind;
}

/// Turns the CLI's text stream into log lines.
///
/// The stream arrives in pieces that ignore line breaks - the firmware writes a
/// log line's header, its message and its `\r\n` as three separate writes - so
/// a piece without a line break waits for the rest.
///
/// It also holds back what is not log output. Starting a stream means typing
/// `log <level>` into the CLI, and the CLI answers with an echo of the command
/// and a three-line banner; log lines can arrive from its second line on.
/// Everything plain is held back until the banner's last line,
/// `Press CTRL+C to stop...`.
/// A firmware that prints no such line still shows its log lines, since those
/// are recognised by their header, and loses only its raw prints.
class DeviceLogBuffer {
  DeviceLogBuffer({this.maxLines = 20000});

  /// Lines kept, give or take 5%; the oldest go first.
  final int maxLines;

  final List<DeviceLogLine> _lines = [];

  /// Text after the last line break, waiting for the rest of its line.
  String _pending = '';
  _Capture _capture = _Capture.off;

  /// A view, not a copy: the page reads it on every frame of a busy stream.
  List<DeviceLogLine> get lines => UnmodifiableListView(_lines);

  int get length => _lines.length;

  bool get isEmpty => _lines.isEmpty;

  /// A `log` command is out and nothing has answered it: no banner, no log
  /// line. Still true a few seconds on, the device dropped or refused it.
  bool get waitingForStart => _capture == _Capture.sent;

  /// A `log` command has been sent; what comes next is the CLI's answer to it.
  void start() {
    _pending = '';
    _capture = _Capture.sent;
  }

  /// The stream is being interrupted. The prompt that comes back, and any log
  /// line still in flight, are not shown.
  void stop() {
    _pending = '';
    _capture = _Capture.off;
  }

  /// Feeds a piece of the CLI's text stream. Answers whether a line was added.
  bool add(String text) {
    final buffered = _pending + text;
    final end = buffered.lastIndexOf('\n');
    if (end < 0) {
      _pending = buffered;
      return false;
    }
    _pending = buffered.substring(end + 1);
    if (_capture == _Capture.off) return false;

    var added = false;
    for (final raw in buffered.substring(0, end).split('\n')) {
      final line = _clean(raw);
      final kind = _kindOf(line);
      if (_capture != _Capture.on) {
        // `contains`: a log line written mid-banner can land in front of it.
        if (line.contains(_bannerEnd)) {
          _capture = _Capture.on;
          continue;
        }
        if (kind == DeviceLogLineKind.plain) continue;
        _capture = _Capture.answered;
      }
      _lines.add(DeviceLogLine(line, kind));
      added = true;
    }
    if (added) _trim();
    return added;
  }

  void notice(String text) {
    _lines.add(DeviceLogLine(text, DeviceLogLineKind.notice));
    _trim();
  }

  void clear() => _lines.clear();

  /// What a saved file holds: every line, as shown, one per line.
  String export() {
    if (_lines.isEmpty) return '';
    return '${_lines.map((l) => l.text).join('\n')}\n';
  }

  void _trim() {
    final excess = _lines.length - maxLines;
    // In batches, so a busy stream does not shift the whole list per line.
    if (excess > maxLines ~/ 20) _lines.removeRange(0, excess);
  }

  static const String _bannerEnd = 'Press CTRL+C to stop';

  /// `<tick> [E][tag] message`, once the colour codes are gone.
  static final RegExp _header = RegExp(r'^\d+ \[([EWIDT])\]\[');

  static final RegExp _escape = RegExp(r'\x1b\[[0-9;?]*[ -/]*[@-~]');

  /// Control characters other than a tab, left over once the escapes are gone.
  static final RegExp _control = RegExp(r'[\x00-\x08\x0b-\x1f\x7f]');

  static String _clean(String raw) =>
      raw.replaceAll(_escape, '').replaceAll(_control, '');

  static DeviceLogLineKind _kindOf(String line) {
    final match = _header.firstMatch(line);
    if (match == null) return DeviceLogLineKind.plain;
    return switch (match.group(1)) {
      'E' => DeviceLogLineKind.error,
      'W' => DeviceLogLineKind.warning,
      'I' => DeviceLogLineKind.info,
      _ => DeviceLogLineKind.verbose,
    };
  }
}

enum _Capture {
  off,

  /// A command is out and nothing has answered it.
  sent,

  /// A log line has arrived; the banner's last line has not.
  answered,

  /// Past the banner: everything shows.
  on,
}
