import 'package:dartufbt/dartufbt.dart';

import '../../../services/assembler/build_service.dart';

/// Why a build failed, in the terms the project screen explains it in.
enum FliblerFailureKind {
  /// The compiler ran and rejected the app's source: the app's to fix.
  compile,

  /// This computer's SDK or toolchain could not do the build at all, which no
  /// change to the app would fix.
  environment,

  /// Anything else: a manifest the builder refused, an API check that failed.
  other,
}

/// A failed build, kept whole for the screen.
///
/// Before this the screen had `'$error'`, which for a dartufbt failure is its
/// one line - "arm-none-eabi-gcc.exe failed with exit code 1" - and nothing a
/// user could act on. What the compiler printed went to the console, and what
/// ran went to the log.
class FliblerBuildFailure {
  const FliblerBuildFailure({
    required this.kind,
    required this.message,
    this.output,
    this.diagnostics,
  });

  factory FliblerBuildFailure.of(Object error) {
    final fap = switch (error) {
      FapBuildException() => error,
      AssemblerBuildFailedException(:final failure) => failure,
      _ => null,
    };
    return FliblerBuildFailure(
      kind: isLocalEnvironmentFailure(error)
          ? FliblerFailureKind.environment
          : fap?.output != null
          ? FliblerFailureKind.compile
          : FliblerFailureKind.other,
      message: '$error',
      output: fap?.output,
      diagnostics: fap?.diagnostics,
    );
  }

  final FliblerFailureKind kind;

  /// The line the build failed with.
  final String message;

  /// What the compiler printed, errors first as it wrote them.
  final String? output;

  /// What ran and where, as dartufbt recorded it.
  final String? diagnostics;

  /// All of it, for a clipboard: what a bug report about this build needs.
  String get report => [message, ?output, ?diagnostics].join('\n\n');
}
