// What a drop from another app hands the file manager, also when some of it
// cannot be read. QUNLEASHED-48.
//
// On Android a dropped file too large to load used to close the app. The fork
// now answers that read as a failure, and this is where a failure lands: the
// readable files go on, and the rest are counted for the page to report -
// `file_manager_drop_outcome_test.dart` covers what it says.
//
// Android's failure arrives through `getFile`: a dropped `content://` item
// offers its MIME type, not a URI list, so the region copies it to a scratch
// folder (`_materialize`) rather than taking a path (`_droppedPath`). Both are
// here.
import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/path.dart';
import 'package:qunleashed/pages/archive/widgets/drop_region.dart';
import 'package:qunleashed/services/storage/paths.dart';
import 'package:qunleashed/theme/theme.dart';
import 'package:super_clipboard/super_clipboard.dart';
import 'package:super_drag_and_drop/super_drag_and_drop.dart';

import 'archive_fakes.dart';
import 'documents_root_fakes.dart';

/// A dropped item, and what reading it produces.
class _Reader implements DataReader {
  _Reader._({
    this._uri,
    this._error,
    this._asFile = false,
    this._starts = true,
    this._after,
    this._file,
  });

  /// Offers a file URI, read as [uri].
  _Reader.uri(Uri? uri) : this._(uri: uri);

  /// Offers a file URI, read as [uri] once [after] completes.
  _Reader.slow(Uri uri, Future<void> after) : this._(uri: uri, after: after);

  /// Offers a file URI whose read fails with [error].
  _Reader.failing(Object error) : this._(error: error);

  /// Offers file content but no URI - an Android drop - whose read fails
  /// with [error], as the fork now answers one too large to load.
  _Reader.contentFailing(Object error) : this._(error: error, asFile: true);

  /// Offers file content but no URI, and it can be read.
  _Reader.content(String name, String body)
    : this._(asFile: true, file: _File(name, body));

  /// Offers a file URI, then starts no read when asked for it.
  _Reader.startsNothing() : this._(starts: false);

  final Uri? _uri;
  final Object? _error;
  final bool _asFile;
  final bool _starts;
  final Future<void>? _after;
  final _File? _file;

  @override
  bool canProvide(DataFormat format) => !_asFile && format == Formats.fileUri;

  @override
  ReadProgress? getValue<T extends Object>(
    ValueFormat<T> format,
    AsyncValueChanged<T?> onValue, {
    ValueChanged<Object>? onError,
  }) {
    if (!_starts) return null;
    // Answered after this returns, as the platform readers do. A throw from
    // onValue has nowhere to go but the zone, which is the shape of the hang
    // a `file:` URI with a query used to cause.
    scheduleMicrotask(() async {
      await _after;
      if (_error case final error?) {
        onError?.call(error);
      } else {
        onValue(_uri as T?);
      }
    });
    return _Progress();
  }

