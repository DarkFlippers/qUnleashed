import Flutter
import UIKit
import UniformTypeIdentifiers

/// The system folder picker, for `lib/components/folder_pick.dart`.
///
/// iOS lets the app into a folder outside its own storage only between
/// `startAccessingSecurityScopedResource` and its stop, called on the URL the
/// picker returned: the permission is the URL's, and its path carries none.
/// `file_picker` answers the path and drops the URL, so whatever the app then
/// did there failed with "Operation not permitted" (#707). This keeps the URL,
/// and the folder open, until Dart gives the folder back.
///
/// `test/ios_folder_picker_guard_test.dart` holds the names shared with Dart
/// and that the Xcode project builds this file. No job runs this code.
final class FolderPicker: NSObject, FlutterPlugin {
  private let registrar: FlutterPluginRegistrar

  /// The pick on screen: where its answer goes, and its picker.
  private var pending: FlutterResult?
  private weak var picker: UIViewController?

  /// The folders open now, by path. A list, because a folder picked again
  /// while the first pick's work still runs is open twice, and each is ended
  /// on its own.
  private var folders: [String: [URL]] = [:]

  private init(registrar: FlutterPluginRegistrar) {
    self.registrar = registrar
  }

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "qunleashed/folder_picker", binaryMessenger: registrar.messenger())
    registrar.addMethodCallDelegate(FolderPicker(registrar: registrar), channel: channel)
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "dir":
      pick(result)
    case "release":
      if let path = call.arguments as? String { release(path) }
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func pick(_ result: @escaping FlutterResult) {
    if pending != nil, picker?.presentingViewController != nil {
      // A second tap. The picker on screen answers the first.
      result(nil)
      return
    }
    // iOS can take a picker away and tell nobody.
    cancel()
    // Answered, because a picker that is never shown never answers.
    guard var top = registrar.viewController?.view.window?.rootViewController else {
      result(
        FlutterError(
          code: "no_window", message: "No window to show the folder picker in", details: nil))
      return
    }
    while let presented = top.presentedViewController { top = presented }

    let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
    picker.delegate = self
    picker.presentationController?.delegate = self
    pending = result
    self.picker = picker
    top.present(picker, animated: true)
  }

  /// Answers the pick that is waiting, if one is, with "no folder".
  private func cancel() {
    let result = pending
    pending = nil
    result?(nil)
  }

  private func release(_ path: String) {
    folders[path]?.popLast()?.stopAccessingSecurityScopedResource()
  }
}

extension FolderPicker: UIDocumentPickerDelegate {
  func documentPicker(
    _: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]
  ) {
    // Taken here, so that the picker closing does not answer nil while the
    // folder is checked.
    guard let result = pending else { return }
    pending = nil
    guard let url = urls.first else {
      result(Self.unreadable("the picker answered none"))
      return
    }
    // False does not mean refused: a folder that needs no permission, such as
    // the app's own, answers false too. Opening the folder is the real check.
    let scoped = url.startAccessingSecurityScopedResource()
    // Not on the main thread, which a folder on a server that does not answer
    // would hold up.
    DispatchQueue.global(qos: .userInitiated).async {
      let refusal = Self.refusal(url.path)
      DispatchQueue.main.async {
        if let refusal = refusal {
          if scoped { url.stopAccessingSecurityScopedResource() }
          result(Self.unreadable(refusal))
          return
        }
        if scoped { self.folders[url.path, default: []].append(url) }
        result(url.path)
      }
    }
  }

  func documentPickerWasCancelled(_: UIDocumentPickerViewController) {
    cancel()
  }

  /// Why the folder at `path` does not open, or nil when it does.
  private static func refusal(_ path: String) -> String? {
    guard let listing = opendir(path) else { return String(cString: strerror(errno)) }
    closedir(listing)
    return nil
  }

  private static func unreadable(_ reason: String) -> FlutterError {
    FlutterError(
      code: "folder_unreadable", message: "The picked folder does not open: \(reason)",
      details: nil)
  }
}

/// The picker swiped away, which is not always reported as a cancel.
extension FolderPicker: UIAdaptivePresentationControllerDelegate {
  /// Called as the swipe starts, and a sheet let go of springs back, so the
  /// answer waits for the dismissal to end. A fast swipe may never reach
  /// `presentationControllerDidDismiss`. A swipe that reaches neither is
  /// answered by the next pick.
  func presentationControllerWillDismiss(_ controller: UIPresentationController) {
    controller.presentedViewController.transitionCoordinator?
      .animate(alongsideTransition: nil) { [weak self] context in
        if !context.isCancelled { self?.cancel() }
      }
  }

  func presentationControllerDidDismiss(_: UIPresentationController) {
    cancel()
  }
}
