import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;

import 'package:dartufbt/dartufbt.dart';
import 'package:flipperlib/flipperlib.dart'
    show FlipperClient, FlipperRequestPriority;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:qunleashed/pages/flibler/project/controller.dart';
import 'package:qunleashed/pages/flibler/project/git_source.dart';
import 'package:qunleashed/pages/flibler/project/page.dart';
import 'package:qunleashed/services/flipper_activity.dart';
import 'package:qunleashed/services/localization/l10n.dart';

import 'archive_fakes.dart' show settle;
import 'clipboard_fakes.dart';
import 'firmware_fixture.dart';
import 'kept_lines.dart';
import 'unopenable_prefs.dart';
import 'view_size.dart';

/// A Flipper whose task queue holds every task until [release] completes.
///
/// The queue is the one point inside `sendToDevice` a test can hold: past it
/// the send returns at once unless something was built, and nothing can be
/// built here without the ufbt toolchain.
class _QueuedFlipper implements FlipperClient {
  /// Completes once a task has reached the queue.
  final queued = Completer<void>();
  final release = Completer<void>();

  @override
  bool get isConnected => false;

  @override
  Future<T> runTask<T>(
    FlipperRequestPriority priority,
    Future<T> Function() body,
  ) async {
    if (!queued.isCompleted) queued.complete();
    await release.future;
    return body();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  group('repository links', () {
    test('keeps a plain remote as is', () {
      final target = GitSource.parse('https://github.com/user/repo.git');
      expect(target.remote, 'https://github.com/user/repo.git');
      expect(target.ref, isNull);
      expect(target.subdir, isEmpty);
      expect(target.name, 'repo');
    });

    test('splits a github folder link', () {
      final target = GitSource.parse(
        'https://github.com/user/repo/tree/main/apps/hello',
      );
      expect(target.remote, 'https://github.com/user/repo');
      expect(target.ref, 'main');
      expect(target.subdir, 'apps/hello');
      expect(target.name, 'repo');
    });

    test('splits a gitlab folder link', () {
      final target = GitSource.parse('https://gitlab.com/o/r/-/tree/dev/app/');
      expect(target.remote, 'https://gitlab.com/o/r');
      expect(target.ref, 'dev');
      expect(target.subdir, 'app');
    });

    test('accepts an ssh remote', () {
      final target = GitSource.parse('git@github.com:user/repo.git');
      expect(target.remote, 'git@github.com:user/repo.git');
      expect(target.name, 'repo');
    });

    test('rejects anything that is not a link', () {
      expect(() => GitSource.parse(''), throwsA(isA<GitSourceException>()));
      expect(
        () => GitSource.parse('just some text'),
        throwsA(isA<GitSourceException>()),
      );
    });
  });

  testWidgets('project page takes a link, a folder and recents in one tap', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'flibler_recent_sources': [
        jsonEncode({
          'kind': 'repository',
          'value': 'https://github.com/user/repo',
          'name': 'Hello App',
        }),
        jsonEncode({'kind': 'folder', 'value': '/tmp/project'}),
      ],
    });
    sizeView(tester, const Size(900, 1400));

    // The page's title bar shows the device, so the tree carries one - the
    // page is opened from inside the app's scope. `closeDevice` at the end
    // rather than a teardown: the controller starts a DFU detector that polls
    // on a timer wherever libusb is present, and the binding checks for live
    // timers before tearDown runs.
    final (device, _) = mountedDevice();
    await tester.pumpWidget(wrapWithDevice(const FliblerProjectPage(), device));
    await tester.pumpAndSettle();

    expect(find.text('Flibler'), findsOneWidget);
    expect(find.byType(TextField), findsOneWidget);
    expect(find.byTooltip('Paste and load'), findsOneWidget);
    expect(find.byTooltip('Choose folder'), findsOneWidget);
    expect(find.text('BUILD'), findsOneWidget);

    expect(find.text('Recent projects'), findsOneWidget);
    expect(find.text('Hello App'), findsOneWidget);
    expect(find.text('https://github.com/user/repo'), findsOneWidget);
    expect(find.text('/tmp/project'), findsOneWidget);

    expect(tester.takeException(), isNull);

