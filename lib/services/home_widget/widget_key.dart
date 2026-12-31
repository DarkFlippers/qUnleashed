import '../../components/archive/category.dart';
import '../../components/archive/ir_buttons.dart';
import '../../components/archive/models/key.dart';
import '../../components/archive/subghz_protocols.dart';

/// The one file a home-screen widget stands for: enough to launch it over RPC
/// without the archive (which a cold isolate never loads).
class WidgetKey {
  const WidgetKey({
    required this.name,
    required this.category,
    required this.remotePath,
    required this.holdToSend,
    this.button,
  }) : assert((category == ArchiveCategory.infrared) == (button != null));

  final String name;
  final ArchiveCategory category;
  final String remotePath;
  final bool holdToSend;

  /// The button a tap sends: every infrared remote has one, and no other file.
  final IrButton? button;

  /// Whether a widget can send [key]: whether its app takes the file over RPC.
  ///
  /// Not [ArchiveKey.launchMethod], which is how the file opens from the
  /// archive. A remote and most Sub-GHz files open in their app there, for
  /// the user to press its buttons, and the same apps send them over RPC.
  static bool canSend(ArchiveKey key) =>
      !key.hasExtensionApp &&
      switch (key.category) {
        ArchiveCategory.nfc ||
        ArchiveCategory.rfid ||
        ArchiveCategory.ibutton ||
        ArchiveCategory.infrared => true,
        ArchiveCategory.subghz ||
        ArchiveCategory.wardriving => !isReceiveOnly(key.protocol),
        ArchiveCategory.badusb || ArchiveCategory.javascript => false,
      };

  factory WidgetKey.fromArchiveKey(ArchiveKey key, {IrButton? button}) =>
      WidgetKey(
        name: key.name,
        category: key.category,
        remotePath: key.remotePath,
        holdToSend: key.category.holdToSend,
        button: button,
      );

  static WidgetKey? fromMap(Map<Object?, Object?> map) {
    final name = map['name'];
    final category = map['category'];
    final remotePath = map['remotePath'];
    if (name is! String || category is! String || remotePath is! String) {
      return null;
    }
    ArchiveCategory? cat;
    for (final c in ArchiveCategory.values) {
      if (c.name == category) cat = c;
    }
    if (cat == null) return null;
    final buttonName = map['buttonName'];
    final buttonIndex = map['buttonIndex'];
    final button = cat == ArchiveCategory.infrared && buttonName is String
        ? IrButton(
            name: buttonName,
            index: buttonIndex is int ? buttonIndex : null,
          )
        : null;
    // Nothing says what to send, and the widget would only say it emulates.
    if (cat == ArchiveCategory.infrared && button == null) return null;
    return WidgetKey(
      name: name,
      category: cat,
      remotePath: remotePath,
      holdToSend: map['holdToSend'] == true,
      button: button,
    );
  }

  Map<String, Object> toMap() => {
    'name': name,
    'category': category.name,
    'remotePath': remotePath,
    'holdToSend': holdToSend,
    'buttonName': ?button?.name,
    'buttonIndex': ?button?.index,
  };

  /// The extension is not stored, and is read back off [remotePath]: rfid
  /// holds two, so the category's first is a guess there.
  ArchiveKey toArchiveKey() => ArchiveKey(
    name: name,
    category: category,
    state: ArchiveKeyState.synced,
    extension: category.matchExtension(remotePath),
    remotePath: remotePath,
  );
}
