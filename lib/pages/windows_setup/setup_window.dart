import 'dart:async';

import 'package:flutter/material.dart';
import 'package:window_manager/window_manager.dart';

import '../../components/pixel_font.dart';
import '../../services/guarded.dart';
import '../../services/localization/controller.dart';
import '../../services/localization/l10n.dart';
import '../../services/windows_setup/controller.dart';
import '../../services/windows_setup/uninstall.dart';
import '../../theme/theme.dart';

/// The size of the setup window, fixed: one choice and its outcome, with room
/// for the end of a setup log when it fails. Tall enough for the uninstall
/// window's longest step in every language the app has, which at 420 the
/// note under its checkbox was not.
const Size setupWindowSize = Size(560, 460);

/// What the native runner creates the window at when no earlier run left it
/// anywhere it can go back to, and what "Just run" gives the app back.
/// `windows/runner/main.cpp` holds the same numbers.
const Size appWindowSize = Size(1280, 720);

/// Shrinks the window, not yet shown, to [setupWindowSize] and fixes it there.
///
/// Before the first frame: the runner shows the window only once Flutter
/// draws into it, so the app's size is never on screen.
///
/// Not resizable is also how the Windows runner tells this window from the
/// app's (`ShowFirst` in `windows/runner/flutter_window.cpp`).
Future<void> fitWindowToSetup() async {
  await windowManager.ensureInitialized();
  await windowManager.setResizable(false);
  await windowManager.setMaximizable(false);
  await windowManager.setSize(setupWindowSize);
  await windowManager.center();
}

/// Makes the title bar's close button do what the window's own Cancel or
/// Close does, [_close], rather than end the process on the spot - which
/// would skip sending what the window reported.
class CloseThrough with WindowListener {
  CloseThrough(this.area, this._close);

  /// The window, in the log: `[Setup]` or `[Uninstall]`.
  final String area;
  final Future<void> Function() _close;

  Future<void> install() async {
    // Listener first, for the reason `AppShutdown.install` gives: prevent-close
    // with nothing to handle the close is a window that cannot be closed.
    windowManager.addListener(this);
    await windowManager.setPreventClose(true);
  }

  /// Gives the button back, for when the app takes the window over.
  ///
  /// The reverse of [install], prevent-close off first: a reply lost after
  /// it took effect leaves the X closing natively, and otherwise
  /// `AppShutdown` answers it once `_runApp` installs it. A listener left
  /// behind does nothing while the app holds the window, since Just run has
  /// set the controller leaving.
  Future<void> release() async {
    await windowManager.setPreventClose(false);
    windowManager.removeListener(this);
  }

  @override
  void onWindowClose() =>
      unawaited(guarded('$area closing the window', _close));
}

/// Gives the window back to the app, after "Just run".
Future<void> fitWindowToApp() async {
  await windowManager.setResizable(true);
  await windowManager.setMaximizable(true);
  await windowManager.setSize(appWindowSize);
  await windowManager.center();
}

/// The small fixed window the app opens instead of itself on Windows:
/// [WindowsSetupPage] when the download starts it, [WindowsUninstallPage]
/// when the uninstaller does.
///
/// In the app's theme and language - [theme] and [locales] are the ones the
/// app's own settings loaded, or the system's - under the brand header the
/// About screen uses.
class WindowsSetupApp extends StatelessWidget {
  const WindowsSetupApp({
    super.key,
    required this.home,
    required this.theme,
    required this.locales,
  });

  final Widget home;
  final QAppThemeController theme;
  final QLocaleController locales;

  // The app's own `MaterialApp`, in `lib/app/app.dart`, less what only the
  // app has: a delegate or locale rule added there belongs here too.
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
      home: home,
    ),
  );
}

/// The download's page: Install, Update or Reinstall - and Open, for a copy
/// of this version or a newer one; Just run, Cancel; then the setup running,
/// and how it went. Follows [WindowsSetupController.step].
class WindowsSetupPage extends StatelessWidget {
  const WindowsSetupPage({
    super.key,
    required this.controller,
    required this.version,
  });

  final WindowsSetupController controller;

  /// This build's version, for the header; null when it has none.
  final String? version;

