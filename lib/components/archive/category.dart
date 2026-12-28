import 'package:flutter/material.dart';
import 'package:qunleashed/theme/colors/category.dart';

import '../../services/localization/l10n.dart';
import '../path.dart';
import 'launch.dart';

export 'launch.dart';

/// The app that opens a `.t5577` dump: an external .fap the firmware ships in
/// its SD card resources, so a Flipper without them does not have it.
///
/// Mirrors `T5577_APP_PATH` in the firmware's `lib/lfrfid/tools/t5577_file.h`;
/// change it when that changes.
const t5577AppPath = '/ext/apps/RFID/t5577.fap';

/// The app that runs a `.js` script: an external .fap since Unleashed
/// `unlshd-091`, which the loader no longer knows by a name. It is neither
/// built in nor one of the .faps the main menu or Settings lists, the only
/// ones the loader resolves a name for.
///
/// Mirrors the path the firmware's archive opens a script with
/// (`archive_scene_browser.c`) and `JS_RUNNER_APP` in
/// `loader_applications.c`; change it when those change.
const jsRunnerAppPath = '/ext/apps/assets/js_app.fap';

enum ArchiveCategory {
  nfc(
    flipperDirs: ['nfc'],
    extensions: ['nfc'],
    categoryColor: ArchiveCategoryColor.nfc,
    asset: 'assets/ic/fileformat/nfc.svg',
    flipperAppName: 'NFC',
    launch: LaunchConfig(defaultMethod: LaunchMethod.rpc),
    locationSupport: true,
  ),
  rfid(
    flipperDirs: ['lfrfid'],
    // A `.t5577` says what is in a T5577's silicon, where a `.rfid` says what
    // card a tag is - a T5577 set up as an EM4100 can be saved either way.
    // The firmware lists both in the 125 kHz Saved list and its archive tab,
    // and so does this.
    extensions: ['rfid', 't5577'],
    categoryColor: ArchiveCategoryColor.rfid,
    asset: 'assets/ic/fileformat/rfid.svg',
    flipperAppName: '125 kHz RFID',
    extensionApps: {'t5577': t5577AppPath},
    extensionAssets: {'t5577': 'assets/ic/fileformat/t5577.svg'},
    launch: LaunchConfig(defaultMethod: LaunchMethod.rpc),
    locationSupport: true,
  ),
  ibutton(
    flipperDirs: ['ibutton'],
    extensions: ['ibtn'],
    categoryColor: ArchiveCategoryColor.ibutton,
    asset: 'assets/ic/fileformat/ibutton.svg',
    flipperAppName: 'iButton',
    launch: LaunchConfig(defaultMethod: LaunchMethod.rpc),
    locationSupport: true,
  ),
  infrared(
    flipperDirs: ['infrared'],
    extensions: ['ir'],
    categoryColor: ArchiveCategoryColor.infrared,
    asset: 'assets/ic/fileformat/ir.svg',
    flipperAppName: 'Infrared',
    launch: LaunchConfig(defaultMethod: LaunchMethod.app),
    plottable: true,
  ),
  subghz(
    flipperDirs: ['subghz'],
    extensions: ['sub'],
    categoryColor: ArchiveCategoryColor.subghz,
    asset: 'assets/ic/fileformat/sub.svg',
    flipperAppName: 'Sub-GHz',
    launch: LaunchConfig(
      defaultMethod: LaunchMethod.app,
      rules: [
        LaunchRule(whenProtocol: 'RAW', method: LaunchMethod.rpc),
        LaunchRule(whenProtocol: 'BinRAW', method: LaunchMethod.rpc),
      ],
      holdToSend: true,
    ),
    locationSupport: true,
    plottable: true,
  ),
  wardriving(
    flipperDirs: ['subghz/wardriving'],
    extensions: ['sub'],
    categoryColor: ArchiveCategoryColor.wardriving,
    asset: 'assets/ic/fileformat/sub.svg',
    flipperAppName: 'Sub-GHz',
    launch: LaunchConfig(defaultMethod: LaunchMethod.rpc, holdToSend: true),
    locationSupport: true,
    plottable: true,
  ),
  badusb(
    flipperDirs: ['badusb', 'badkb'],
    extensions: ['txt'],
    categoryColor: ArchiveCategoryColor.badusb,
    asset: 'assets/ic/fileformat/badusb.svg',
    flipperAppName: 'Bad USB',
    launch: LaunchConfig(defaultMethod: LaunchMethod.app),
    ignoredFilePrefixes: ['demo_', 'install_qflipper_'],
  ),
  javascript(
    flipperDirs: ['apps/Scripts'],
    extensions: ['js'],
    categoryColor: ArchiveCategoryColor.javascript,
    asset: 'assets/ic/fileformat/js.svg',
    flipperAppName: jsRunnerAppPath,
    legacyAppName: 'JS Runner',
    launch: LaunchConfig(defaultMethod: LaunchMethod.app),
  );

