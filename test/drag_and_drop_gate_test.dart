// Drag and drop is set up once, under `guarded`, before any of its widgets
// are built - and left out where it cannot be. #637.
//
// On some Windows 11 machines the native drop context is refused with
// "invalid thread", and super_drag_and_drop sets its contexts up from a
// `void async` nothing awaits: three kinds of uncaught error, each reported as
// fatal (QUNLEASHED-37, -38 and -3C), and drag and drop that does nothing.
// Here the set-up is a fake; `drag_and_drop_set_up_test.dart` drives the real
// one.
import 'dart:async';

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

/// A counter that is still at its value if its state survived.
class _Counter extends StatefulWidget {
  const _Counter();

  @override
  State<_Counter> createState() => _CounterState();
}

class _CounterState extends State<_Counter> {
  int taps = 0;

  @override
  Widget build(BuildContext context) => GestureDetector(
    onTap: () => setState(() => taps++),
    child: Text('taps $taps'),
  );
}

void main() {
  late int setUps;
  late List<String> reported;

  /// The gate unanswered, with a set-up that fails when [fails].
  void platform({required bool fails}) {
    setUps = 0;
    debugResetDragAndDrop(
      platform: () async {
        setUps++;
        if (fails) {
          throw PlatformException(code: 'error', message: 'invalid thread');
        }
      },
    );
  }

  setUp(() {
    reported = [];
    guardedFailureSink = (what, verb, error, stack) => reported.add(what);
    addTearDown(() => guardedFailureSink = null);
  });

  Future<void> show(WidgetTester tester, Widget child) => tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(Brightness.dark, const Color(0xFFCC241D)),
      home: Material(child: child),
    ),
  );

  Widget region({Widget child = const _Counter()}) =>
      FileDropRegion(label: 'Drop here', onFiles: (_, _) {}, child: child);

  Widget source() => const FileDragSource(
    file: DragFile(id: '/ext/a.nfc', name: 'a.nfc', localPath: 'a.nfc'),
    child: Text('a.nfc'),
  );

  testWidgets('where it cannot be set up, nothing is wrapped and it is '
      'reported once, labelled', (tester) async {
    platform(fails: true);

    await quietlyAsync(() async {
      await show(
        tester,
        Column(
          children: [
            Expanded(child: region()),
            source(),
          ],
        ),
      );
      await tester.pump();
    });

    expect(find.byType(DropRegion), findsNothing);
    expect(find.byType(DragItemWidget), findsNothing);
    expect(find.byType(DraggableWidget), findsNothing);
    expect(find.text('taps 0'), findsOneWidget, reason: 'the page is there');
    expect(find.text('a.nfc'), findsOneWidget, reason: 'the row is there');
    expect(reported, ['[FileManager] set up drag and drop']);
  });

  testWidgets('it is asked once a run, however many widgets need it', (
    tester,
  ) async {
    platform(fails: true);

    await quietlyAsync(() async {
      await show(
        tester,
        Column(
          children: [
            Expanded(child: region()),
            source(),
          ],
        ),
      );
      await tester.pump();
      // A second page, built after the answer is in.
      await show(tester, region(child: const Text('second')));
      await tester.pump();
    });

    expect(setUps, 1);
    expect(reported, hasLength(1));
  });

  testWidgets('where it can, both are wrapped', (tester) async {
    platform(fails: false);

    await show(
      tester,
      Column(
        children: [
          Expanded(child: region()),
          source(),
        ],
      ),
    );
    expect(
      find.byType(DropRegion),
      findsNothing,
      reason: 'not in the frame built before the set-up answered',
    );
    await tester.pump();

    expect(find.byType(DropRegion), findsOneWidget);
    expect(find.byType(DragItemWidget), findsOneWidget);
    expect(reported, isEmpty);
  });

  testWidgets('what is inside keeps its state when it is wrapped', (
    tester,
  ) async {
    platform(fails: false);

    await show(tester, region());
    // On the bare tree, before the frame that wraps it.
    expect(find.byType(DropRegion), findsNothing);
    await tester.tap(find.text('taps 0'));
    await tester.pump();

    expect(find.byType(DropRegion), findsOneWidget);
    expect(find.text('taps 1'), findsOneWidget);
  });

  testWidgets('a page closed before the answer leaves it for the next one', (
    tester,
  ) async {
    final answer = Completer<void>();
    setUps = 0;
    debugResetDragAndDrop(
      platform: () {
        setUps++;
        return answer.future;
      },
    );

    await show(tester, region());
    // Closed while the set-up is still out.
    await show(tester, const SizedBox());
    answer.complete();
    await tester.pump();
    expect(reported, isEmpty, reason: 'a closed page is not a failed set-up');

    await show(tester, region(child: const Text('second')));
    expect(
      find.byType(DropRegion),
      findsOneWidget,
      reason: 'wrapped in its first frame: the answer is already in',
    );
    expect(setUps, 1);
  });
}
