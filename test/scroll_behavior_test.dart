// Android's stretch at the end of a list, and why there is none while the
// screen is recorded: `AppScrollBehavior`. ADR 0013 §6.4.
//
// The leak itself cannot be made here. A test has no shaders, so Flutter
// stretches with a `Transform`, which the masks do follow; what is pinned is
// that nothing stretches at all.
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/services/servers.dart';
import 'package:qunleashed/app/app.dart';
import 'package:qunleashed/app/scroll_behavior.dart';
import 'package:qunleashed/components/screen_recording.dart';
import 'package:qunleashed/pages/devices/controllers/device.dart';
import 'package:qunleashed/services/location/position_feed.dart';
import 'package:qunleashed/services/permissions/center.dart';
import 'package:qunleashed/services/telemetry/settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'diagnostics_prefs.dart';
import 'firmware_fixture.dart';
import 'ratchet.dart';

/// Counts the lives its state has had.
class _Row extends StatefulWidget {
  const _Row({required this.onInit});

  final VoidCallback onInit;

  @override
  State<_Row> createState() => _RowState();
}

class _RowState extends State<_Row> {
  @override
  void initState() {
    super.initState();
    widget.onInit();
  }

  @override
  Widget build(BuildContext context) => const SizedBox(height: 100);
}

Widget _list({
  required bool recording,
  TargetPlatform platform = TargetPlatform.android,
  VoidCallback? onInit,
}) => MaterialApp(
  theme: ThemeData(platform: platform),
  scrollBehavior: const AppScrollBehavior(),
  builder: (_, child) => ScreenRecording(on: recording, child: child!),
  home: ListView(
    children: [for (var i = 0; i < 20; i++) _Row(onInit: onInit ?? () {})],
  ),
);

/// How far a list pulled down past its top is stretched, the finger still on
/// it.
Future<double> _pull(WidgetTester tester) async {
  final finger = await tester.startGesture(
    tester.getCenter(find.byType(ListView)),
  );
  for (var i = 0; i < 6; i++) {
    await finger.moveBy(const Offset(0, 40));
    await tester.pump(const Duration(milliseconds: 50));
  }
  final stretch = tester
      .widget<StretchEffect>(find.byType(StretchEffect))
      .stretchStrength;
  await finger.up();
  await tester.pumpAndSettle();
  return stretch;
}

void main() {
  testWidgets('a list stretches as usual while nothing is recorded', (
    tester,
  ) async {
    await tester.pumpWidget(_list(recording: false));
    expect(await _pull(tester), isPositive);
  });

  testWidgets('and stays where it is laid out while the screen is', (
    tester,
  ) async {
    await tester.pumpWidget(_list(recording: true));
    expect(await _pull(tester), 0);
  });

  testWidgets('the switch does not build the lists from nothing', (
    tester,
  ) async {
    var lives = 0;
    await tester.pumpWidget(_list(recording: false, onInit: () => lives++));
    final before = lives;
    await tester.pumpWidget(_list(recording: true, onInit: () => lives++));
    await tester.pump();

    expect(lives, before);
    expect(await _pull(tester), 0);
  });

  testWidgets('an iPhone gets no indicator, as from Material', (tester) async {
    await tester.pumpWidget(
      _list(recording: false, platform: TargetPlatform.iOS),
    );
    expect(find.byType(StretchEffect), findsNothing);
  });

  group('the app', () {
    setUp(resetFirmwareState);

    Future<(DiagnosticsSettings, DeviceController)> pumpApp(
      WidgetTester tester,
      Map<String, Object> stored,
    ) async {
      SharedPreferences.setMockInitialValues(stored);
      final settings = DiagnosticsSettings();
      await settings.load();
      addTearDown(settings.dispose);
      final (device, client) = mountedDevice();
      await tester.pumpWidget(
        QUnleashedApp(
          client: client,
          diagnostics: settings,
          permissions: PermissionCenter(),
          positions: PositionFeed(),
          servers: ServerSettings(),
          device: device,
        ),
      );
      await tester.pump();
      return (settings, device);
    }

    bool recording(WidgetTester tester) =>
        ScreenRecording.of(tester.element(find.byType(Scrollable).first));

    testWidgets('is told that the screen is recorded', (tester) async {
      final (_, device) = await pumpApp(tester, answeredYes);
      expect(recording(tester), isTrue);
      expect(
        tester.widget<MaterialApp>(find.byType(MaterialApp)).scrollBehavior,
        isA<AppScrollBehavior>(),
      );
      await closeDevice(tester, device);
    });

    // As it goes on the first launch: the app is up when the question is
    // answered.
    testWidgets('and when that begins and ends', (tester) async {
      final (settings, device) = await pumpApp(tester, answeredNo);
      expect(recording(tester), isFalse);

      await settings.setShareLogs(true);
      await settings.setShareReplay(true);
      await tester.pump();
      expect(recording(tester), isTrue);

      await settings.setShareReplay(false);
      await tester.pump();
      expect(recording(tester), isFalse);
      await closeDevice(tester, device);
    });
  });

  test('no list starts from another behaviour than the app\'s', () {
    // One that extends Material's stretches whatever the app decides. The
    // frames of Pixel Draw did.
    final sites = countAcrossLib(_otherBehaviours).sites;
    expect(sites.keys, ['app'], reason: '$sites');
    expect(sites['app'], everyElement(contains('app/scroll_behavior.dart')));
  });

  test('which it would find in each of its spellings', () {
    for (final source in [
      'class A extends MaterialScrollBehavior {}',
      'class A extends ScrollBehavior {}',
      'final a = PageView(scrollBehavior: const MaterialScrollBehavior());',
      'final a = ScrollConfiguration(behavior: ScrollBehavior());',
      'final a = StretchingOverscrollIndicator(child: b);',
    ]) {
      expect(
        _otherBehaviours(parseUnit(source), 'lib/pages/x.dart'),
        hasLength(1),
        reason: source,
      );
    }
    expect(
      _otherBehaviours(
        parseUnit('final a = ScrollConfiguration.of(c).copyWith();'),
        'lib/pages/x.dart',
      ),
      isEmpty,
    );
  });
}

/// Where [unit] starts from Flutter's scrolling instead of the app's.
List<int> _otherBehaviours(CompilationUnit unit, String path) {
  final visitor = _BehaviourVisitor(unit);
  unit.visitChildren(visitor);
  return visitor.lines;
}

class _BehaviourVisitor extends RecursiveAstVisitor<void> {
  _BehaviourVisitor(this.unit);

  final CompilationUnit unit;
  final List<int> lines = [];

  static const _names = {
    'ScrollBehavior',
    'MaterialScrollBehavior',
    'CupertinoScrollBehavior',
    'StretchingOverscrollIndicator',
  };

  void _take(String name, AstNode node) {
    if (_names.contains(name)) {
      lines.add(unit.lineInfo.getLocation(node.offset).lineNumber);
    }
  }

  @override
  void visitExtendsClause(ExtendsClause node) =>
      _take(node.superclass.name.lexeme, node);

  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (node.target == null) _take(node.methodName.name, node);
    super.visitMethodInvocation(node);
  }

  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    _take(node.constructorName.type.name.lexeme, node);
    super.visitInstanceCreationExpression(node);
  }
}
