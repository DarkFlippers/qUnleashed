// Holds the Android USB filter to the ids flipperlib takes for a Flipper.
// `device_filter.xml`'s own comment says why it once matched more (#641).
//
// Nothing else checks what the file matches: `flutter analyze` does not read
// Android resources, an Android build only checks that the file compiles, and
// the wrong prompt shows only on a phone with something else plugged in.
//
// The DFU ids are the Dart ones the desktop path uses; Android decides DFU in
// Kotlin (`FlipperlibPlugin.isDfu`), with the same values.
import 'dart:io';

import 'package:flipperlib/flipperlib.dart'
    show stmDfuProductId, stmDfuVendorId;
import 'package:flipperlib/src/transport/usb/platform.dart' show UsbPlatform;
import 'package:flutter_test/flutter_test.dart';

const _filterPath = 'android/app/src/main/res/xml/device_filter.xml';

void main() {
  test('the entries are the Flipper and its DFU bootloader, by number', () {
    final entries = _usbDevices(File(_filterPath).readAsStringSync());

    expect(entries.map(_ids).toSet(), {
      (UsbPlatform.flipperVid, UsbPlatform.flipperPid),
      (stmDfuVendorId, stmDfuProductId),
    }, reason: entries.join('\n'));
  });
}

/// Every `<usb-device ...>` element, comments removed first so that one
/// commented out is not read as live.
List<String> _usbDevices(String xml) =>
    RegExp(r'<usb-device\b[^>]*>')
        .allMatches(xml.replaceAll(RegExp(r'<!--.*?-->', dotAll: true), ''))
        .map((m) => m[0]!)
        .toList();

/// The entry's vendor and product ids, null where one is missing or is not
/// plain decimal digits. A null fails the comparison on purpose: Android skips
/// an id it cannot parse, and a skipped id matches every vendor or product -
/// a class-only entry, `vendor-id=""` and `vendor-id=" 1155"` all widen the
/// filter, which is what #641 was. Hex, which Android also accepts, is refused
/// too, to keep the file to one spelling.
(int?, int?) _ids(String entry) {
  int? attribute(String name) {
    final digits = RegExp('$name="(\\d+)"').firstMatch(entry)?[1];
    return digits == null ? null : int.parse(digits);
  }

  return (attribute('vendor-id'), attribute('product-id'));
}
