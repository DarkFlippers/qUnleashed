// A toolchain that is deployed and still fails without a word is an issue.
//
// Every other local fault is something missing the user can put back - an SDK
// not downloaded, a toolchain binary gone - and stays a log. This one is ours:
// a PATH that left Windows' `cc1.exe` without its DLL failed every local build
// started from the Start menu, and it reached Sentry only as error *logs*,
// which nothing alerts on. ADR 0013 §2.
import 'package:dartufbt/dartufbt.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/services/assembler/build_service.dart';
import 'package:qunleashed/services/assembler/controller.dart';
import 'package:qunleashed/services/guarded.dart';

import 'quiet_log.dart';

void main() {
  test('only a silent toolchain is raised, and once a run', () {
    final raised = <(String, Object)>[];
    guardedFailureSink = (what, verb, error, stack) =>
        raised.add((what, error));
    addTearDown(() => guardedFailureSink = null);
    final controller = AssemblerController.instance;

    quietly(() {
      controller.markLocalFault(
        const FapEnvironmentException('Toolchain binary not found: gcc'),
        StackTrace.empty,
      );
      controller.markLocalFault(
        const AssemblerNotReadyException('SDK is not installed'),
        StackTrace.empty,
      );
    });
    expect(raised, isEmpty, reason: 'something missing is not a fault of ours');

    const silent = FapToolchainException(
      'arm-none-eabi-gcc.exe failed with exit code 1',
      diagnostics: 'it wrote nothing to stdout or stderr',
    );
    quietly(() => controller.markLocalFault(silent, StackTrace.empty));
    expect(raised, hasLength(1));
    expect(raised.single.$1, '[Assembler] the local toolchain');
    expect(
      raised.single.$2,
      same(silent),
      reason: 'the exception itself, which the issue groups on by type',
    );

    // Every Flibler build after the first fails the same way, and one issue
    // a run says all of it.
    quietly(() => controller.markLocalFault(silent, StackTrace.empty));
    expect(raised, hasLength(1));
  });
}
