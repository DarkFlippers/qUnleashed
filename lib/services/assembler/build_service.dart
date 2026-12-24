import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:dartufbt/dartufbt.dart';
import 'package:flutter/foundation.dart';

import '../localization/l10n.dart';
import 'controller.dart';

/// The local toolchain cannot run: it is missing, incomplete or unusable on
/// this platform. Nothing was compiled, so the same build may be handed to the
/// build server instead.
class AssemblerNotReadyException implements Exception {
  const AssemblerNotReadyException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// The app did not build, or was refused before the toolchain ran. Building it
/// elsewhere would fail the same way, so this one is shown to the user as is.
class AssemblerBuildFailedException implements Exception {
  const AssemblerBuildFailedException(this.message, {this.failure});

  final String message;

  /// The failure [message] was read from, when there was one: dartufbt's, with
  /// what the compiler printed and what ran, which a screen that shows the
  /// failure needs and the one line does not carry - or a refusal of the
  /// manifest, which has neither. Already logged, see [isLoggedBuildFailure].
  final FapBuildException? failure;

  @override
  String toString() => message;
}

/// Whether a failed local build says something about this computer rather than
/// about the app: everything here can be retried on the build server.
bool isLocalEnvironmentFailure(Object error) =>
    isToolchainFailure(error) ||
    error is FileSystemException ||
    error is OSError ||
    error is ArchiveException;

/// Whether the SDK or the toolchain on this computer could not do the build -
/// not installed, would not start, failed without a word, or said that a part
/// of it is broken - and so it is certainly not the app's fault. Narrower than
/// [isLocalEnvironmentFailure]: a file error can be the app's own, an icon
/// folder its manifest names and that is not there.
bool isToolchainFailure(Object error) =>
    error is AssemblerNotReadyException ||
    error is FapEnvironmentException ||
    error is ProcessException;

/// Whether the build logged [error] before it threw it: whoever catches it
/// then must not, or one failure is two reports. #357
bool isLoggedBuildFailure(Object error) =>
    error is AssemblerBuildFailedException && error.failure != null;

class AssemblerBuildService {
  const AssemblerBuildService._();

  /// The `.fap` a build made, or what it failed with: its line, and the
  /// dartufbt failure behind it for a screen that shows more than the line.
  @visibleForTesting
  static File builtFap(FapBuildResult result) {
    final fap = result.fap;
    if (!result.success || fap == null) {
      throw AssemblerBuildFailedException(
        result.error ?? l10n.buildErrorFailed,
        failure: result.failure,
      );
    }
    return fap;
  }

  static const String manifestName = 'application.fam';

  static void ensureReady() {
    final controller = AssemblerController.instance;
    if (!AssemblerController.isSupported) {
      throw AssemblerNotReadyException(l10n.buildErrorDesktopOnly);
    }

    final status = controller.installer.status();
    if (!status.sdkDeployed) {
      throw AssemblerNotReadyException(l10n.buildErrorNoSdk);
    }
    if (!status.toolchain.isUpToDate) {
      throw AssemblerNotReadyException(l10n.buildErrorNoToolchain);
    }
  }

  /// Builds a project checked out anywhere on disk, the way `ufbt` does in a
  /// source folder.
  static Future<List<FapBuildResult>> buildProject({
    required Directory root,
    String? alias,
  }) {
    ensureReady();
    final controller = AssemblerController.instance;
    final appDir = findAppDir(root);
    if (appDir == null) {
      throw AssemblerBuildFailedException(
        l10n.buildErrorNoManifestIn(manifestName, root.path),
      );
    }
    return controller.runBuild(alias ?? _name(appDir.path), () async {
      final builder = FapBuilder(
        logger: controller.logger,
        paths: controller.installer.paths,
      );
      final results = await builder.buildAll(
        appDir: appDir,
        outputDir: Directory(UfbtPaths.join(root.path, 'dist')),
      );
      for (final result in results) {
        final fap = builtFap(result);
        controller.logger.info('Built ${fap.path}');
      }
      return results;
    });
  }

