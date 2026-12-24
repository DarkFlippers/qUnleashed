/// What a user who has answered ADR 0013 §1's question has on the disk.
///
/// For `SharedPreferences.setMockInitialValues`. An empty store is a user who
/// has not been asked: nothing is reported, and an app pumped whole raises the
/// question over itself from its first frame - a window that takes every tap
/// and an animation `pumpAndSettle` never sees the end of. So a test that is
/// about something else starts from one of these.
library;

import 'package:shared_preferences/shared_preferences.dart';

/// Said no: no question on screen, and no reporting.
const Map<String, Object> answeredNo = {'diagnostics.consent': false};

/// Said yes, with the recording left on.
const Map<String, Object> answeredYes = {
  'diagnostics.consent': true,
  'diagnostics.record_screen': true,
};

/// Everything the store holds, by key.
Future<Map<String, Object?>> onDisk() async {
  final prefs = await SharedPreferences.getInstance();
  return {for (final key in prefs.getKeys()) key: prefs.get(key)};
}