  @override
  Widget build(BuildContext context) => _Frame(
    version: version,
    child: ListenableBuilder(
      listenable: controller,
      builder: (context, _) => _SetupStep(controller: controller),
    ),
  );
}

/// The uninstaller's page: Uninstall, with the data or without, or Cancel.
/// Follows [WindowsUninstallController.step].
class WindowsUninstallPage extends StatelessWidget {
  const WindowsUninstallPage({
    super.key,
    required this.controller,
    required this.version,
  });

  final WindowsUninstallController controller;

  /// This copy's version, for the header; null when it has none.
  final String? version;

  @override
  Widget build(BuildContext context) => _Frame(
    version: version,
    child: ListenableBuilder(
      listenable: controller,
      builder: (context, _) => _UninstallStep(controller: controller),
    ),
  );
}

/// The header, and room under it for one [_Step].
class _Frame extends StatelessWidget {
  const _Frame({required this.version, required this.child});

  final String? version;
  final Widget child;

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: context.appColors.background,
    body: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Header(version: version),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 20, 24, 20),
            child: child,
          ),
        ),
      ],
    ),
  );
}

/// One step of either page: a title, what it says, and its buttons.
class _Step extends StatelessWidget {
  const _Step({required this.title, required this.body, required this.actions});

  final String title;
  final Widget body;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(
        title,
        style: TextStyle(
          color: context.appColors.textPrimary,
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

/// What a button does, as `onPressed`. The controllers catch their own
/// failures, apart from closing the window and handing over to the app;
/// `guarded` names whichever one rejects.
VoidCallback _run(String what, Future<void> Function() action) =>
    () => guarded(what, action);

/// The brand: the About screen's background and lettering, and the version.
class _Header extends StatelessWidget {
  const _Header({required this.version});

  final String? version;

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
              if (version case final version?) ...[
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

class _SetupStep extends StatelessWidget {
  const _SetupStep({required this.controller});

  final WindowsSetupController controller;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final c = controller;
    final installedLabel = c.installed?.version?.label;
    final willNotStart = c.installedWillNotStart;
    final offer = c.offer;
    VoidCallback run(String what, Future<void> Function() action) =>
        _run('[Setup] $what', action);
    Widget closeButton(String label) => TextButton(
      onPressed: run('closing the window', c.cancel),
      child: Text(label),
    );
    final justRunButton = OutlinedButton(
      onPressed: run('just running', c.justRun),
      child: Text(l10n.windowsSetupJustRun),
    );
    // The main button takes Enter. Not [main] is Reinstall beside Open: an
    // autofocus of its own, coming first, would give Enter to Reinstall.
    Widget installButton(String label, {bool main = true}) {
      final onPressed = run('installing', c.install);
      return main
          ? FilledButton(
              autofocus: true,
              onPressed: onPressed,
              child: Text(label),
            )
          : OutlinedButton(onPressed: onPressed, child: Text(label));
    }

    final openButton = FilledButton(
      autofocus: true,
      onPressed: run('opening the installed copy', c.openInstalled),
      child: Text(l10n.windowsSetupOpen),
    );
    final (String title, Widget body, List<Widget> actions) = switch (c.step) {
      SetupStep.choose => (
        switch (offer) {
          SetupOffer.install => l10n.windowsSetupInstallTitle,
          SetupOffer.update => l10n.windowsSetupUpdateTitle,
          SetupOffer.reinstall => l10n.windowsSetupInstalledTitle,
          SetupOffer.repair => l10n.windowsSetupRepairTitle,
        },
        // The reason it will not start, when it will not.
        switch (willNotStart) {
          final String why => _Log(
            intro: l10n.windowsSetupRepairBody,
            text: why,
            fromEnd: false,
          ),
          // Scrolls rather than overflows, like the uninstall window's.
          null => SingleChildScrollView(
            child: _Text(switch ((offer, installedLabel)) {
              (SetupOffer.update, final String label) =>
                l10n.windowsSetupUpdateBody(label),
              (SetupOffer.update, null) =>
                l10n.windowsSetupUpdateBodyUnknownVersion,
              // Reinstall is offered only when both versions are known, so
              // its label is never null here; `_` is Install, as the repair
              // shows its reason instead.
              (SetupOffer.reinstall, final label?) when c.newerInstalled =>
                l10n.windowsSetupInstalledNewerBody(label),
              (SetupOffer.reinstall, final label?) =>
                l10n.windowsSetupInstalledBody(label),
              _ => l10n.windowsSetupInstallBody,
            }),
          ),
        },
        [
          closeButton(l10n.commonCancel),
          justRunButton,
          // Open takes Enter: a double-click on the version already
          // installed most often wants that copy. Reinstall is beside it,
          // because this download is the installer.
          if (c.offersOpen) ...[
            installButton(l10n.windowsSetupReinstall, main: false),
            openButton,
          ] else
            installButton(switch (offer) {
              SetupOffer.install => l10n.windowsSetupInstall,
              SetupOffer.update => l10n.windowsSetupUpdate,
              SetupOffer.reinstall ||
              SetupOffer.repair => l10n.windowsSetupReinstall,
            }),
        ],
      ),
      SetupStep.installing => (
        c.isUpdate ? l10n.windowsSetupUpdating : l10n.windowsSetupInstalling,
        // In a column, which lets the bar keep its own height: straight in
        // the step's `Expanded` it is stretched to fill the whole body.
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: LinearProgressIndicator(
                minHeight: 4,
                borderRadius: BorderRadius.circular(2),
                // The app's own bars: the accent over a faint accent track,
                // rather than the theme's secondary container.
                backgroundColor: context.appColors.accent.withValues(
                  alpha: 0.15,
                ),
              ),
            ),
            // The app's own update: the app is closing for it, and opening
            // again is the setup's, not a button's.
            if (c.update != null)
              Padding(
                padding: const EdgeInsets.only(top: 16),
                child: _Text(l10n.windowsSetupUpdatingBody),
              ),
            if (c.closesWhenInstalled)
              Padding(
                padding: const EdgeInsets.only(top: 16),
                child: _Text(l10n.windowsSetupClosesWhenDone),
              ),
          ],
        ),
        const <Widget>[],
      ),
      SetupStep.ready => (
        l10n.windowsSetupReadyTitle,
        switch (c.error) {
          null => _Text(l10n.windowsSetupReadyBody),
          final error => _Log(
            intro: l10n.windowsSetupOpenFailed,
            text: error,
            fromEnd: false,
          ),
        },
        [closeButton(l10n.commonClose), openButton],
      ),
      SetupStep.failed => (
        l10n.windowsSetupFailedTitle,
        _Failure(controller: c),
        [
          closeButton(l10n.commonClose),
          // Not for the app's own update: its copy goes when this closes.
          if (c.update == null) justRunButton,
          installButton(l10n.commonRetry),
        ],
      ),
    };
    return _Step(title: title, body: body, actions: actions);
  }
}

class _UninstallStep extends StatelessWidget {
  const _UninstallStep({required this.controller});

