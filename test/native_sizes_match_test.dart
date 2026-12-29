// The check that a loaded library was built from the structs Dart mirrors.
//
// No engine is built here, so the "size" is this process's id: a function that
// takes nothing and returns 32 bits, in a library every platform has loaded.
import 'dart:ffi';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/services/logging.dart';
import 'package:qunleashed/services/native.dart';

void main() {
  final library = DynamicLibrary.process();
  final symbol = Platform.isWindows ? 'GetCurrentProcessId' : 'getpid';

  final kept = <(KeptLevel, String)>[];
  setUp(() {
    kept.clear();
    LogService.keptSink = (level, line) => kept.add((level, line));
  });
  tearDown(() => LogService.keptSink = null);

  test('a library that reports the size Dart has is used', () {
    expect(nativeSizesMatch(library, 'Test', {symbol: pid}), isTrue);
    expect(kept, isEmpty);
  });

  test('one that reports another size is refused, and both are logged', () {
    expect(nativeSizesMatch(library, 'Test', {symbol: pid + 1}), isFalse);
    expect(kept.single.$1, KeptLevel.error);
    expect(kept.single.$2, allOf(contains('$pid'), contains('${pid + 1}')));
  });

  test('one that is too old to report a size is a missing component', () {
    expect(
      () => nativeSizesMatch(library, 'Test', {'qunleashed_no_such_size': 4}),
      throwsA(isA<NativeEngineUnavailable>()),
    );
  });
}
