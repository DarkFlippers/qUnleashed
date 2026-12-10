// The gate's real set-up, against the library's own contexts. #637.
//
// `drag_and_drop_gate_test.dart` replaces the set-up with a fake, so nothing
// there would notice `_contexts` asking for nothing, or a library change that
// stopped handing the failure back. This refuses the engine handle the drop
// context asks irondash for first - where the Windows machines behind
// QUNLEASHED-38 fail - and the refusal has to come back through `guarded`.
//
// A file of its own: the library keeps the half-built drop context for the
// rest of the isolate, so any later case here that built a drop region would
// be handed it.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/archive/widgets/drag_and_drop_gate.dart';
import 'package:qunleashed/pages/archive/widgets/drag_source.dart';
import 'package:qunleashed/pages/archive/widgets/drop_region.dart';
import 'package:qunleashed/services/guarded.dart';
import 'package:qunleashed/theme/theme.dart';
import 'package:super_drag_and_drop/super_drag_and_drop.dart';

import 'quiet_log.dart';

void main() {
  testWidgets('a refused drop context is reported under the label, and '
      'nothing is wrapped', (tester) async {
    final reported = <String>[];
    guardedFailureSink = (what, verb, error, stack) => reported.add(what);
    addTearDown(() => guardedFailureSink = null);
    const engine = MethodChannel('dev.irondash.engine_context');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      engine,
      (_) async =>
          throw PlatformException(code: 'error', message: 'invalid thread'),
    );
    addTearDown(() => messenger.setMockMethodCallHandler(engine, null));
    // The real contexts, not asked yet.
    debugResetDragAndDrop();

    await quietlyAsync(() async {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.dark, const Color(0xFFCC241D)),
          home: Material(
            child: Column(
              children: [
                Expanded(
                  child: FileDropRegion(
                    label: 'Drop here',
                    onFiles: (_, _) {},
                    child: const SizedBox.expand(),
                  ),
                ),
                const FileDragSource(
                  file: DragFile(
                    id: '/ext/a.nfc',
                    name: 'a.nfc',
                    localPath: 'a.nfc',
                  ),
                  child: Text('a.nfc'),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump();
    });

    expect(reported, ['[FileManager] set up drag and drop']);
    expect(find.byType(DropRegion), findsNothing);
    expect(find.byType(DraggableWidget), findsNothing);
  });
}
