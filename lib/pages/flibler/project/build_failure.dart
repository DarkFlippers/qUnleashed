import 'dart:io';

import 'package:dartufbt/dartufbt.dart';

import '../../../services/assembler/build_service.dart';

/// Why a build failed, in the terms the project screen explains it in.
enum FliblerFailureKind {
  /// The compiler pointed at a line of the app's source: the app's to fix.
  compile,

  /// The SDK or the toolchain on this computer could not do the build: not
  /// installed, would not start, or failed without saying why.
  environment,

  /// Anything else: a manifest the builder refused, an API check that failed,
  /// a file the app names that is not there, a tool that failed and said why
  /// without naming a line of the source.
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
          : _pointsAtSource(fap?.output)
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

  /// What ran and where, as dartufbt recorded it - under a line saying the
  /// tool printed nothing, when it did not.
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

  /// gcc's `file:line:col: error:`, `fatal error:` included - a missing
  /// header is the app's too. Not every tool that prints is the compiler
  /// rejecting the app: `gcc: fatal error: cannot execute 'cc1'` is a
  /// toolchain that cannot run its own compiler, and names no line.
  static bool _pointsAtSource(String? output) =>
      output != null && _sourceError.hasMatch(output);

  static final _sourceError = RegExp(r':\d+(:\d+)?: (fatal )?error: ');
}
