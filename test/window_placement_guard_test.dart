import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// The desktop runners' window memory, which no pull request job compiles.
///
/// Windows and macOS keep the window's size and place natively (the Linux half
/// is Dart, and `linux_window_size_test.dart` covers it). `ci.yml` builds
/// neither `windows/` nor `macos/`, and nothing runs RunnerTests, so a
/// mistake in either reaches the first dev build after the merge, and the
/// mistakes below would not even fail that build: each one compiles, and most
/// quietly stop the window being remembered, or its key being deleted. So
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

/// The C++ function that [signature] opens, up to the brace that closes it
/// at the start of a line.
String _function(String source, String signature, String path) {
  final start = _at(source, signature, path);
  final end = source.indexOf('\n}', start);
  expect(end, isNot(-1), reason: 'no end to `$signature` in $path');
  return source.substring(start, end);
}

int _count(String source, String needle) => needle.allMatches(source).length;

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
    final body = deleteAppData!.group(0)!;
    // Deleted where "also delete settings and cache" is carried out. Both
    // the check and the delete name the runner's key: a delete behind a check
    // for some other key never runs.
    for (final call in [
      "RegKeyExists(HKEY_CURRENT_USER, '$key')",
      "RegDeleteKeyIncludingSubkeys(HKEY_CURRENT_USER, '$key')",
    ]) {
      expect(
        body,
        contains(call),
        reason:
            '$_installer no longer calls $call with the rest of the app '
            "data, so an uninstall that was asked to delete settings leaves "
            "the window's size and place behind",
      );
    }
    final keyName = key.split(r'\').last;
    expect(
      _count(installer, '$keyName\''),
      _count(body, "'$key'"),
      reason:
          'a key ending in $keyName is named in $_installer other than as '
          '$key inside DeleteAppData',
    );
  });

  test('the end of a drag is seen before window_manager answers it', () {
    final source = _codeOnly(_read(_flutterWindow));
    final handler = _function(
      source,
      'FlutterWindow::MessageHandler(',
      _flutterWindow,
    );
    // window_manager answers WM_EXITSIZEMOVE itself and the message goes no
    // further, so a save placed after it would never see a drag end.
    expect(
      _at(handler, 'RememberPlacement(hwnd, message);', _flutterWindow),
      lessThan(_at(handler, 'HandleTopLevelWindowProc(', _flutterWindow)),
      reason:
          'in $_flutterWindow, RememberPlacement has to run before '
          'HandleTopLevelWindowProc, which ends WM_EXITSIZEMOVE',
    );
  });

  test('the frame Create gave the window is the one it starts from', () {
    final source = _codeOnly(_read(_flutterWindow));
    final onCreate = _function(
      source,
      'bool FlutterWindow::OnCreate()',
      _flutterWindow,
    );
    // A window shown maximized reports no other frame until it is restored,
    // so without this one a run that starts and ends maximized saves an
    // empty frame, and the next opens at the default, unmaximized.
    _at(
      onCreate,
      'GetWindowRect(GetHandle(), &restored_frame_);',
      _flutterWindow,
    );
    // The flutter template's own `this->Show()` here would show the window
    // the same way every time, maximized or not.
    _at(onCreate, 'this->ShowFirst();', _flutterWindow);
  });

  test('the runner creates the window where the last run left it', () {
    final source = _codeOnly(_read(_runnerMain));
    final load = _at(source, 'LoadWindowPlacement()', _runnerMain);
    final maximized = _at(
      source,
      'SetStartMaximized(saved->maximized)',
      _runnerMain,
    );
    final create = _at(
      source,
      'window.Create(L"qUnleashed", saved->frame)',
      _runnerMain,
    );
    // Told before `Create`, which starts the engine, so that the flag is set
    // whenever the first frame comes.
    expect(load, lessThan(maximized));
    expect(
      maximized,
      lessThan(create),
      reason: 'SetStartMaximized has to come before Create in $_runnerMain',
    );
  });

  test('the setup window is still one the runner does not remember', () {
    final runner = _codeOnly(_read(_flutterWindow));
    final showFirst = _function(
      runner,
      'void FlutterWindow::ShowFirst()',
      _flutterWindow,
    );
    // Decided once, when the window is first shown, and nowhere after: the
    // window "Just run" hands to the app is resizable again, at the default
    // size, and saved it would move the installed app there too.
    expect(
      _at(
        showFirst,
        'remember_ = HasResizableFrame(GetHandle());',
        _flutterWindow,
      ),
      lessThan(_at(showFirst, 'SW_SHOWMAXIMIZED', _flutterWindow)),
    );
    _at(showFirst, 'start_maximized_ && remember_', _flutterWindow);
    expect(
      _count(runner, 'remember_ ='),
      1,
      reason: 'only ShowFirst decides whether $_flutterWindow keeps a run',
    );
    final remember = _function(
      runner,
      'void FlutterWindow::RememberPlacement(',
      _flutterWindow,
    );
    expect(
      _at(remember, 'if (!remember_)', _flutterWindow),
      lessThan(_at(remember, 'SaveWindowPlacement(', _flutterWindow)),
    );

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
    // Both under the one name: read back from one and kept under another,
    // nothing kept is ever read.
    final read = _at(
      source,
      'setFrameUsingName(MainFlutterWindow.frameName)',
      _macWindow,
    );
    final name = _at(
      source,
      'setFrameAutosaveName(MainFlutterWindow.frameName)',
      _macWindow,
    );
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
