import 'dart:io';

import 'package:dartufbt/dartufbt.dart';

import '../../../services/assembler/build_service.dart';

/// Why a build failed, in the terms the project screen explains it in.
enum FliblerFailureKind {
  /// A tool ran and printed why it failed - the compiler rejecting the app's
  /// source, almost always, and the app's to fix.
  compile,

  /// The SDK or the toolchain on this computer could not do the build: not
  /// installed, would not start, or failed without a word.
  environment,

  /// Anything else: a manifest the builder refused, an API check that failed,
  /// a file the app names that is not there.
  other,
}

/// A failed build, kept whole for the screen: what kind it was, its line, and
/// what the toolchain printed and ran.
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
      kind: _isToolchain(error)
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

  /// What the tool printed: all of its stdout, then all of its stderr.
  final String? output;

  /// What ran and where, as dartufbt recorded it.
  final String? diagnostics;

  /// All of it, for a clipboard: what a bug report about this build needs.
  String get report => [message, ?output, ?diagnostics].join('\n\n');

  /// Narrower than [isLocalEnvironmentFailure], which decides whether a build
  /// can go to the server and counts any file error. Here the card tells the
  /// user it is not the app's fault, and a file error can be the app's own: an
  /// icon folder its manifest names and that is not there.
  static bool _isToolchain(Object error) =>
      error is FapEnvironmentException ||
      error is AssemblerNotReadyException ||
      error is ProcessException;
}
