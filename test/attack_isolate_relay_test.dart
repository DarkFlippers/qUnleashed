// A line an attack isolate keeps reaches the main isolate's sink once, as the
// isolate wrote it. #580: the relay passed the body, already prefixed, back
// through `LogService.caught`, and Sentry kept `[caught] [caught] ...`.
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/services/logging.dart';
import 'package:qunleashed/services/native.dart';

import 'kept_lines.dart';

/// Runs in the spawned isolate: logs one line at the level [level] names.
///
/// Top-level, because `Isolate.run` sends the body it is given and a closure
/// over test state would not be sendable.
int _logOnce(int level) {
  const msg = '[Relay test] written in the isolate';
  switch (KeptLevel.values[level]) {
    case KeptLevel.error:
      LogService.error(msg);
    case KeptLevel.warning:
      LogService.warn(msg);
    case KeptLevel.caught:
      LogService.caught(msg);
  }
  return level;
}

void main() {
  setUp(recordKeptLines);

  for (final (level, prefix) in [
    (KeptLevel.error, '[error]'),
    (KeptLevel.warning, '[warning]'),
    (KeptLevel.caught, '[caught]'),
  ]) {
    test('a ${level.name} line keeps one prefix and its level', () async {
      final result = await spawnAttackIsolate(_logOnce, level.index);

      expect(result, level.index);
      expect(keptLines, ['$prefix [Relay test] written in the isolate']);
      expect(keptLevels, [level]);
    });
  }
}
