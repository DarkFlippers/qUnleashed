// The check that a loaded library was built from the structs Dart mirrors.
//
// No engine is built here, so the "sizes" are two functions every platform's
// process already has, which take nothing and return 32 bits.
import 'dart:ffi';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/services/logging.dart';
import 'package:qunleashed/services/native.dart';

void main() {
  final library = DynamicLibrary.process();
  final (first, second) = Platform.isWindows
      ? ('GetCurrentProcessId', 'GetCurrentThreadId')
      : ('getpid', 'getuid');
  int answer(String symbol) =>
      library.lookupFunction<Uint32 Function(), int Function()>(symbol)();

  final kept = <(KeptLevel, String)>[];
  setUp(() {
    kept.clear();
    LogService.keptSink = (level, line) => kept.add((level, line));
  });
  tearDown(() => LogService.keptSink = null);

  test('a library that reports the sizes Dart has is used', () {
    expect(
      nativeSizesMatch(library, 'Test', {
        first: answer(first),
        second: answer(second),
      }),
      isTrue,
    );
    expect(kept, isEmpty);
  });

  test('one wrong size is refused, beside a right one, and logged', () {
    final wrong = answer(second) + 1;

    expect(
      nativeSizesMatch(library, 'Test', {first: answer(first), second: wrong}),
      isFalse,
    );
    expect(kept.single.$1, KeptLevel.error);
    expect(
      kept.single.$2,
      allOf(
        contains(second),
        contains('${answer(second)}'),
        contains('$wrong'),
      ),
    );
    expect(kept.single.$2, isNot(contains(first)));
  });

  test('one that is too old to report a size is a missing component', () {
    expect(
      () => nativeSizesMatch(library, 'Test', {'qunleashed_no_such_size': 4}),
      throwsA(isA<NativeEngineUnavailable>()),
    );
  });
}
