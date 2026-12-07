import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/tools/remote/logs/log_buffer.dart';
import 'package:qunleashed/pages/tools/remote/logs/page.dart';

/// One log line as the firmware formats it: coloured header, message, `\r\n`.
String _logLine(String level, String tag, String message, {int tick = 1234}) {
  const colours = {'E': '31', 'W': '33', 'I': '32', 'D': '34', 'T': '35'};
  return '$tick \x1b[0;${colours[level]}m[$level][$tag] \x1b[0m$message\r\n';
}

/// The CLI's answer to `log info`, up to and including the banner.
const String _banner =
    '>: log info\r\n'
    'Current log level: info\r\n'
    'Use <log ?> to list available log levels\r\n'
    'Press CTRL+C to stop...\r\n';

/// A buffer past the banner of a `log info` it was started for.
DeviceLogBuffer _running({int maxLines = 20000}) =>
    DeviceLogBuffer(maxLines: maxLines)
      ..start()
      ..add(_banner);

List<String> _texts(DeviceLogBuffer buffer) => [
  for (final line in buffer.lines) line.text,
];

void main() {
  group('DeviceLogBuffer', () {
    test('shows nothing before a stream is started', () {
      final buffer = DeviceLogBuffer();
      expect(buffer.add(_logLine('E', 'Nfc', 'early')), isFalse);
      expect(buffer.isEmpty, isTrue);
    });

    test('hides the prompt, the echo and the banner, and keeps the log', () {
      final buffer = _running();
      buffer.add(_logLine('I', 'MfClassicPoller', 'Key A found'));

      expect(_texts(buffer), ['1234 [I][MfClassicPoller] Key A found']);
      expect(buffer.lines.single.kind, DeviceLogLineKind.info);
    });

    test('joins a line the stream delivers in pieces', () {
      final buffer = _running();
      final whole = _logLine('E', 'ISO14443_3A', 'Sel request failed: 3');
      for (var i = 0; i < whole.length; i += 5) {
        buffer.add(whole.substring(i, (i + 5).clamp(0, whole.length)));
      }

      expect(_texts(buffer), ['1234 [E][ISO14443_3A] Sel request failed: 3']);
      expect(buffer.lines.single.kind, DeviceLogLineKind.error);
    });

    test('a piece without a line break waits for the rest', () {
      final buffer = _running();
      expect(buffer.add('1234 \x1b[0;33m[W][Tag] \x1b[0mhalf'), isFalse);
      expect(buffer.isEmpty, isTrue);
      expect(buffer.add(' and the rest\r\n'), isTrue);
      expect(_texts(buffer), ['1234 [W][Tag] half and the rest']);
    });

    test('names each level by its letter', () {
      final buffer = _running();
      for (final level in ['E', 'W', 'I', 'D', 'T']) {
        buffer.add(_logLine(level, 'Tag', 'm'));
      }
      buffer.add('a raw print\r\n');

      expect(
        [for (final l in buffer.lines) l.kind],
        [
          DeviceLogLineKind.error,
          DeviceLogLineKind.warning,
          DeviceLogLineKind.info,
          DeviceLogLineKind.verbose,
          DeviceLogLineKind.verbose,
          DeviceLogLineKind.plain,
        ],
      );
    });

    test('keeps a log line that arrives inside the banner', () {
      // The firmware installs its handler between the first banner line and
      // the last, so a line can land in the middle of it.
      final buffer = DeviceLogBuffer()..start();
      buffer.add('>: log info\r\nCurrent log level: info\r\n');
      buffer.add(_logLine('W', 'Tag', 'in between'));
      buffer.add('Use <log ?> to list available log levels\r\n');
      buffer.add('Press CTRL+C to stop...\r\n');

      expect(_texts(buffer), ['1234 [W][Tag] in between']);
    });

    test('without a banner, log lines still show and raw prints do not', () {
      final buffer = DeviceLogBuffer()..start();
      buffer.add('>: log info\r\n');
      buffer.add('a raw print\r\n');
      buffer.add(_logLine('I', 'Tag', 'still shown'));

      expect(_texts(buffer), ['1234 [I][Tag] still shown']);
    });

    test('after the banner, raw prints are part of the log', () {
      final buffer = _running();
      buffer.add('00 11 22 33\r\n');

      expect(_texts(buffer), ['00 11 22 33']);
      expect(buffer.lines.single.kind, DeviceLogLineKind.plain);
    });

    test('stop drops the prompt and any line still in flight', () {
      final buffer = _running();
      buffer.add(_logLine('I', 'Tag', 'kept'));
      buffer.add('1234 \x1b[0;32m[I][Tag] \x1b[0mcut');
      buffer.stop();
      buffer.add(' short\r\n');
      buffer.add(_logLine('I', 'Tag', 'late'));
      buffer.add('\r\n>: ');

      expect(_texts(buffer), ['1234 [I][Tag] kept']);
    });

    test('a restart hides the next banner again', () {
      final buffer = _running();
      buffer.add(_logLine('I', 'Tag', 'first'));
      buffer.stop();
      buffer.add('^C\r\n>: ');
      buffer.start();
      buffer.add(_banner.replaceAll('info', 'warn'));
      buffer.add(_logLine('W', 'Tag', 'second'));

      expect(_texts(buffer), ['1234 [I][Tag] first', '1234 [W][Tag] second']);
    });

    test('finds the banner when it lands inside a log line', () {
      // Header and message are separate writes, and the banner is not under
      // the log's lock, so it can fall between them.
      final buffer = DeviceLogBuffer()..start();
      buffer.add('>: log info\r\n');
      buffer.add('1234 \x1b[0;32m[I][Tag] \x1b[0m');
      buffer.add('Press CTRL+C to stop...\r\n');
      buffer.add('the message\r\n');

      expect(_texts(buffer), ['the message']);
      expect(buffer.waitingForStart, isFalse);
    });

    test('waits for a start until the banner or a log line answers it', () {
      final buffer = DeviceLogBuffer();
      expect(buffer.waitingForStart, isFalse);

      buffer.start();
      buffer.add('>: log info\r\nCurrent log level: info\r\n');
      expect(buffer.waitingForStart, isTrue, reason: 'only plain lines yet');

      buffer.add(_logLine('W', 'Tag', 'running'));
      expect(buffer.waitingForStart, isFalse);

      buffer.start();
      expect(buffer.waitingForStart, isTrue, reason: 'a restart asks again');
      buffer.add(_banner);
      expect(buffer.waitingForStart, isFalse);

      buffer.stop();
      expect(buffer.waitingForStart, isFalse);
    });

    test('strips control characters but keeps a tab', () {
      final buffer = _running();
      buffer.add('col1\tcol2\x07\x1b[2J\r\n');

      expect(_texts(buffer), ['col1\tcol2']);
    });

    test('a notice is shown whatever the stream is doing', () {
      final buffer = DeviceLogBuffer()..notice('[disconnected]');
      expect(buffer.lines.single.kind, DeviceLogLineKind.notice);
      expect(_texts(buffer), ['[disconnected]']);
    });

    test('export is every line, one per line', () {
      final buffer = DeviceLogBuffer()..start();
      expect(buffer.export(), '');
      buffer.add(_banner);
      buffer.add(_logLine('E', 'A', 'one'));
      buffer.notice('[disconnected]');

      expect(buffer.export(), '1234 [E][A] one\n[disconnected]\n');
    });

    test('clear empties the list and leaves the stream running', () {
      final buffer = _running();
      buffer.add(_logLine('I', 'Tag', 'before'));
      buffer.clear();
      buffer.add(_logLine('I', 'Tag', 'after'));

      expect(_texts(buffer), ['1234 [I][Tag] after']);
    });

    test('drops the oldest lines past the cap', () {
      final buffer = _running(maxLines: 3);
      for (var i = 0; i < 5; i++) {
        buffer.add(_logLine('I', 'Tag', 'line $i', tick: i));
      }

      expect(_texts(buffer), [
        '2 [I][Tag] line 2',
        '3 [I][Tag] line 3',
        '4 [I][Tag] line 4',
      ]);
    });
  });

  test('the level arguments are the ones the firmware accepts', () {
    expect(
      [for (final l in DeviceLogLevel.values) l.argument],
      ['error', 'warn', 'info'],
    );
  });

  test('a saved log is named after the local time of the save', () {
    expect(
      logFileName(DateTime(2026, 12, 7, 9, 5, 3)),
      'flipper-log-20261207-090503.txt',
    );
  });
}
