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

  /// `maxIncomingBytes` in Dart.
  private static let maxBytes = 32 * 1024 * 1024

  private let channel: FlutterMethodChannel
  private var ready: [[String: Any]] = []

  /// The folders of the copies Dart was told nothing of yet. Main thread only.
  private var copying: Set<URL> = []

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
    let folder = Self.root.appendingPathComponent(UUID().uuidString, isDirectory: true)
    let coordinator = NSFileCoordinator()
    copying.insert(folder)
    // False does not mean refused: a file that needs no permission answers it
    // too. Copying is the real check.
    let scoped = url.startAccessingSecurityScopedResource()
    // Not on the main thread: a cloud drive may download the file only now.
    DispatchQueue.global(qos: .userInitiated).async {
      let answer = Self.copy(url, to: folder, with: coordinator)
      if scoped { url.stopAccessingSecurityScopedResource() }
      // What an app sends with "Copy to" is a copy already, left to this app in
      // its own Inbox folder.
      if !inPlace, url.deletingLastPathComponent().lastPathComponent.hasSuffix("Inbox") {
        try? FileManager.default.removeItem(at: url)
      }
      DispatchQueue.main.async {
        if self.copying.contains(folder) {
          self.finish(folder, answer)
        } else {
          // Too late: Dart was told that there is none.
          try? FileManager.default.removeItem(at: folder)
        }
      }
    }
    // A minute, as on Android: a server may never answer.
    DispatchQueue.main.asyncAfter(deadline: .now() + 60) {
      guard self.copying.contains(folder) else { return }
      coordinator.cancel()
      self.finish(folder, ["name": url.lastPathComponent, "cause": "Timeout"])
    }
  }

  private func finish(_ folder: URL, _ answer: [String: Any]) {
    copying.remove(folder)
    ready.append(answer)
    channel.invokeMethod("arrived", arguments: nil)
  }

  /// Copies the file at `url` into `folder`, and says what to tell Dart.
  private static func copy(
    _ url: URL, to folder: URL, with coordinator: NSFileCoordinator
  ) -> [String: Any] {
    let name = url.lastPathComponent
    // Before a cloud drive downloads it. Dart looks again, at the copy.
    if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > maxBytes {
      return ["name": name, "error": "tooLarge", "maxBytes": maxBytes]
    }
    do {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      // Not under its own name, which is the user's and would get into the log
      // with the path.
      let target = folder.appendingPathComponent("content")
      var refusal: NSError?
      var failure: Error?
      coordinator.coordinate(readingItemAt: url, options: [], error: &refusal) { readable in
        do {
          try FileManager.default.copyItem(at: readable, to: target)
        } catch {
          failure = error
        }
      }
      if let error = refusal ?? failure { throw error }
      return ["name": name, "copy": target.path]
    } catch {
      try? FileManager.default.removeItem(at: folder)
      // Without the message, which has the file's name in it.
      let error = error as NSError
      return ["name": name, "cause": "\(error.domain) \(error.code)"]
    }
  }
}
