import Cocoa
import Darwin
import FlutterMacOS

class MainFlutterWindow: NSWindow {

  /// The name the window's frame is kept under between runs. Renamed, every
  /// Mac forgets where its window was.
  private static let frameName: NSWindow.FrameAutosaveName = "MainWindow"

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController(project: RendererDartProject())
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    // Where the last run left the window, read back and then named, which
    // has AppKit keep the frame in the app's defaults whenever it moves or
    // resizes. After the setFrame above, which would put the xib's frame back
    // over it, and before the window is first drawn, so nothing jumps.
    // test/window_placement_guard_test.dart holds the order. A false from
    // either is nothing kept yet, or a name another window holds.
    _ = self.setFrameUsingName(MainFlutterWindow.frameName)
    _ = self.setFrameAutosaveName(MainFlutterWindow.frameName)

    RegisterGeneratedPlugins(registry: flutterViewController)
    IncomingFiles.register(with: flutterViewController.registrar(forPlugin: "IncomingFiles"))

    super.awakeFromNib()
  }
}

/// Which renderer this Mac gets.
///
/// Flutter 3.47 made Impeller the macOS default. On
/// Intel Macs it tears transitions and draws stray atlas glyphs in place of
/// letters (seen on Ventura 13.7.8; upstream: flutter/flutter#191538, fixed on
/// main after 3.47). Intel Macs render with Skia, as every Mac did before 3.47;
/// Apple silicon keeps Impeller. Revisit on the next Flutter upgrade.
///
/// Only the renderer changes. `enableSDFs` is unconditional in the engine, so
/// `--impeller-use-sdfs=true` is still passed and is simply unused once Skia
/// is drawing; wide colour was already off on Intel, because the engine gates
/// it on `MTLGPUFamilyApple3` as well as on Impeller.
enum RendererPolicy {

  /// Flutter's own switch. When the Info.plist sets it, it decides on every
  /// Mac, so a build can still force either renderer.
  private static let infoPlistKey = "FLTEnableImpeller"

  static func impellerEnabled(infoPlistValue: Bool?, isAppleSilicon: Bool) -> Bool {
    infoPlistValue ?? isAppleSilicon
  }

  static func impellerEnabled() -> Bool {
    impellerEnabled(
      infoPlistValue: infoPlistValue(Bundle.main.object(forInfoDictionaryKey: infoPlistKey)),
      isAppleSilicon: isAppleSiliconHardware())
  }

  /// Read the way the engine reads it, with `boolValue`.
  static func infoPlistValue(_ raw: Any?) -> Bool? {
    switch raw {
    case let number as NSNumber: return number.boolValue
    case let string as NSString: return string.boolValue
    default: return nil
    }
  }

  /// The hardware, not the running slice: an x86_64 slice under Rosetta still
  /// draws on an Apple GPU. On an Intel Mac the key is missing or reads 0.
  static func isAppleSiliconHardware() -> Bool {
    var value: Int32 = 0
    var size = MemoryLayout<Int32>.size
    return sysctlbyname("hw.optional.arm64", &value, &size, nil, 0) == 0 && value == 1
  }
}

/// Hands the engine `RendererPolicy`'s choice, and the Unicode data a subclass
/// would otherwise lose.
///
/// Both getters are declared only in the engine's private
/// FlutterDartProject_Internal.h. Swift cannot see them there, hence no
/// `override`, but the engine reads them through Objective-C dispatch and gets
/// these.
///
/// Nothing runs RunnerTests: no job in `.github/workflows` invokes
/// `xcodebuild test`, and `flutter build macos` builds this target and not
/// that one. So the guard that actually fires on a Flutter upgrade is
/// `test/macos_renderer_guard_test.dart`, which pins the SDK version, the one
/// construction site above and both overrides; RunnerTests is a check for
/// whoever next opens Xcode. An engine that stops reading either selector is
/// caught by neither - only by the upgrade that guard forces someone to look
/// at.
final class RendererDartProject: FlutterDartProject {

  private let impellerEnabled: Bool

  init(impellerEnabled: Bool = RendererPolicy.impellerEnabled()) {
    self.impellerEnabled = impellerEnabled
    super.init(precompiledDartBundle: nil)
  }

  // The engine's own getter reads the Info.plist key, and a universal build has
  // one Info.plist for both architectures, so the key cannot choose per Mac.
  // The selector is spelled out, here and below, so renaming the Swift property
  // for style cannot silently stop overriding the engine's.
  @objc(enableImpeller) var enableImpeller: Bool { impellerEnabled }

  /// The Unicode data the engine breaks lines and finds words with.
  ///
  /// The engine's own getter looks in the bundle of `[self class]`, which for
  /// this subclass is the app, not FlutterMacOS.framework. It returns nil, the
  /// engine starts anyway, and long text breaks in the middle of a word on
  /// every Mac (#688). `.github/scripts/build/macos.sh` checks that the file is
  /// there.
  @objc(ICUDataPath) var icuDataPath: String? {
    Bundle(for: FlutterDartProject.self).path(forResource: "icudtl.dat", ofType: nil)
  }
}