  static String _name(String path) =>
      path.split(RegExp(r'[/\\]')).where((p) => p.isNotEmpty).last;

  static Future<List<int>> buildFromBundle({
    required List<int> bundle,
    required String alias,
  }) async {
    ensureReady();
    final controller = AssemblerController.instance;

    return controller.runBuild(alias, () async {
      final paths = controller.installer.paths;
      final root = Directory(
        UfbtPaths.join(paths.stateDir.path, 'bundles', alias),
      );
      if (root.existsSync()) root.deleteSync(recursive: true);
      root.createSync(recursive: true);

      controller.logger.info('Unpacking source bundle for $alias');
      final archive = ZipDecoder().decodeBytes(bundle);
      final task = controller.logger.progress('', total: archive.length);
      var done = 0;
      for (final entry in archive) {
        final path = _safePath(root, entry.name);
        if (path != null) {
          if (entry.isFile) {
            final output = OutputFileStream(path);
            entry.writeContent(output);
            await output.close();
          } else {
            Directory(path).createSync(recursive: true);
          }
        }
        task.update(current: ++done);
        await Future<void>.delayed(Duration.zero);
      }
      task.finish();

      final appDir = findAppDir(root);
      if (appDir == null) {
        throw AssemblerBuildFailedException(
          l10n.buildErrorNoManifestInBundle(manifestName),
        );
      }

      final fap = await buildCatalogApp(
        FapBuilder(logger: controller.logger, paths: paths),
        appDir: appDir,
        alias: alias,
        outputDir: Directory(UfbtPaths.join(root.path, 'dist')),
      );
      controller.logger.info('Built ${fap.path}');
      return fap.readAsBytesSync();
    });
  }

  /// Builds the app the catalog calls [alias] from the manifest in [appDir],
  /// with the plugins embedded in it, and nothing else that manifest has. It is
  /// installed under that name, so this answers that app or throws, and never
  /// another one.
  ///
  /// When no entry has that name, the one app to run is taken for it: with no
  /// other to confuse it with, the two names are only spelled differently. An
  /// entry that has the name and is not one to run is refused.
  @visibleForTesting
  static Future<File> buildCatalogApp(
    FapBuilder builder, {
    required Directory appDir,
    required String alias,
    required Directory outputDir,
  }) async {
    final apps = FlipperApplication.loadManifest(appDir);
    final app =
        apps.where((app) => app.appid == alias).firstOrNull ??
        apps.where((app) => app.isRunnable).singleOrNull;
    if (app == null || !app.isRunnable) {
      final all = apps.map((app) => '${app.appid} (${app.apptype.value})');
      final refusal = FapBuildException(
        'No app "$alias" to run in manifest, only ${all.join(', ')}',
      );
      // The builder logs what fails to compile, and has not been asked yet.
      builder.logger.error('$refusal');
      throw AssemblerBuildFailedException('$refusal', failure: refusal);
    }
    return builtFap(
      await builder.build(
        appDir: appDir,
        appid: app.appid,
        outputDir: outputDir,
      ),
    );
  }

  static Directory? findAppDir(Directory root) {
    final preferred = Directory(UfbtPaths.join(root.path, 'code'));
    if (File(UfbtPaths.join(preferred.path, manifestName)).existsSync()) {
      return preferred;
    }
    if (File(UfbtPaths.join(root.path, manifestName)).existsSync()) return root;

    for (final entity in root.listSync(recursive: true, followLinks: false)) {
      if (entity is File && entity.uri.pathSegments.last == manifestName) {
        return entity.parent;
      }
    }
    return null;
  }

  static String? _safePath(Directory root, String name) {
    final parts = name.split(RegExp(r'[/\\]'));
    if (parts.any((part) => part == '..' || part == '.')) return null;
    final clean = parts.where((part) => part.isNotEmpty).toList();
    if (clean.isEmpty) return null;
    return [root.path, ...clean].join(Platform.pathSeparator);
  }
}