  @override
  ReadProgress? getFile(
    FileFormat? format,
    AsyncValueChanged<DataReaderFile> onFile, {
    ValueChanged<Object>? onError,
    bool allowVirtualFiles = true,
    bool synthesizeFilesFromURIs = true,
  }) {
    scheduleMicrotask(() {
      if (_file case final file?) {
        onFile(file);
      } else {
        onError?.call(_error!);
      }
    });
    return _Progress();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _File implements DataReaderFile {
  _File(this.fileName, this._body);

  @override
  final String fileName;
  final String _body;

  @override
  Stream<Uint8List> getStream() => Stream.value(utf8.encode(_body));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Progress implements ReadProgress {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Item extends DropItem {
  _Item(this.dataReader);

  @override
  final DataReader dataReader;

  @override
  Object? get localData => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Session extends DropSession {
  _Session(this.items);

  @override
  final List<DropItem> items;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  setUp(holdDragAndDropPlugin);

  Future<void> pumpRegion(
    WidgetTester tester,
    void Function(List<String>, int) onFiles,
  ) => tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(Brightness.dark, const Color(0xFFCC241D)),
      home: FileDropRegion(
        label: 'Drop here',
        onFiles: onFiles,
        child: const SizedBox.expand(),
      ),
    ),
  );

  /// Drops [readers] on a fresh region and returns every `onFiles` call.
  Future<List<(List<String>, int)>> drop(
    WidgetTester tester,
    List<DataReader> readers,
  ) async {
    final handed = <(List<String>, int)>[];
    await pumpRegion(
      tester,
      (paths, unreadable) => handed.add((paths, unreadable)),
    );
    final region = tester.widget<DropRegion>(find.byType(DropRegion));
    await region.onPerformDrop(
      PerformDropEvent(
        session: _Session([for (final r in readers) _Item(r)]),
        position: DropPosition(local: Offset.zero, global: Offset.zero),
        acceptedOperation: DropOperation.copy,
      ),
    );
    await tester.pump();
    return handed;
  }

  final readable = Uri.file('/tmp/notes.txt', windows: false);

  testWidgets('hands on what it read and counts what it could not', (
    tester,
  ) async {
    final handed = await drop(tester, [
      _Reader.uri(readable),
      // What the reader answers for a URI that is not a file - a link
      // dragged from a browser.
      _Reader.uri(null),
      _Reader.failing(StateError('No data for text/uri-list')),
      // toFilePath throws for a query. Uncaught, it left the drop waiting
      // for this item for good, and nothing was handed on at all. The fork's
      // decoder now rejects one; this is the region's own guard.
      _Reader.uri(Uri.parse('file:///tmp/notes.txt?x=1')),
      // A reader that starts nothing is counted at once, not waited on.
      _Reader.startsNothing(),
    ]);

    expect(handed, hasLength(1));
    expect(handed.single.$1, [readable.toFilePath()]);
    expect(handed.single.$2, 4);
  });

  testWidgets('a drop with nothing readable is still handed on', (
    tester,
  ) async {
    final handed = await drop(tester, [
      // The Android case: content, no URI, and a read the fork failed.
      _Reader.contentFailing(StateError('No data for application/zip')),
    ]);

    // Not dropped silently: the page is what says it could not be read.
    expect(handed, hasLength(1));
    expect(handed.single.$1, isEmpty);
    expect(handed.single.$2, 1);
  });

  // Both used to be copied to one path, at the same time. #861
  testWidgets('hands on both of two files with one name', (tester) async {
    useStubPathProvider(StubPathProvider(temporary: useTempRoot().path));
    final handed = await drop(tester, [
      _Reader.content('gate.sub', 'one'),
      _Reader.content('gate.sub', 'two'),
    ]);
    await runUntil(
      tester,
      () => handed.isNotEmpty,
      reason: 'both should be read',
    );

    final (paths, unreadable) = handed.single;
    expect(unreadable, 0);
    expect(paths.map((path) => Uri.file(path).pathSegments.last), [
      'gate.sub',
      'gate.sub',
    ]);
    expect(paths.map((path) => io.File(path).readAsStringSync()), [
      'one',
      'two',
    ]);
  });

  // The uninstall on Windows looks for them there.
  test(
    'files dropped at once have a folder each, in the one for them',
    () async {
      final root = useTempRoot();
      useStubPathProvider(StubPathProvider(temporary: root.path));

      final made = await Future.wait([
        for (var i = 0; i < 50; i++) droppedFilesDirectory(),
      ]);
      expect({for (final folder in made) folder.path}, hasLength(50));
      expect(
        {for (final folder in made) folder.parent.path},
        {
          pathJoin([root.path, kDroppedTempName]),
        },
      );
    },
  );

  testWidgets('counts what it has nowhere to copy to', (tester) async {
    useStubPathProvider(StubPathProvider());
    final handed = await drop(tester, [
      _Reader.uri(readable),
      _Reader.content('gate.sub', 'one'),
    ]);
    await runUntil(
      tester,
      () => handed.isNotEmpty,
      reason: 'it should still be handed on',
    );

    expect(handed.single.$1, [readable.toFilePath()]);
    expect(handed.single.$2, 1);
  });

  // The page's callback carries the folder on screen, and that may be another
  // one by the time a large file is read (#718).
  testWidgets('hands them to the callback there was at the drop', (
    tester,
  ) async {
    final read = Completer<void>();
    final handed = await drop(tester, [_Reader.slow(readable, read.future)]);
    expect(handed, isEmpty, reason: 'premise: still being read');

    final later = <String>[];
    await pumpRegion(tester, (paths, _) => later.addAll(paths));
    read.complete();
    await tester.pump();

    expect(handed.single.$1, [readable.toFilePath()]);
    expect(later, isEmpty);
  });
}
