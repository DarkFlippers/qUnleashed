// What a drop from another app hands the file manager when some of it cannot
// be read. QUNLEASHED-48.
//
// On Android a dropped file too large to load used to close the app. The fork
// now answers that read as a failure, and this is where a failure lands: the
// readable files go on, and the rest are counted for the page to report -
// `file_manager_drop_outcome_test.dart` covers what it says.
//
// Android's failure arrives through `getFile`: a dropped `content://` item
// offers its MIME type, not a URI list, so the region copies it to the
// scratch folder (`_materialize`) rather than taking a path (`_droppedPath`).
// Both are here.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/file_drop_region.dart';
import 'package:qunleashed/theme/theme.dart';
import 'package:super_clipboard/super_clipboard.dart';
import 'package:super_drag_and_drop/super_drag_and_drop.dart';

/// A dropped item, and what reading it produces.
class _Reader implements DataReader {
  _Reader._({
    this._uri,
    this._error,
    this._asFile = false,
    this._starts = true,
    this._after,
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

  /// Offers a file URI, then starts no read when asked for it.
  _Reader.startsNothing() : this._(starts: false);

  final Uri? _uri;
  final Object? _error;
  final bool _asFile;
  final bool _starts;
  final Future<void>? _after;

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
    scheduleMicrotask(() => onError?.call(_error!));
    return _Progress();
  }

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

  testWidgets('draws the icon alone without a label, in the shape its '
      'consumer passes', (tester) async {
    // The firmware card drops the label - a paragraph would cover a card
    // this dense - but keeps the icon: it is what the user's eye looks for
    // while a file hovers, and a frame alone leaves them watching an outline
    // and wondering whether the drop landed. It traces the card's own shape
    // with overlayMargin and overlayRadius, so the outline lands on the
    // visible card rather than the region's bounds. The defaults stay the
    // archive page's: a frame slightly inside a screen-sized body, with its
    // label.
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.dark, const Color(0xFFCC241D)),
        home: FileDropRegion(
          label: null,
          onFiles: (paths, unreadable) {},
          overlayMargin: const EdgeInsets.symmetric(horizontal: 14),
          overlayRadius: 10,
          child: const SizedBox.expand(),
        ),
      ),
    );

    final frame = tester.widget<Container>(find.byType(Container));
    expect(frame.margin, const EdgeInsets.symmetric(horizontal: 14));
    expect(
      (frame.decoration as BoxDecoration).borderRadius,
      BorderRadius.circular(10),
    );
    // Icon alone: no paragraph over the dense child, and the icon is there.
    expect(find.byType(Icon), findsOneWidget);
    expect(find.text('Drop here'), findsNothing);
    expect(find.byType(Text), findsNothing);
  });
}
