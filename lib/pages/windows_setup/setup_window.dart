import 'package:flutter/material.dart';
import 'package:window_manager/window_manager.dart';

import '../../components/pixel_font.dart';
import '../../services/guarded.dart';
import '../../services/localization/controller.dart';
import '../../services/localization/l10n.dart';
import '../../services/windows_setup/controller.dart';
import '../../theme/theme.dart';

/// The size of the setup window, fixed: one choice and its outcome, with room
/// for the end of a setup log when it fails.
const Size setupWindowSize = Size(560, 420);

/// What the native runner creates the window at, and what "Just run" gives
/// the app back. `windows/runner/main.cpp` holds the same numbers.
const Size appWindowSize = Size(1280, 720);

/// Shrinks the window, not yet shown, to [setupWindowSize] and fixes it there.
///
/// Before the first frame: the runner shows the window only once Flutter
/// draws into it, so the app's size is never on screen.
Future<void> fitWindowToSetup() async {
  await windowManager.ensureInitialized();
  await windowManager.setResizable(false);
  await windowManager.setMaximizable(false);
  await windowManager.setSize(setupWindowSize);
  await windowManager.center();
}

/// Gives the window back to the app, after "Just run".
Future<void> fitWindowToApp() async {
  await windowManager.setResizable(true);
  await windowManager.setMaximizable(true);
  await windowManager.setSize(appWindowSize);
  await windowManager.center();
}

/// The window the Windows download opens before the app: Install or Update,
/// Just run, Cancel; then the setup running, and how it went.
///
/// In the app's theme and language - [theme] and [locales] are the ones the
/// app's own settings loaded, or the system's - under the brand header the
/// About screen uses.
class WindowsSetupApp extends StatelessWidget {
  const WindowsSetupApp({
    super.key,
    required this.controller,
    required this.theme,
    required this.locales,
    required this.version,
  });

  final WindowsSetupController controller;
  final QAppThemeController theme;
  final QLocaleController locales;

  /// This build's version, for the header; empty when it has none.
  final String version;

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: Listenable.merge([theme, locales]),
    builder: (context, _) => MaterialApp(
      onGenerateTitle: (context) => context.l10n.appTitle,
      debugShowCheckedModeBanner: false,
      locale: locales.locale,
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: QLocaleController.resolutionOrder,
      theme: buildAppTheme(theme.brightness, theme.accent),
      themeAnimationDuration: Duration.zero,
      home: WindowsSetupPage(controller: controller, version: version),
    ),
  );
}

/// The setup window's one page, which follows [WindowsSetupController.step].
class WindowsSetupPage extends StatelessWidget {
  const WindowsSetupPage({
    super.key,
    required this.controller,
    required this.version,
  });

