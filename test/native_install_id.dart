// sentry-native's database folder, as the install ID tests need it - #698.
//
// Shared by `telemetry_install_id_test.dart`, which reads the folder directly,
// and `telemetry_lifecycle_test.dart`, which hands it to `Telemetry.start`.
import 'dart:io';

import 'documents_root_fakes.dart';

/// A UUID in the shape sentry-native 0.16.6 and 0.17.8 write on line 1 of
/// `installation_id` (`sentry__run_load_installation_id`).
const String nativeId = '0f8e2a4c-6b1d-4e3f-9a7b-5c2d1e0f3a4b';

/// The whole file as 0.16.6 and 0.17.8 write it: [nativeId], then the DSN's
/// public key.
const String nativeIdFile = '$nativeId\nabc123publickey\n';

/// A folder laid out as sentry-native's database for one test, holding
/// [contents] as its `installation_id`, or no such file when [contents] is
/// null.
String nativeDatabase(String? contents) {
  final dir = useTempRoot();
  if (contents != null) {
    File('${dir.path}/installation_id').writeAsStringSync(contents);
  }
  return dir.path;
}