    await closeDevice(tester, device);
  });

  testWidgets('says why when the clipboard cannot be read', (tester) async {
    SharedPreferences.setMockInitialValues(const {});
    mockClipboard(
      tester,
      refuse: PlatformException(code: 'error', message: 'busy'),
    );
    sizeView(tester, const Size(900, 1400));
    final (device, _) = mountedDevice();
    await tester.pumpWidget(wrapWithDevice(const FliblerProjectPage(), device));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Paste and load'));
    await settle(tester);

    expect(find.text(l10nGlobal.cliPasteFailed('busy')), findsOneWidget);
    await drainToast(tester);
    await closeDevice(tester, device);
  });

  test('building waits for a loaded project', () {
    final controller = FliblerProjectController();
    expect(controller.targetPath, isEmpty);
    expect(controller.canLoad, isFalse);
    expect(controller.canBuild, isFalse);

    controller.setRepo('https://github.com/user/repo');
    expect(controller.kind, FliblerSourceKind.repository);
    expect(controller.canLoad, isTrue);
    expect(controller.canBuild, isFalse);
  });

  test('typing a link switches the source, clearing it returns the folder', () {
    final controller = FliblerProjectController();
    controller.setFolder('/tmp/project');
    expect(controller.kind, FliblerSourceKind.folder);

    controller.setRepo('https://github.com/user/repo');
    expect(controller.kind, FliblerSourceKind.repository);

    controller.setRepo('');
    expect(controller.kind, FliblerSourceKind.folder);
    expect(controller.canLoad, isTrue);
  });

  test('recent sources survive a reload and can be removed', () async {
    SharedPreferences.setMockInitialValues({
      'flibler_recent_sources': [
        jsonEncode({
          'kind': 'repository',
          'value': 'https://github.com/user/repo',
          'name': 'Hello App',
        }),
        jsonEncode({'kind': 'folder', 'value': '/tmp/project'}),
        'not a json entry',
      ],
    });
    final controller = FliblerProjectController();
    await controller.loadRecent();

    expect(controller.recent, hasLength(2));
    expect(controller.recent.first.name, 'Hello App');
    expect(controller.recent.last.kind, FliblerSourceKind.folder);

    await controller.removeRecent(controller.recent.first);
    expect(controller.recent, hasLength(1));

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getStringList('flibler_recent_sources'), hasLength(1));
  });

  // A settings file full of zeros, which a power cut leaves on Windows, was
  // reported as a crash each time the page opened. #224
  testWidgets('the project page opens when the settings cannot be read', (
    tester,
  ) async {
    useUnopenablePrefs();
    recordKeptLines();
    sizeView(tester, const Size(900, 1400));
    final (device, _) = mountedDevice();

    await tester.pumpWidget(wrapWithDevice(const FliblerProjectPage(), device));
    await tester.pumpAndSettle();

    expect(find.text('BUILD'), findsOneWidget);
    expect(keptAbout('recent projects unreadable'), hasLength(1));
    await closeDevice(tester, device);
  });

  // Embedded plugins are built before the app that carries them, and were taken
  // for it: the screen said the plugin was built, with its size. #357
  group('a project with a plugin of its own shows the app', () {
    const app =
        'App(appid="hello", apptype=FlipperAppType.EXTERNAL, '
        'entry_point="hello_main")';
    const plugin =
        'App(appid="hello_plugin", apptype=FlipperAppType.PLUGIN, '
        'entry_point="hello_plugin_ep", requires=["hello"], fal_embedded=True)';

    /// Loads a project of [apps] and builds it, embedded plugins first as
    /// dartufbt does - after [edited] has replaced them, when it is given.
    Future<FliblerProjectController> built(
      List<String> apps, {
      List<String>? edited,
    }) async {
      SharedPreferences.setMockInitialValues({});
      final dir = io.Directory.systemTemp.createTempSync('flibler_project');
      addTearDown(() => dir.deleteSync(recursive: true));
      final manifest = io.File(UfbtPaths.join(dir.path, 'application.fam'))
        ..writeAsStringSync(apps.join('\n'));
      final client = _QueuedFlipper()..release.complete();
      final controller = FliblerProjectController(
        client: client,
        buildProject: ({required root}) async {
          final apps = FlipperApplication.loadManifest(root);
          return [
            for (final app in [
              ...apps.where((app) => app.falEmbedded),
              ...apps.where((app) => !app.falEmbedded),
            ])
              FapBuildResult(
                success: true,
                app: app,
                fap: io.File(
                  UfbtPaths.join(
                    root.path,
                    '${app.appid}.${app.artifactExtension}',
                  ),
                ),
                distPath: app.falEmbedded
                    ? null
                    : 'apps/Games/${app.appid}.${app.artifactExtension}',
              ),
          ];
        },
      );
      addTearDown(controller.dispose);
      controller.setFolder(dir.path);
      expect(await controller.loadProject(), isTrue);
      if (edited != null) manifest.writeAsStringSync(edited.join('\n'));
      await controller.build();
      expect(controller.built, hasLength((edited ?? apps).length));
      return controller;
    }

    test('when it is loaded, and when it is built', () async {
      final controller = await built([app, plugin]);
      expect(controller.app?.appid, 'hello');
      expect(controller.result?.app?.appid, 'hello');
      expect(controller.fap?.uri.pathSegments.last, 'hello.fap');
      expect(controller.targetPath, '/ext/apps/Games/hello.fap');
    });

    test('whichever its manifest names first', () async {
      final controller = await built([plugin, app]);
      expect(controller.app?.appid, 'hello');
      expect(controller.result?.app?.appid, 'hello');
    });

    final separate = plugin
        .replaceFirst('hello_plugin', 'separate')
        .replaceFirst(', fal_embedded=True', '');

    test('under its new name when that was edited since', () async {
      final controller = await built(
        [app, plugin],
        edited: [app.replaceFirst('"hello"', '"renamed"'), plugin, separate],
      );
      expect(controller.app?.appid, 'renamed');
      expect(controller.result?.app?.appid, 'renamed');
      expect(controller.targetPath, '/ext/apps/Games/renamed.fap');
    });

    test('and the plugin it loaded when there is no app', () async {
      final controller = await built([separate, plugin]);
      expect(controller.app?.appid, 'separate');
      expect(controller.result?.app?.appid, 'separate');
    });
  });

  // The app's own update closes the app, so it asks first while a build is
  // being sent (#549). Read while the send is held, because a count read only
  // once it has ended is empty with the counting gone too.
  test(
    'sending to the device counts as a file transfer from when it is queued',
    () async {
      final client = _QueuedFlipper();
      final controller = FliblerProjectController(client: client);
      addTearDown(controller.dispose);

      final sending = controller.sendToDevice();
      await client.queued.future;

      expect(client.activity.running, [FlipperWork.fileTransfer]);

      client.release.complete();
      expect(await sending, isFalse, reason: 'nothing was built to send');
      expect(client.activity.running, isEmpty);
    },
  );
}
