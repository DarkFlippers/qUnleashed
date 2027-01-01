// A catalog app that does not build is logged once. #357
//
// The build logs its own failure, so the install that asked for it must not
// log it again: that was a second report in Sentry.
import 'package:dartufbt/dartufbt.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/services/assembler/build_service.dart';

import 'install_engine_fakes.dart';
import 'kept_lines.dart';

void main() {
  setUp(recordKeptLines);

  /// What the install that ends in [failure] logged.
  Future<List<String>> keptBy(WidgetTester tester, Object failure) async {
    final engine = installEngine(
      InstallFlipper(),
      during: (_) => throw failure,
    );
    final done = installApp(engine, 'tool');
    // The failed app stays on screen for a moment.
    await tester.pump(const Duration(seconds: 10));
    expect(await done, isFalse, reason: 'premise: it did not install');
    return keptAbout('[InstallEngine]');
  }

  testWidgets('one the build logged is not logged again', (tester) async {
    expect(
      await keptBy(
        tester,
        const AssemblerBuildFailedException(
          'gcc failed with exit code 1',
          failure: FapBuildException('gcc failed with exit code 1'),
        ),
      ),
      isEmpty,
    );
  });

  // Nothing else logs these: a bundle with no manifest, and what the build
  // server or a download throws.
  for (final failure in [
    const AssemblerBuildFailedException('no manifest in the bundle'),
    StateError('the server is gone'),
  ]) {
    testWidgets('"$failure" is logged here', (tester) async {
      expect((await keptBy(tester, failure)).single, contains('$failure'));
    });
  }
}
