import Flutter
import UIKit

/// The files the app is asked to open, from Files or a share sheet, on their way
/// to Dart: the iOS half of `IncomingFiles` in
/// `lib/services/incoming_file/service.dart`. They wait here until Dart asks,
/// which on a start with a file is long after this.
///
/// Dart gets a copy, because iOS lets the app into the original only for as long
/// as this holds its URL open.
///
/// `test/apple_incoming_files_test.dart` holds the names shared with Dart and
/// that the Xcode project builds this file. No job runs this code.
final class IncomingFiles: NSObject, FlutterPlugin, FlutterSceneLifeCycleDelegate {
  /// Each copy is alone in a folder here. Dart deletes both.
  private static let root = FileManager.default.temporaryDirectory
    .appendingPathComponent("incoming", isDirectory: true)

  private let channel: FlutterMethodChannel
  private var ready: [[String: String]] = []

  private init(channel: FlutterMethodChannel) {
    self.channel = channel
  }

  /// Has to run before the scene connects: the files of a start come with that,
  /// and once.
  static func register(with registrar: FlutterPluginRegistrar) {
    // Copies that an earlier process did not delete.
    try? FileManager.default.removeItem(at: root)
    let channel = FlutterMethodChannel(
      name: "qunleashed/incoming_file", binaryMessenger: registrar.messenger())
    let files = IncomingFiles(channel: channel)
    // The first keeps it alive, the second does not.
    registrar.addMethodCallDelegate(files, channel: channel)
    registrar.addSceneDelegate(files)
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "take":
      result(ready.isEmpty ? nil : ready.removeFirst())
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  /// The app was started with them.
  func scene(
    _ scene: UIScene,
    willConnectTo session: UISceneSession,
    options connectionOptions: UIScene.ConnectionOptions?
  ) -> Bool {
    receive(connectionOptions?.urlContexts ?? [])
  }

  /// The app was running.
  func scene(
    _ scene: UIScene,
    openURLContexts URLContexts: Set<UIOpenURLContext>
  ) -> Bool {
    receive(URLContexts)
  }

  /// Whether there was a file. Flutter takes what this answers false for as a
  /// link to a page of the app.
  private func receive(_ contexts: Set<UIOpenURLContext>) -> Bool {
    let files = contexts.filter { $0.url.isFileURL }
    for file in files {
      receive(file.url, inPlace: file.options.openInPlace)
    }
    return !files.isEmpty
  }

  private func receive(_ url: URL, inPlace: Bool) {
    // False does not mean refused: a file that needs no permission answers it
    // too. Copying is the real check.
    let scoped = url.startAccessingSecurityScopedResource()
    // Not on the main thread: a cloud drive may download the file only now.
    DispatchQueue.global(qos: .userInitiated).async {
      let answer = Self.answer(for: url)
      if scoped { url.stopAccessingSecurityScopedResource() }
      // What an app sends with "Copy to" is a copy already, left to this app in
      // its own Inbox folder.
      if !inPlace, url.deletingLastPathComponent().lastPathComponent.hasSuffix("Inbox") {
        try? FileManager.default.removeItem(at: url)
      }
      DispatchQueue.main.async {
        self.ready.append(answer)
        self.channel.invokeMethod("arrived", arguments: nil)
      }
    }
  }

  private static func answer(for url: URL) -> [String: String] {
    let name = url.lastPathComponent
    do {
      return ["name": name, "copy": try copy(url).path]
    } catch {
      // Without the message, which has the file's name in it.
      let error = error as NSError
      return ["name": name, "cause": "\(error.domain) \(error.code)"]
    }
  }

  /// Copies the file at `url`, and gives up when it is not there to copy after a
  /// minute, as on Android.
  private static func copy(_ url: URL) throws -> URL {
    let folder = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
    let target = folder.appendingPathComponent(url.lastPathComponent)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

    let coordinator = NSFileCoordinator()
    let giveUp = DispatchWorkItem { coordinator.cancel() }
    DispatchQueue.global().asyncAfter(deadline: .now() + 60, execute: giveUp)
    defer { giveUp.cancel() }

    var refusal: NSError?
    var failure: Error?
    coordinator.coordinate(readingItemAt: url, options: [], error: &refusal) { readable in
      do {
        try FileManager.default.copyItem(at: readable, to: target)
      } catch {
        failure = error
      }
    }
    if let error = refusal ?? failure {
      try? FileManager.default.removeItem(at: folder)
      throw error
    }
    return target
  }
}
