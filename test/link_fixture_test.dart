// `settle()` is what some three hundred link-test waits stand on, and its
// check is what stops a test asserting that something did not happen from
// passing when nothing ran at all. #676. These pin that it fails when no
// reconcile ran while it waited, that it does not when one did, and that
// `forReconcile: false` checks nothing.
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/services/connection/link_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'link_fixture.dart';

/// The feed alone: nothing here dials.
class _Client with LinkFeedFake {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _Client client;
  late LinkService links;

  setUp(() async {
    SharedPreferences.setMockInitialValues(const {});
    await rewindDeviceSettings(usbAuto: false, bleAuto: false);
    client = _Client();
    links = linkServiceFor(client);
    addTearDown(() async {
      links.dispose();
      await client.close();
    });
    // Whatever the service does when it starts is not what these are about.
    await settle(forReconcile: false);
  });

  test('settle passes once a cable event has been reconciled', () async {
    client.plugged();
    await settle();
  });

  test('settle fails when no reconcile ran while it waited', () async {
    await expectLater(settle(), throwsA(isA<TestFailure>()));
  });

  test('settle(forReconcile: false) checks nothing', () async {
    await settle(forReconcile: false);
  });
}