  final WindowsUninstallController controller;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final c = controller;
    VoidCallback run(String what, Future<void> Function() action) =>
        _run('[Uninstall] $what', action);
    Widget closeButton(String label) => TextButton(
      onPressed: run('closing the window', c.cancel),
      child: Text(label),
    );
    // Off while the uninstall is being prepared.
    Widget uninstallButton(String label) => FilledButton(
      autofocus: true,
      onPressed: c.busy ? null : run('uninstalling', c.uninstall),
      child: Text(label),
    );
    return switch (c.step) {
      UninstallStep.confirm => _Step(
        title: l10n.windowsUninstallTitle,
        // Scrolls rather than overflows: the window is fixed, and a language
        // that runs longer than English has nowhere else to go.
        body: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _Text(l10n.windowsUninstallBody),
              const SizedBox(height: 14),
              _DeleteDataChoice(controller: c),
            ],
          ),
        ),
        actions: [
          closeButton(l10n.commonCancel),
          uninstallButton(l10n.windowsUninstall),
        ],
      ),
      UninstallStep.notInstalled => _Step(
        title: l10n.windowsUninstallNotInstalledTitle,
        body: _Text(l10n.windowsUninstallNotInstalledBody),
        actions: [closeButton(l10n.commonClose)],
      ),
      UninstallStep.failed => _Step(
        title: l10n.windowsUninstallFailedTitle,
        // The choice again, under the error: a list that could not be made
        // fails the same way on Retry until the box is unticked. The two do
        // not fit the window together, so the step scrolls as a whole.
        body: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _Log(
                intro: l10n.windowsUninstallFailedBody,
                text: c.error ?? '',
                fromEnd: false,
                fill: false,
              ),
              _DeleteDataChoice(controller: c),
            ],
          ),
        ),
        actions: [
          closeButton(l10n.commonClose),
          uninstallButton(l10n.commonRetry),
        ],
      ),
    };
  }
}