  final WindowsSetupController controller;
  final String version;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return Scaffold(
      backgroundColor: colors.background,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _Header(version: version),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(24, 20, 24, 20),
              child: ListenableBuilder(
                listenable: controller,
                builder: (context, _) => _Body(controller: controller),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The brand: the About screen's background and lettering, and the version.
class _Header extends StatelessWidget {
  const _Header({required this.version});

  final String version;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 132,
    child: Stack(
      fit: StackFit.expand,
      children: [
        Image.asset('assets/img/bg.jpg', fit: BoxFit.cover),
        const DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.centerLeft,
              end: Alignment.centerRight,
              colors: [Color(0xCC000000), Color(0x33000000)],
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              // The name, not a sentence: drawn the same in every language,
              // in the lettering's own font.
              const Text(
                'qUnleashed',
                style: TextStyle(
                  fontFamily: 'GravityBold8',
                  fontSize: 34,
                  color: Color(0xFFEF4848),
                  height: 1.0,
                  shadows: [
                    Shadow(color: Color(0x809D988E), offset: Offset(4, 3)),
                  ],
                ),
              ),
              if (version.isNotEmpty) ...[
                const SizedBox(height: 12),
                Text(
                  version,
                  style: const TextStyle(
                    fontFamily: kPixelFontFamily,
                    fontSize: 16,
                    color: Colors.white,
                    height: 1.0,
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    ),
  );
}

class _Body extends StatelessWidget {
  const _Body({required this.controller});

  final WindowsSetupController controller;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.appColors;
    final c = controller;
    final installedLabel = c.installed?.version?.label ?? '';
    // Each never rejects, and `guarded` names it in the log if one ever does.
    VoidCallback run(String what, Future<void> Function() action) =>
        () => guarded('[Setup] $what', action);
    final (String title, Widget body, List<Widget> actions) = switch (c.step) {
      SetupStep.choose => (
        c.isUpdate
            ? l10n.windowsSetupUpdateTitle
            : l10n.windowsSetupInstallTitle,
        _Text(
          c.isUpdate
              ? l10n.windowsSetupUpdateBody(installedLabel)
              : l10n.windowsSetupInstallBody,
        ),
        [
          TextButton(
            onPressed: run('closing the window', c.cancel),
            child: Text(l10n.commonCancel),
          ),
          OutlinedButton(
            onPressed: run('just running', c.justRun),
            child: Text(l10n.windowsSetupJustRun),
          ),
          FilledButton(
            autofocus: true,
            onPressed: run('installing', c.install),
            child: Text(
              c.isUpdate ? l10n.windowsSetupUpdate : l10n.windowsSetupInstall,
            ),
          ),
        ],
      ),
      SetupStep.installing => (
        c.isUpdate ? l10n.windowsSetupUpdating : l10n.windowsSetupInstalling,
        const Padding(
          padding: EdgeInsets.only(top: 8),
          child: LinearProgressIndicator(),
        ),
        const <Widget>[],
      ),
      SetupStep.ready => (
        l10n.windowsSetupReadyTitle,
        _Text(l10n.windowsSetupReadyBody),
        [
          TextButton(
            onPressed: run('closing the window', c.cancel),
            child: Text(l10n.commonClose),
          ),
          FilledButton(
            autofocus: true,
            onPressed: run('opening the installed copy', c.openInstalled),
            child: Text(l10n.windowsSetupOpen),
          ),
        ],
      ),
      SetupStep.failed => (
        l10n.windowsSetupFailedTitle,
        _Failure(controller: c),
        [
          TextButton(
            onPressed: run('closing the window', c.cancel),
            child: Text(l10n.commonClose),
          ),
          OutlinedButton(
            onPressed: run('just running', c.justRun),
            child: Text(l10n.windowsSetupJustRun),
          ),
          FilledButton(
            autofocus: true,
            onPressed: run('installing', c.install),
            child: Text(l10n.commonRetry),
          ),
        ],
      ),
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: TextStyle(
            color: colors.textPrimary,
            fontSize: 20,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 10),
        Expanded(child: body),
        Wrap(
          alignment: WrapAlignment.end,
          spacing: 8,
          runSpacing: 8,
          children: actions,
        ),
      ],
    );
  }
}

class _Text extends StatelessWidget {
  const _Text(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Text(
    text,
    style: TextStyle(
      color: context.appColors.textSecondary,
      fontSize: 14,
      height: 1.35,
    ),
  );
}

/// Why the setup failed: its exit code when it had one, and the end of its
/// log, which is in English whatever the app's language and is selectable to
/// be pasted into a report.
class _Failure extends StatelessWidget {
  const _Failure({required this.controller});

  final WindowsSetupController controller;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.appColors;
    final code = controller.exitCode;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Text(
          code == null
              ? l10n.windowsSetupFailedBody
              : l10n.windowsSetupFailedCode(code),
        ),
        const SizedBox(height: 8),
        Expanded(
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: colors.terminalBackground,
              borderRadius: BorderRadius.circular(6),
            ),
            child: SingleChildScrollView(
              reverse: true,
              padding: const EdgeInsets.all(10),
              child: SelectableText(
                controller.logTail ?? '',
                style: TextStyle(
                  color: colors.terminalText,
                  fontFamily: 'monospace',
                  fontSize: 11,
                  height: 1.3,
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 12),
      ],
    );
  }
}
