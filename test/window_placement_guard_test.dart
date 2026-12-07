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
///
/// What the compiler does hold is left to it: only the keeper in
/// `window_placement.cpp` can reach the registry write, and only a window
/// `ShowFirst` gives a keeper is kept.

const _placementHeader = 'windows/runner/window_placement.h';
const _placementSource = 'windows/runner/window_placement.cpp';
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

/// The code of a source file, or of one function in it, that names the file
/// in every failure.
class _Code {
  _Code(this.path, {bool pascal = false})
    : text = _codeOnly(_read(path), pascal: pascal);

  _Code._piece(this.path, this.text);

  final String path;
  final String text;

  /// Where [needle] is, failing the test when it is not there.
  int at(String needle, {String? reason}) {
    final at = text.indexOf(needle);
    expect(
      at,
      isNot(-1),
      reason: reason ?? '$path no longer contains `$needle`',
    );
    return at;
  }

  int count(String needle) => needle.allMatches(text).length;

  /// The function [signature] opens, up to the brace that closes its body.
  ///
  /// Counted brace by brace rather than cut at the next `}` that starts a
  /// line: a body emptied to `{}` would otherwise run on into the next
  /// function, and a call found there would pass for its own.
  _Code function(String signature) {
    final start = at(signature);
    final open = text.indexOf('{', start);
    expect(open, isNot(-1), reason: 'no body to `$signature` in $path');
    var depth = 0;
    for (var i = open; i < text.length; i++) {
      if (text[i] == '{') depth++;
      if (text[i] == '}' && --depth == 0) {
        return _Code._piece(path, text.substring(start, i + 1));
      }
    }
    fail('no end to `$signature` in $path');
  }
}