/// The box to tick for the data to go too, and under it what never goes.
/// Built here rather than as a `CheckboxListTile`, whose list-row spacing
/// sets the label far from its box in a window this small.
class _DeleteDataChoice extends StatelessWidget {
  const _DeleteDataChoice({required this.controller});

  final WindowsUninstallController controller;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.appColors;
    final c = controller;
    // Fixed while the uninstall is being prepared; free again when it fails,
    // to change before Retry.
    return InkWell(
      onTap: c.busy ? null : () => c.deleteData = !c.deleteData,
      borderRadius: BorderRadius.circular(6),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Checkbox(
              value: c.deleteData,
              onChanged: c.busy
                  ? null
                  : (value) => c.deleteData = value ?? false,
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              visualDensity: VisualDensity.compact,
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l10n.windowsUninstallDeleteData,
                      style: TextStyle(
                        color: colors.textPrimary,
                        fontSize: 14,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      l10n.windowsUninstallKeepsFiles,
                      style: TextStyle(
                        color: colors.textSecondary,
                        fontSize: 12,
                        height: 1.3,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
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

/// Why the install failed: the file the installed copy is missing, when Open
/// found one; the setup's exit code and the end of its log when it ran; the
/// error when it did not run or its result could not be read; the log alone
/// when it finished and left no copy.
class _Failure extends StatelessWidget {
  const _Failure({required this.controller});

  final WindowsSetupController controller;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final c = controller;
    return switch ((c.missingFile, c.exitCode, c.error)) {
      (final String missing, _, _) => _Log(
        intro: l10n.windowsSetupFailedMissingFile,
        text: missing,
        fromEnd: false,
      ),
      (null, final int code, _) => _Log(
        intro: l10n.windowsSetupFailedCode(code),
        text: c.logTail ?? '',
        fromEnd: true,
      ),
      (null, null, final String error) => _Log(
        intro: l10n.windowsSetupFailedBody,
        text: error,
        fromEnd: false,
      ),
      (null, null, null) => _Log(
        intro: l10n.windowsSetupFailedNoCopy,
        text: c.logTail ?? '',
        fromEnd: true,
      ),
    };
  }
}

/// [intro], then [text] as a terminal shows it, untranslated - a log as the
/// setup wrote it, an error as the system reported it - and selectable to be
/// pasted into a report.
class _Log extends StatelessWidget {
  const _Log({
    required this.intro,
    required this.text,
    required this.fromEnd,
    this.fill = true,
  });

  final String intro;
  final String text;

  /// Scrolled to the end, where a log says what went wrong last - and set
  /// there, so a short one sits at the bottom of the box. An error reads from
  /// the top.
  final bool fromEnd;

  /// Whether the box takes the height left, scrolling inside it, or only
  /// what [text] needs, for a step that scrolls as a whole.
  final bool fill;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final box = DecoratedBox(
      decoration: BoxDecoration(
        color: colors.terminalBackground,
        borderRadius: BorderRadius.circular(6),
      ),
      child: SingleChildScrollView(
        reverse: fromEnd,
        padding: const EdgeInsets.all(10),
        child: SelectableText(
          text,
          style: TextStyle(
            color: colors.terminalText,
            fontFamily: 'monospace',
            fontSize: 11,
            height: 1.3,
          ),
        ),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: fill ? MainAxisSize.max : MainAxisSize.min,
      children: [
        _Text(intro),
        const SizedBox(height: 8),
        if (fill) Expanded(child: box) else box,
        const SizedBox(height: 12),
      ],
    );
  }
}
