// What a clean-up of a user dictionary takes out, kept across launches.
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/tools/key_dicts/clean_up_settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues(const {}));

  test('duplicates and not the system keys, until chosen otherwise', () async {
    final settings = KeyDictCleanUpSettings();
    await settings.load();
    expect(settings.duplicates, isTrue);
    expect(settings.inSystem, isFalse);
  });

  test('a choice is there at the next launch', () async {
    await KeyDictCleanUpSettings().remember(duplicates: false, inSystem: true);

    final next = KeyDictCleanUpSettings();
    await next.load();
    expect(next.duplicates, isFalse);
    expect(next.inSystem, isTrue);
  });

  test('a read that lands after a choice does not take it back', () async {
    SharedPreferences.setMockInitialValues(const {
      'key_dicts.clean_up_duplicates': true,
      'key_dicts.clean_up_in_system': false,
    });
    final settings = KeyDictCleanUpSettings();
    final reading = settings.load();
    await settings.remember(duplicates: false, inSystem: true);
    await reading;

    expect(settings.duplicates, isFalse);
    expect(settings.inSystem, isTrue);
  });
}