void main() {
  test('the uninstaller deletes the key the runner writes', () {
    final match = RegExp(r'kWindowPlacementKey\[\]\s*=\s*L"([^"]+)"')
        .firstMatch(_Code(_placementHeader).text);
    expect(
      match,
      isNotNull,
      reason:
          'no kWindowPlacementKey found in $_placementHeader, so the key '
          'was never read - fix this guard before trusting it',
    );
    // A C++ literal doubles its backslashes; Inno's Pascal does not.
    final key = match!.group(1)!.replaceAll(r'\\', r'\');

    final installer = _Code(_installer, pascal: true).text;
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
      tail.allMatches(installer).length,
      "'$key'".allMatches(body).length,
      reason:
          '$tail is named in $_installer other than as the key inside '
          'DeleteAppData',
    );
  });

  test('the end of a drag is seen before window_manager answers it', () {
    final handler = _Code(_flutterWindow)
        .function('FlutterWindow::MessageHandler(');
    // window_manager answers WM_EXITSIZEMOVE itself and the message goes no
    // further, so a keeper that saw it after would never see a drag end.
    expect(
      handler.at('placement_->OnMessage(hwnd, message);'),
      lessThan(handler.at('HandleTopLevelWindowProc(')),
      reason:
          'in $_flutterWindow, the keeper has to see each message before '
          'HandleTopLevelWindowProc, which ends WM_EXITSIZEMOVE',
    );
  });

  test('the keeper saves each change once a drag settles', () {
    final placement = _Code(_placementSource);
    // A window shown maximized reports no other frame until it is restored,
    // so without the frame it had before, a run that starts and ends
    // maximized saves an empty frame, and the next opens at the default.
    placement
        .function('WindowPlacementKeeper::WindowPlacementKeeper(')
        .at('GetWindowRect(hwnd, &restored_frame_);');

    final onMessage = placement.function(
      'void WindowPlacementKeeper::OnMessage(',
    );
    // The frame is followed during a drag too; only the write waits for it
    // to stop. Returned from first, the end of a drag would save the frame
    // from before it.
    expect(
      onMessage.at('GetWindowRect(hwnd, &restored_frame_);'),
      lessThan(onMessage.at('if (dragging_)')),
    );
    // The end of a drag lets the saves after it through: left set, nothing
    // but drags would be saved after the first one - not a maximize.
    final exit = onMessage.at('case WM_EXITSIZEMOVE:');
    final reset = onMessage.at('dragging_ = false;');
    expect(exit, lessThan(reset));
    expect(reset, lessThan(onMessage.at('case WM_WINDOWPOSCHANGED:')));
    // A maximized window carried to another monitor takes its frame along.
    onMessage.at('OntoMonitorOf(hwnd, restored_frame_)');
    // A write the registry refused is not taken for one it kept, so the
    // next change tries again - which it can only while Save reports what the
    // registry said.
    expect(
      onMessage.at('if (Save(placement))'),
      lessThan(onMessage.at('saved_ = placement;')),
    );
    placement.function('bool Save(').at(') == ERROR_SUCCESS;');

    final header = _Code(_placementHeader);
    // A maximize on the same monitor changes the flag and not the frame:
    // compared on the frame alone, it would not be written until the frame
    // next changed.
    header.at('maximized == other.maximized');
    // Dragging from the start, nothing would be saved before the first drag
    // ends.
    header.at('bool dragging_ = false;');
  });

  // The Windows guards in this file assume window_manager 0.5's Windows
  // plugin: it sees the runner's messages through HandleTopLevelWindowProc,
  // answers WM_EXITSIZEMOVE there, and clears WS_THICKFRAME in setResizable
  // (and in setFullScreen, so a window made fullscreen before its first frame
  // would not be kept either). 0.6 has no Windows plugin; it works through
  // nativeapi, which hooks the window procedure and so sees every message
  // before MessageHandler does, and the order checked here stops being the one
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

  test('the runner creates the window where the last run left it', () {
    final main = _Code(_runnerMain);
    main.at('LoadWindowPlacement()');
    main.at('FlutterWindow window(project, saved && saved->maximized)');
    main.at('window.Create(L"qUnleashed", saved->frame)');
  });

  test('only a window the user can resize is kept', () {
    final runner = _Code(_flutterWindow);
    // The flutter template's own `this->Show()` here would show the window
    // the same way every time, and keep nothing.
    runner.function('bool FlutterWindow::OnCreate()').at('this->ShowFirst();');
    expect(
      runner.count('ShowFirst();'),
      1,
      reason: 'ShowFirst decides once a run whether it is kept',
    );
    expect(
      runner.count('emplace('),
      1,
      reason: 'only ShowFirst gives $_flutterWindow a keeper',
    );

    final showFirst = runner.function('void FlutterWindow::ShowFirst()');
    // Decided once, when the window is first shown: the window "Just run"
    // hands to the app is resizable again, at the default size, and kept it
    // would move the installed app there too.
    final decide = showFirst.at('if (HasResizableFrame(GetHandle()))');
    final keep = showFirst.at('placement_.emplace(GetHandle());');
    expect(decide, lessThan(keep));
    // Before the window is shown: a keeper made after a maximized show
    // starts from the maximized frame, and Restore would come back to it.
    expect(keep, lessThan(showFirst.at('SW_SHOWMAXIMIZED')));
    showFirst.at('start_maximized_ && placement_');

    // A window the user cannot resize is how the runner tells the setup,
    // update and uninstall windows from the app's: it keeps nothing for them,
    // and does not show them maximized when the app was left maximized.
    _Code(_setupWindow)
        .function('Future<void> fitWindowToSetup() async {')
        .at(
          'setResizable(false)',
          reason:
              'fitWindowToSetup no longer makes the window fixed, so the '
              "Windows runner would keep the setup window as the app's and "
              'maximize it when the app was left maximized',
        );
  });

  test('macOS reads the kept frame back before it names it', () {
    final mac = _Code(_macWindow);
    final xib = mac.at('self.setFrame(windowFrame');
    // Renamed, every Mac forgets where its window was.
    mac.at('frameName: NSWindow.FrameAutosaveName = "MainWindow"');
    // Both under the one name: read back from one and kept under another,
    // nothing kept is ever read.
    final read = mac.at('setFrameUsingName(MainFlutterWindow.frameName)');
    final name = mac.at('setFrameAutosaveName(MainFlutterWindow.frameName)');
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
