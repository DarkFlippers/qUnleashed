// A toolchain that is deployed and still fails without a word is an issue.
//
// The other local faults are ones the user can usually fix - an SDK not
// downloaded, a toolchain binary gone, a tool that says one is - and stay
// logs. This one was ours: a PATH that left Windows' `cc1.exe` without its DLL
// failed a local build whenever the app's PATH held no other copy of it, and it
// reached Sentry only as error *logs*, which nothing alerts on. ADR 0013 §2.
//
// The second test checks in this order on purpose: the once-a-run latch
// lives on the singleton, so the "raises nothing" checks have to run before
// anything has spent it, or they would pass because of the latch rather than
// the type. The first test never spends it.
import 'package:dartufbt/dartufbt.dart';

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/services/assembler/build_service.dart';
import 'package:qunleashed/services/assembler/controller.dart';
import 'package:qunleashed/services/guarded.dart';
import 'package:qunleashed/services/logging.dart';

import 'kept_lines.dart';
import 'quiet_log.dart';

void main() {
  test('every local fault is kept, as an error, with what ran', () {
    recordKeptLines();
    final controller = AssemblerController.instance;

    // dartufbt throws these on unlogged, and a catalog build goes on to the
    // server: this is the one line that says why it left this computer.
    quietly(() {
      controller.markLocalFault(
        const FapEnvironmentException(
          'arm-none-eabi-gcc.exe could not start: Access is denied (error 5)',
          diagnostics:
              'would have run in: /sdk/scripts/ufbt\n'
              'arm-none-eabi-gcc -c hello.c',
        ),
        StackTrace.empty,
      );
      controller.markLocalFault(
        const FileSystemException('Disk full', '/ufbt/build'),
        StackTrace.empty,
      );
    });

    final kept = keptAbout('Local builds are unavailable');
    expect(kept, [
      allOf(contains('could not start'), contains('-c hello.c')),
      contains('Disk full'),
    ]);
    expect(kept.map(keptLevelOf), everyElement(KeptLevel.error));
  });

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
      controller.markLocalFault(
        const FapEnvironmentException(
          'arm-none-eabi-gcc.exe failed with exit code 1',
          output: "arm-none-eabi-gcc.exe: fatal error: cannot execute 'cc1'",
        ),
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
