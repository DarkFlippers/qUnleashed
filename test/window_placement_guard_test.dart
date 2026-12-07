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
const _placementSource = 'windows/runner/window_placement.cpp';
const _flutterWindow = 'windows/runner/flutter_window.cpp';
const _flutterWindowHeader = 'windows/runner/flutter_window.h';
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

/// [source] without its comments, so that prose naming a call, or a call
/// switched off, cannot stand in for the call: whole-line `//` and `;`
/// comments first, then block comments - `/* */` in C++, Swift and Dart,
/// `{ }` and `(* *)` in the .iss. Over the whole .iss the brace pattern also
/// takes Inno constants like `{app}` and `{#AppExe}`, which no checked key
/// uses. `//` and `;` comments trailing code stay, and a `{` or `/*` in one
/// still opens a block.
String _codeOnly(String source, {bool pascal = false}) {
  final blocks = pascal
      ? RegExp(r'\{[^}]*\}|\(\*.*?\*\)', dotAll: true)
      : RegExp(r'/\*.*?\*/', dotAll: true);
  return source
      .split('\n')
      .where((line) {
        final trimmed = line.trimLeft();
        return !trimmed.startsWith('//') && !trimmed.startsWith(';');
      })
      .join('\n')
      .replaceAll(blocks, '');
}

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

    final installer = _codeOnly(_read(_installer), pascal: true);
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
    // And named nowhere else, in any quotes: a [Registry] entry with
    // deletekey would wipe the placement on every install and update.
    final tail = key.split(r'\').skip(2).join(r'\');
    expect(
      _count(installer, tail),
      _count(body, "'$key'"),
      reason:
          '$tail is named in $_installer other than as the key inside '
          'DeleteAppData',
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

  test('the runner saves each change, from one place', () {
    final runner = _codeOnly(_read(_flutterWindow));
    final remember = _function(
      runner,
      'void FlutterWindow::RememberPlacement(',
      _flutterWindow,
    );
    // The frame is followed during a drag too; only the write waits for it
    // to stop. Returned from first, the end of a drag would save the frame
    // from before it.
    expect(
      _at(remember, 'GetWindowRect(hwnd, &restored_frame_);', _flutterWindow),
      lessThan(_at(remember, 'if (dragging_)', _flutterWindow)),
    );
    // The end of a drag lets the saves after it through: left set, nothing
    // but drags would be saved after the first one - not a maximize.
    final exit = _at(remember, 'case WM_EXITSIZEMOVE:', _flutterWindow);
    final reset = _at(remember, 'dragging_ = false;', _flutterWindow);
    expect(exit, lessThan(reset));
    expect(
      reset,
      lessThan(_at(remember, 'case WM_WINDOWPOSCHANGED:', _flutterWindow)),
    );
    // A maximized window carried to another monitor takes its frame along.
    _at(remember, 'OntoMonitorOf(hwnd, restored_frame_)', _flutterWindow);
    // A write the registry refused is not taken for one it kept: recorded
    // only when SaveWindowPlacement says the registry took every value, and
    // the placement saved before it forgotten, since the refused write may
    // have half overwritten it.
    _at(
      remember,
      'if (SaveWindowPlacement(placement)) {\n    saved_ = placement;\n'
      '  } else {\n    saved_.reset();',
      _flutterWindow,
    );
    // Which it can say only while each of the five writes is checked, none
    // is skipped, and nothing reports success on its own. Joined with `&=`,
    // so a refused value does not stop the rest (window_placement.cpp).
    final placement = _codeOnly(_read(_placementSource));
    final save = _function(
      placement,
      'bool SaveWindowPlacement(',
      _placementSource,
    );
    _at(save, 'bool saved = WriteLong(key, kLeft,', _placementSource);
    for (final name in ['kTop', 'kWidth', 'kHeight', 'kMaximized']) {
      _at(save, 'saved &= WriteLong(key, $name,', _placementSource);
    }
    expect(_count(save, 'saved &= WriteLong('), 4);
    expect(_count(save, 'WriteLong('), 5);
    expect(_count(save, 'return true'), 0);
    _at(save, 'return saved;', _placementSource);
    _at(
      _function(placement, 'bool WriteLong(', _placementSource),
      ') == ERROR_SUCCESS;',
      _placementSource,
    );
    // The definition and one call, in RememberPlacement, so the
    // `if (!remember_)` check in "the setup window..." covers every save: one
    // added elsewhere - at WM_CLOSE, in main.cpp after the message loop, or
    // behind a helper - would escape it and could keep the setup window's
    // run. By file name, which `File.uri` gives alike on Windows and Linux.
    final saves = {
      for (final file in Directory(
        'windows/runner',
      ).listSync().whereType<File>())
        if (file.path.endsWith('.cpp'))
          file.uri.pathSegments.last: _count(
            _codeOnly(_read(file.path)),
            'SaveWindowPlacement(',
          ),
    }..removeWhere((_, count) => count == 0);
    expect(saves, {
      'flutter_window.cpp': 1,
      'window_placement.cpp': 1,
    }, reason: 'the definition and one call');
    expect(
      _count(runner, 'ShowFirst();'),
      1,
      reason: 'ShowFirst decides once a run whether it is kept',
    );

    // A maximize on the same monitor changes the flag and not the frame:
    // compared on the frame alone, it would not be written until the frame
    // next changed.
    _at(placement, 'a.maximized == b.maximized', _placementSource);

    // Neither set until something sets it. Remembering from the start, the
    // setup window would be saved while Dart sizes it, before its first
    // frame; dragging from the start, nothing would be saved before the
    // first drag ends.
    final header = _codeOnly(_read(_flutterWindowHeader));
    _at(header, 'bool remember_ = false;', _flutterWindowHeader);
    _at(header, 'bool dragging_ = false;', _flutterWindowHeader);
  });

  // The Windows guards in this file assume window_manager 0.5's Windows
  // plugin: it sees the runner's messages through HandleTopLevelWindowProc,
  // answers WM_EXITSIZEMOVE there, and clears WS_THICKFRAME in
  // setResizable. 0.6 has no Windows plugin; it works through nativeapi,
  // which hooks the window procedure and so sees every message before
  // MessageHandler does, and the order checked here stops being the one
  // that matters. An upgrade is the moment to read them again.
  test('window_manager is still the line these guards were written for', () {
    final entry = RegExp(
      r'\n  window_manager:\n(?:    .*\n)*?    version: "([^"]+)"',
    ).firstMatch(_read('pubspec.lock'));
    expect(entry, isNotNull, reason: 'no window_manager in pubspec.lock');
    expect(
      entry!.group(1),
      startsWith('0.5.'),
      reason:
          'window_manager moved off 0.5: check that $_flutterWindow still '
          'sees WM_ENTERSIZEMOVE, WM_EXITSIZEMOVE and WM_WINDOWPOSCHANGED, '
          'and that setResizable still clears WS_THICKFRAME, then update '
          'this guard',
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
    // Renamed, every Mac forgets where its window was.
    _at(
      source,
      'frameName: NSWindow.FrameAutosaveName = "MainWindow"',
      _macWindow,
    );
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
