// System back in the infrared library: up a folder, or out of a search, and
// only then out of the library.
//
// The page's `PopScope` read the controller in the state's own `build`, which
// nothing rebuilds when the folder or the search moves, so `canPop` kept the
// value it had at the root with no search - `true` - and back closed the
// library from any folder and over any search. The arrow in the app bar still
// went up a folder, which is why it read as working. #561.
import 'dart:async';

import 'package:flipperlib/flipperlib.dart' show FlipperClient;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/devices/controllers/device.dart';
import 'package:qunleashed/pages/tools/infrared/api.dart';
import 'package:qunleashed/pages/tools/infrared/controller.dart';
import 'package:qunleashed/pages/tools/infrared/models.dart';
import 'package:qunleashed/pages/tools/infrared/page.dart';

import 'archive_fakes.dart';
import 'firmware_fixture.dart';

void main() {
  setUp(resetFirmwareState);

  NavigatorState navigator(WidgetTester tester) =>
      tester.state<NavigatorState>(find.byType(Navigator));

  /// The app bar's title at the root, and the only place this text is drawn:
  /// inside a folder the title is the folder's name.
  final atRoot = find.text('Flipper-IRDB');

  /// The library pushed over another page, as the categories page pushes it,
  /// listing [_Library].
  Future<DeviceController> pushLibrary(WidgetTester tester) async {
    final (device, client) = mountedDevice();
    await tester.pumpWidget(wrapWithDevice(const SizedBox.expand(), device));
    unawaited(
      navigator(tester).push(
        MaterialPageRoute<void>(
          builder: (_) =>
              IrLibPage(client: client, controller: _Controller(client)),
        ),
      ),
    );
    await settle(tester);
    expect(find.text('TVs'), findsOneWidget, reason: 'the root did not list');
    return device;
  }

  testWidgets('back in a folder goes up to the root, and only there closes '
      'the library', (tester) async {
    final device = await pushLibrary(tester);
    await tester.tap(find.text('TVs'));
    await settle(tester);
    expect(find.text('Sony.ir'), findsOneWidget, reason: 'TVs did not open');

    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(
      navigator(tester).canPop(),
      isTrue,
      reason: 'back closed the library from a folder',
    );
    expect(atRoot, findsOneWidget, reason: 'back is the step up');
    expect(find.text('Sony.ir'), findsNothing, reason: 'back is the step up');

    await tester.binding.handlePopRoute();
    await settle(tester);
    // The route, not the page: the page is on screen until the route's exit
    // has run, and how long that takes is not what this is about.
    expect(
      navigator(tester).canPop(),
      isFalse,
      reason: 'back at the root kept the library',
    );

    await closeDevice(tester, device);
  });

  testWidgets('back with a search up clears it, and only then closes the '
      'library', (tester) async {
    final device = await pushLibrary(tester);
    final search = find.byType(TextField);
    await tester.enterText(search, 'sony');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await settle(tester);
    expect(find.text('Sony.ir'), findsOneWidget, reason: 'nothing was found');

    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(
      navigator(tester).canPop(),
      isTrue,
      reason: 'back closed the library over a search',
    );
    expect(
      tester.widget<TextField>(search).controller!.text,
      isEmpty,
      reason: 'back left the search in its field',
    );
    expect(find.text('TVs'), findsOneWidget, reason: 'the listing is back');

    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(
      navigator(tester).canPop(),
      isFalse,
      reason: 'back with no search kept the library',
    );

    await closeDevice(tester, device);
  });

  // The order of the two steps: a search started inside a folder is the
  // nearer one, so back clears it and leaves the folder where it was.
  testWidgets('back with a search up inside a folder clears the search and '
      'keeps the folder', (tester) async {
    final device = await pushLibrary(tester);
    await tester.tap(find.text('TVs'));
    await settle(tester);
    final search = find.byType(TextField);
    await tester.enterText(search, 'sony');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await settle(tester);
    // The results' header, not the remote: the folder lists `Sony.ir` too.
    final results = find.text('1 result for "sony"');
    expect(results, findsOneWidget, reason: 'nothing was found');

    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(
      navigator(tester).canPop(),
      isTrue,
      reason: 'back closed the library over a search',
    );
    expect(results, findsNothing, reason: 'back left the results up');
    expect(
      tester.widget<TextField>(search).controller!.text,
      isEmpty,
      reason: 'back left the search in its field',
    );
    expect(atRoot, findsNothing, reason: 'back went up past the search');
    expect(find.text('Sony.ir'), findsOneWidget, reason: 'TVs is listed');

    await closeDevice(tester, device);
  });
}

final _remote = IrEntry(
  name: 'Sony.ir',
  path: 'TVs/Sony.ir',
  type: IrEntryType.file,
);

/// A library of one folder, `TVs`, holding one remote, read from neither the
/// network nor the disk.
class _Library implements IrLibApi {
  @override
  Future<List<IrEntry>> listDir(String path) async => switch (path) {
    '' => [IrEntry(name: 'TVs', path: 'TVs', type: IrEntryType.dir)],
    'TVs' => [_remote],
    _ => const [],
  };

  @override
  Future<({List<IrEntry> entries, bool complete})> searchAllIrFiles({
    required String query,
    required void Function(int found, String currentPath) onProgress,
    int maxResults = 200,
  }) async => (entries: [_remote], complete: true);

  @override
  void close() {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The controller over [_Library], started without the settings or the disk:
/// `initialize` reads both, and builds a real [IrLibApi] in place of
/// [_Library].
class _Controller extends IrLibController {
  _Controller(FlipperClient client) : super(client: client, api: _Library());

  @override
  Future<void> initialize() => openPath('');
}
