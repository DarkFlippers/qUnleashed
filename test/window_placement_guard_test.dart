import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// The desktop runners' window memory, which no pull request job compiles.
///
/// Windows and macOS keep the window's size and place natively (the Linux half
/// is Dart, and `linux_window_size_test.dart` covers it). `ci.yml` builds
/// neither `windows/` nor `macos/`, and nothing runs RunnerTests, so a
/// mistake in either reaches the first dev build after the merge, and the
/// mistakes below would not even fail that build: each one compiles and
/// quietly stops the window being remembered, or its key being deleted. So
/// this reads the sources, the way `macos_renderer_guard_test.dart` does.

const _placementHeader = 'windows/runner/window_placement.h';
const _flutterWindow = 'windows/runner/flutter_window.cpp';
const _runnerMain = 'windows/runner/main.cpp';
const _installer = 'windows/packaging/qunleashed.iss';
const _setupWindow = 'lib/pages/windows_setup/setup_window.dart';
const _macWindow = 'macos/Runner/MainFlutterWindow.swift';

String _read(String path) {
  final file = File(path);
  expect(
    file.existsSync(),
    isTrue,
    reason: '$path is missing, so this guard checked nothing',
  );
  return file.readAsStringSync();
}

/// [source] without its whole-line comments, `//` and `;` alike, so prose
/// that names a call cannot stand in for the call.
String _codeOnly(String source) => source
    .split('\n')
    .where((line) {
      final trimmed = line.trimLeft();
      return !trimmed.startsWith('//') && !trimmed.startsWith(';');
    })
    .join('\n');

/// Where [needle] is in [source], failing the test when it is not there.
int _at(String source, String needle, String path) {
  final at = source.indexOf(needle);
  expect(at, isNot(-1), reason: '$path no longer contains `$needle`');
  return at;
}

void main() {
  test('the uninstaller deletes the key the runner writes', () {
    final match = RegExp(r'kWindowPlacementKey\[\]\s*=\s*L"([^"]+)"')
        .firstMatch(_read(_placementHeader));
    expect(
      match,
      isNotNull,
      reason:
          'no kWindowPlacementKey found in $_placementHeader, so the key '
          'was never read - fix this guard before trusting it',
    );
    // A C++ literal doubles its backslashes; Inno's Pascal does not.
    final key = match!.group(1)!.replaceAll(r'\\', r'\');

    final installer = _codeOnly(_read(_installer));
    final deleteAppData = RegExp(
      r'procedure DeleteAppData\(\);.*?\nend;',
      dotAll: true,
    ).firstMatch(installer);
    expect(
      deleteAppData,
      isNotNull,
      reason: 'no DeleteAppData procedure in $_installer',
    );
    // Deleted where "also delete settings and cache" is carried out, and
    // nowhere it would happen without that choice.
    expect(
      deleteAppData!.group(0),
      contains("RegDeleteKeyIncludingSubkeys(HKEY_CURRENT_USER, '$key')"),
      reason:
          '$_installer no longer deletes $key with the rest of the app '
          "data, so an uninstall that was asked to delete settings leaves the "
          "window's size and place behind",
    );
  });

  test('the close is seen before window_manager swallows it', () {
    final source = _codeOnly(_read(_flutterWindow));
    final handler = _at(
      source,
      'FlutterWindow::MessageHandler(',
      _flutterWindow,
    );
    final remember = _at(
      source.substring(handler),
      'RememberPlacement(hwnd, message, wparam);',
      _flutterWindow,
    );
    final plugins = _at(
      source.substring(handler),
      'HandleTopLevelWindowProc(',
      _flutterWindow,
    );
    // While the app holds the close back for its own shutdown, the plugin
    // answers WM_CLOSE itself and the message goes no further, so a save
    // placed after it would never see the window being closed.
    expect(
      remember,
      lessThan(plugins),
      reason:
          'in $_flutterWindow, RememberPlacement has to run before '
          'HandleTopLevelWindowProc, which ends WM_CLOSE when the app has '
          'prevent-close on',
    );
  });

  test('the runner creates the window where the last run left it', () {
    final source = _codeOnly(_read(_runnerMain));
    final load = _at(source, 'LoadWindowPlacement()', _runnerMain);
    final maximized = _at(source, 'SetStartMaximized(', _runnerMain);
    final create = _at(
      source,
      'window.Create(L"qUnleashed", saved->frame)',
      _runnerMain,
    );
    // Told before `Create`, which starts the engine: whatever shows the
    // window the first time finds the flag already set.
    expect(load, lessThan(maximized));
    expect(
      maximized,
      lessThan(create),
      reason: 'SetStartMaximized has to come before Create in $_runnerMain',
    );
  });

  test('the setup window is still one the runner does not remember', () {
    final source = _codeOnly(_read(_setupWindow));
    final fit = RegExp(
      r'Future<void> fitWindowToSetup\(\) async \{.*?\n\}',
      dotAll: true,
    ).firstMatch(source);
    expect(fit, isNotNull, reason: 'no fitWindowToSetup in $_setupWindow');
    // A window the user cannot resize is how the runner tells the setup,
    // update and uninstall windows from the app's: it keeps nothing for them,
    // and does not show them maximized when the app was left maximized.
    expect(
      fit!.group(0),
      contains('setResizable(false)'),
      reason:
          'fitWindowToSetup no longer makes the window fixed, so the '
          'Windows runner would save the setup window as the app\'s and '
          'maximize it when the app was left maximized',
    );
  });

  test('macOS reads the kept frame back before it names it', () {
    final source = _codeOnly(_read(_macWindow));
    final xib = _at(source, 'self.setFrame(windowFrame', _macWindow);
    final read = _at(source, 'setFrameUsingName(', _macWindow);
    final name = _at(source, 'setFrameAutosaveName(', _macWindow);
    expect(
      xib,
      lessThan(read),
      reason:
          'in $_macWindow the xib frame is set after the kept one is '
          'read back, and wins',
    );
    expect(read, lessThan(name));
  });
}
