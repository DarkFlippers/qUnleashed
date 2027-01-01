import Cocoa
import FlutterMacOS

/// The files the app is asked to open, from Finder or the Dock, on their way to
/// Dart: the macOS half of `IncomingFiles` in
/// `lib/services/incoming_file/service.dart`. They wait here until Dart asks,
/// which on a start with a file is long after this.
///
/// `test/apple_incoming_files_test.dart` holds the names shared with Dart and
/// that the Xcode project builds this file. No job runs this code.
final class IncomingFiles: NSObject, FlutterPlugin {
  private let registrar: FlutterPluginRegistrar
  private let channel: FlutterMethodChannel
  private var paths: [String] = []

  private init(registrar: FlutterPluginRegistrar, channel: FlutterMethodChannel) {
    self.registrar = registrar
    self.channel = channel
  }

  /// Has to run before the app has finished launching: macOS hands over the
  /// files of a start before that, and once.
  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "qunleashed/incoming_file", binaryMessenger: registrar.messenger)
    let files = IncomingFiles(registrar: registrar, channel: channel)
    // The first keeps it alive, the second does not.
    registrar.addMethodCallDelegate(files, channel: channel)
    registrar.addApplicationDelegate(files)
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "take":
      result(paths.isEmpty ? nil : ["path": paths.removeFirst()])
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  // The selector is spelled out because the method is optional: under another
  // name it would compile, and never be called.
  @objc(handleOpenURLs:)
  func handleOpen(_ urls: [URL]) -> Bool {
    let files = urls.filter { $0.isFileURL }
    if files.isEmpty { return false }
    paths += files.map { $0.path }
    channel.invokeMethod("arrived", arguments: nil)
    // macOS brings the app to the front, but leaves a minimized window in the
    // Dock.
    if let window = registrar.view?.window, window.isMiniaturized {
      window.deminiaturize(nil)
    }
    return true
  }
}
