// The check that a loaded library was built from the structs Dart mirrors.
//
// No engine is built here, so the "sizes" are two functions every platform's
// process already has, which take nothing and return 32 bits.
import 'dart:ffi';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/services/native.dart';

void main() {
  final library = DynamicLibrary.process();
  final (first, second) = Platform.isWindows
      ? ('GetCurrentProcessId', 'GetCurrentThreadId')
      : ('getpid', 'getuid');
  int answer(String symbol) =>
      library.lookupFunction<Uint32 Function(), int Function()>(symbol)();

  test('a library that reports the sizes Dart has is used', () {
    expect(
      () => requireNativeSizes(library, {
        first: answer(first),
        second: answer(second),
      }),
      returnsNormally,
    );
  });

  test('one wrong size is refused, beside a right one, and named', () {
    final wrong = answer(second) + 1;

    expect(
      () => requireNativeSizes(library, {first: answer(first), second: wrong}),
      throwsA(
        isA<NativeEngineUnavailable>().having(
          (e) => '${e.cause}',
          'cause',
          allOf(
            contains(second),
            contains('${answer(second)}'),
            contains('$wrong'),
            isNot(contains(first)),
          ),
        ),
      ),
    );
  });

  test('one that is too old to report a size is refused the same way', () {
    expect(
      () => requireNativeSizes(library, {'qunleashed_no_such_size': 4}),
      throwsA(isA<NativeEngineUnavailable>()),
    );
  });
}