  const ArchiveCategory({
    required this.flipperDirs,
    required this.extensions,
    required this.categoryColor,
    required this.asset,
    this.flipperAppName,
    this.legacyAppName,
    this.extensionApps = const <String, String>{},
    this.extensionAssets = const <String, String>{},
    this.launch = const LaunchConfig(),
    this.ignoredFilePrefixes = const <String>[],
    this.locationSupport = false,
    this.plottable = false,
  });

  final List<String> flipperDirs;
  final List<String> extensions;
  final ArchiveCategoryColor categoryColor;
  final String asset;

  /// The app this category's files open in, by the name or the launch path
  /// the firmware's own archive starts it by (`archive_get_flipper_app_name`
  /// in `archive_scene_browser.c`): a change there is a change here.
  final String? flipperAppName;

  /// The name a firmware that built the app in knows it by, when
  /// [flipperAppName] is a launch path: the app is started by this name when
  /// the Flipper refuses the path as an app it does not know. JS Runner was
  /// built in, with no .fap, before Unleashed `unlshd-091`.
  final String? legacyAppName;

  /// Extensions this category lists that its own app cannot load as a key,
  /// each with the app that opens them, by launch path.
  ///
  /// Such a file is handed to that app as its argument, the way the firmware's
  /// archive does it, and its launch method is never resolved from [launch]:
  /// the category's RPC scene expects one of the category's own files and
  /// would refuse it.
  final Map<String, String> extensionApps;

  /// Icons for the extensions that are not drawn as [asset]: a T5577 dump is
  /// a chip, not the card the rfid icon shows.
  final Map<String, String> extensionAssets;

  final LaunchConfig launch;

  final List<String> ignoredFilePrefixes;
  final bool locationSupport;
  final bool plottable;

  String get title => switch (this) {
    ArchiveCategory.nfc => l10n.categoryNfc,
    ArchiveCategory.rfid => l10n.categoryRfid,
    ArchiveCategory.ibutton => l10n.categoryIbutton,
    ArchiveCategory.infrared => l10n.categoryInfrared,
    ArchiveCategory.subghz => l10n.categorySubghz,
    ArchiveCategory.wardriving => l10n.categoryWardriving,
    ArchiveCategory.badusb => l10n.categoryBadusb,
    ArchiveCategory.javascript => l10n.categoryJavascript,
  };

  Color get color => categoryColor.color;

  String get itemNounPlural {
    switch (this) {
      case ArchiveCategory.infrared:
        return l10n.nounRemotes;
      case ArchiveCategory.badusb:
      case ArchiveCategory.javascript:
        return l10n.nounScripts;
      default:
        return l10n.nounKeys;
    }
  }

  bool get emulatable => flipperAppName != null && launch.canLaunch;
  bool get holdToSend => launch.holdToSend;
  String get extension => extensions.first;

  /// The icon a file with extension [ext] is drawn with.
  String assetFor(String ext) => extensionAssets[ext] ?? asset;

  /// Whether a file with extension [ext] opens in an app of its own
  /// ([extensionApps]) rather than in the category's.
  bool hasAppFor(String ext) => extensionApps.containsKey(ext);

  /// The app a file with extension [ext] opens in, by name or launch path.
  String? appFor(String ext) => extensionApps[ext] ?? flipperAppName;

  /// Primary directory: where new files are written, and what call sites that
  /// deal with a single directory keep using. Scans walk every [flipperDirs].
  String get flipperDir => flipperDirs.first;
  String get remoteDir => remoteDirOf(flipperDir);
  List<String> get remoteDirs => [for (final d in flipperDirs) remoteDirOf(d)];

  static String remoteDirOf(String flipperDir) => '/ext/$flipperDir';

  /// Whether a walk of [flipperDir] skips the folder at [relPath] in it. Every
  /// other folder is searched, at any depth.
  ///
  /// A folder that is another category's own is that category's to read, as
  /// `subghz/wardriving` is. Asked of [flipperDirs] rather than named a second
  /// time, so that no folder can end up in two categories or in none. #780. In
  /// any case, because the card has one folder for `Wardriving` and
  /// `wardriving`.
  static bool isIgnoredSubDir(String flipperDir, String relPath) {
    final name = basename(relPath);
    if (name == 'assets' || name.startsWith('_') || name.startsWith('.')) {
      return true;
    }
    final path = '$flipperDir/$relPath'.toLowerCase();
    return values.any(
      (c) => c.flipperDirs.any((dir) => dir.toLowerCase() == path),
    );
  }

  String? matchExtension(String fileName) {
    final lower = fileName.toLowerCase();
    for (final ext in extensions) {
      if (lower.endsWith('.$ext')) return ext;
    }
    return null;
  }

  bool isIgnoredFile(String fileName) {
    final lower = fileName.toLowerCase();
    for (final prefix in ignoredFilePrefixes) {
      if (lower.startsWith(prefix)) return true;
    }
    return false;
  }

  static ArchiveCategory? fromExtension(String ext) {
    final lower = ext.toLowerCase();
    for (final c in values) {
      if (c.extensions.contains(lower)) return c;
    }
    return null;
  }
}
