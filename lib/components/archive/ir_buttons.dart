import 'dart:convert';

/// One button of an `.ir` remote, as the Flipper is asked to send it.
class IrButton {
  const IrButton({required this.name, this.index});

  final String name;

  /// Its place in the file, set only when [name] would not find it: the
  /// firmware sends the first button of a name, so a later one of the same
  /// name is asked for by its place.
  ///
  /// Null otherwise, because a name still finds the button after the remote
  /// was edited and a place does not.
  final int? index;
}

/// The buttons the firmware would list for the `.ir` file in [bytes], in the
/// file's order. Empty for a file it would not open as a remote, which
/// includes the universal remotes' libraries.
///
/// Reads names as `infrared_remote_load` does: the whole line after `name: `,
/// trailing spaces included, since a press by name compares every byte. It
/// stops at the first empty name, and so does this.
List<IrButton> parseIrButtons(List<int> bytes) {
  final lines = utf8
      .decode(bytes, allowMalformed: true)
      .replaceAll('\r', '')
      .split('\n');
  if (!lines.any((l) => l.trimRight() == 'Filetype: IR signals file')) {
    return const [];
  }
  const key = 'name:';
  final seen = <String>{};
  final buttons = <IrButton>[];
  for (final line in lines) {
    if (!line.startsWith(key)) continue;
    // The firmware skips the colon and one more character, whatever it is.
    final name = line.length > key.length ? line.substring(key.length + 1) : '';
    if (name.isEmpty) break;
    // Bytes that are not UTF-8 cannot be sent back as they were.
    final findable = seen.add(name) && !name.contains('\uFFFD');
    buttons.add(IrButton(name: name, index: findable ? null : buttons.length));
  }
  return buttons;
}
