import 'dart:convert';

const int _kSampleSize = 8192;
const double _kControlRatio = 0.03;

/// The text in [bytes], or null when they are not text, so the page can open
/// them in the hex table instead.
///
/// Control characters are counted at the start only. UTF-8 is checked in the
/// whole file: the text editor would show a byte that is not UTF-8 as `U+FFFD`,
/// and Save would write that into the file.
String? textIn(List<int> bytes) {
  final sample = bytes.take(_kSampleSize);
  var control = 0;
  for (final byte in sample) {
    if (byte == 0x00) return null;
    if (byte == 0x7f || (byte < 0x20 && !_isTextControl(byte))) control++;
  }
  if (control > sample.length * _kControlRatio) return null;
  try {
    return utf8.decode(bytes);
  } on FormatException {
    return null;
  }
}

bool _isTextControl(int byte) =>
    byte == 0x09 ||
    byte == 0x0a ||
    byte == 0x0b ||
    byte == 0x0c ||
    byte == 0x0d ||
    byte == 0x1b;
