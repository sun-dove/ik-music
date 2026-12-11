import Flutter
import UIKit
import UniformTypeIdentifiers

final class LukFilesBridge: NSObject, FlutterPlugin, FlutterStreamHandler, UIDocumentPickerDelegate {
  private let mirror = LukFolderMirror()
  private let downloads = LukDownloadFolders()
  private let io = DispatchQueue(label: "app.videomusic.player.files")
  private var sink: FlutterEventSink?
  private var observer: LukFolderPresenter?
  private var notifications: [NSObjectProtocol] = []
  private var change: DispatchWorkItem?
  private enum Choice { case folder(Set<String>), downloadFolder, share }
  private var chooser: (Choice, FlutterResult)?

  static func register(with registrar: FlutterPluginRegistrar) {
    let service = LukFilesBridge()
    let methods = FlutterMethodChannel(name: "app.videomusic.player/files", binaryMessenger: registrar.messenger())
    registrar.addMethodCallDelegate(service, channel: methods)
    let events = FlutterEventChannel(name: "app.videomusic.player/files/changes", binaryMessenger: registrar.messenger())
    events.setStreamHandler(service)
    registrar.publish(service)
  }

  private func perform(_ result: @escaping FlutterResult, _ work: @escaping () throws -> Any?) {
    io.async {
      do {
        let value = try work()
        DispatchQueue.main.async { result(value) }
      } catch {
        DispatchQueue.main.async {
          result(FlutterError(code: (error as? LukDownloadIssue)?.code ?? "files",
                              message: error.localizedDescription, details: nil))
        }
      }
    }
  }

  private func extensions(_ args: Any?) throws -> Set<String> {
    guard let values = args as? [String], !values.isEmpty else { throw LukFileIssue("缺少音乐格式") }
    return Set(values)
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    do {
      switch call.method {
      case "pickFolder": try present(.folder(try extensions(call.arguments)), result)
      case "pickDownloadFolder": try present(.downloadFolder, result)
      case "checkDownloadFolder":
        guard let id = call.arguments as? String else { throw LukDownloadIssue.permission("缺少下载文件夹授权编号") }
        perform(result) { try self.downloads.check(id); return nil }
      case "publishDownload":
        guard let args = call.arguments as? [String: Any], let id = args["id"] as? String,
              let source = args["source"] as? String, let folders = args["folders"] as? [String],
              let name = args["name"] as? String, let bytes = args["bytes"] as? NSNumber else {
          throw LukDownloadIssue.write("下载文件信息不完整")
        }
        perform(result) { try self.downloads.publish(id, source: source, folders: folders, name: name, bytes: bytes.int64Value) }
      case "publishedDownloadLocation", "deletePublishedDownload":
        guard let path = call.arguments as? String else { throw LukDownloadIssue.write("缺少下载文件路径") }
        perform(result) {
          if call.method == "publishedDownloadLocation" { return try self.downloads.location(path) }
          try self.downloads.remove(path)
          return nil
        }
      case "rescanFolder":
        let types = try extensions(call.arguments)
        perform(result) { try self.mirror.synchronize(selection: nil, extensions: types); return nil }
      case "pickShareFile": try present(.share, result)
      case "listShares": perform(result) { try self.entries() }
      case "readShare", "finishShare":
        guard let value = call.arguments as? String, let id = UUID(uuidString: value) else {
          throw LukFileIssue("分享编号无法识别")
        }
        perform(result) {
          let files = try self.directories().map {
            $0.appendingPathComponent(id.uuidString).appendingPathExtension("lukshare")
          }.filter { FileManager.default.fileExists(atPath: $0.path) }
          if call.method == "finishShare" {
            for file in files { try FileManager.default.removeItem(at: file) }
            return nil
          }
          guard let file = files.first else { throw LukFileIssue("这条分享已处理") }
          let msg = try LukSharedInbox.read(file)
          guard msg.id == id else { throw LukFileIssue("分享文稿编号不符") }
          return msg.text
        }
      default: result(FlutterMethodNotImplemented)
      }
    } catch {
      result(FlutterError(code: (error as? LukDownloadIssue)?.code ?? "files",
                          message: error.localizedDescription, details: nil))
    }
  }

  private func localInbox() throws -> URL {
    try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                appropriateFor: nil, create: true).appendingPathComponent("LukMusicShareInbox")
  }

  private func directories() throws -> [URL] {
    var all = [try localInbox()]
    if let shared = LukSharedInbox.sharedDirectory { all.append(shared) }
    return all
  }

  private func entries() throws -> [[String: Any]] {
    var entries: [UUID: [String: Any]] = [:]
    for directory in try directories() where FileManager.default.fileExists(atPath: directory.path) {
      let urls = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
      for url in urls where url.pathExtension == "lukshare" {
        guard let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent), entries[id] == nil else { continue }
        do {
          let value = try LukSharedInbox.read(url)
          guard id == value.id else { throw LukFileIssue("分享文稿编号不符") }
          entries[id] = ["id": id.uuidString, "preview": String(value.text.prefix(100)),
                         "created": value.created.timeIntervalSince1970]
        } catch {
          entries[id] = ["id": id.uuidString, "error": error.localizedDescription, "created": 0.0]
        }
      }
    }
    return entries.values.sorted {
      let a = $0["created"] as? Double ?? 0, b = $1["created"] as? Double ?? 0
      if a == b { return ($0["id"] as? String ?? "") < ($1["id"] as? String ?? "") }
      return a < b
    }
  }

  private func present(_ choice: Choice, _ result: @escaping FlutterResult) throws {
    guard chooser == nil else { throw LukFileIssue("已有文件选择窗口") }
    guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
      .first(where: { $0.activationState == .foregroundActive }),
      var owner = scene.windows.first(where: \.isKeyWindow)?.rootViewController else {
      throw LukFileIssue("请回到 LukMusic 后再选择文件")
    }
    while let next = owner.presentedViewController { owner = next }
    let picker: UIDocumentPickerViewController
    switch choice {
    case .folder, .downloadFolder: picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder], asCopy: false)
    case .share:
      picker = UIDocumentPickerViewController(
        forOpeningContentTypes: [UTType(filenameExtension: "lukshare") ?? .data], asCopy: false)
    }
    picker.delegate = self
    chooser = (choice, result)
    owner.present(picker, animated: true)
  }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    guard let (choice, result) = chooser else { return }
    chooser = nil
    guard let url = urls.first else { result(nil); return }
    switch choice {
    case .share:
      perform(result) {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        var outcome: Result<LukSharedMessage, Error>?
        var coordination: NSError?
        NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: url, options: .withoutChanges,
          error: &coordination) { source in outcome = Result { try LukSharedInbox.read(source) } }
        if let error = coordination { throw error }
        guard let read = outcome else { throw LukFileIssue("无法打开所选文稿") }
        let value = try read.get()
        if let shared = LukSharedInbox.sharedDirectory {
          let match = shared.appendingPathComponent(value.id.uuidString).appendingPathExtension("lukshare")
          if FileManager.default.fileExists(atPath: match.path) {
            let existing = try LukSharedInbox.read(match)
            guard existing.id == value.id, existing.text == value.text, existing.created == value.created else {
              throw LukFileIssue("共享收件箱已有另一份同编号文稿")
            }
            return value.id.uuidString
          }
        }
        _ = try LukSharedInbox.save(value, in: self.localInbox())
        return value.id.uuidString
      }
    case .folder(let types):
      perform({ [weak self] value in
        if value as? Bool == true { self?.watchFolder(notify: false) }
        result(value)
      }) { try self.mirror.synchronize(selection: url, extensions: types); return true }
    case .downloadFolder:
      perform(result) { try self.downloads.select(url) }
    }
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    let pending = chooser
    chooser = nil
    pending?.1(nil)
  }

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    sink = events
    let center = NotificationCenter.default
    notifications.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification,
      object: nil, queue: .main) { [weak self] _ in self?.watchFolder(notify: true) })
    notifications.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification,
      object: nil, queue: .main) { [weak self] _ in self?.stopWatcher() })
    if UIApplication.shared.applicationState == .active { watchFolder(notify: false) }
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    stopWatcher()
    for token in notifications { NotificationCenter.default.removeObserver(token) }
    notifications.removeAll()
    sink = nil
    return nil
  }

  private func watchFolder(notify: Bool) {
    stopWatcher()
    guard sink != nil, UIApplication.shared.applicationState == .active, mirror.hasGrant else { return }
    if let url = try? mirror.watchedURL() {
      let presenter = LukFolderPresenter(url) { [weak self] in
        DispatchQueue.main.async { self?.signal() }
      }
      observer = presenter
      NSFileCoordinator.addFilePresenter(presenter)
    }
    if notify { signal() }
  }

  private func signal() {
    guard UIApplication.shared.applicationState == .active else { return }
    change?.cancel()
    let pending = DispatchWorkItem { [weak self] in self?.sink?(true) }
    change = pending
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: pending)
  }

  private func stopWatcher() {
    change?.cancel()
    change = nil
    if let previous = observer { NSFileCoordinator.removeFilePresenter(previous) }
    observer = nil
  }
}

private final class LukFolderPresenter: NSObject, NSFilePresenter {
  let presentedItemURL: URL?
  let presentedItemOperationQueue = OperationQueue()
  private let changed: () -> Void
  private let scoped: Bool
  init(_ url: URL, changed: @escaping () -> Void) {
    presentedItemURL = url
    scoped = url.startAccessingSecurityScopedResource()
    self.changed = changed
    super.init()
    presentedItemOperationQueue.maxConcurrentOperationCount = 1
  }
  deinit { if scoped { presentedItemURL?.stopAccessingSecurityScopedResource() } }
  func presentedItemDidChange() { changed() }
  func presentedItemDidMove(to newURL: URL) { changed() }
  func presentedSubitemDidAppear(at url: URL) { changed() }
  func presentedSubitemDidChange(at url: URL) { changed() }
  func presentedSubitem(at oldURL: URL, didMoveTo newURL: URL) { changed() }
  func accommodatePresentedSubitemDeletion(at url: URL, completionHandler: @escaping (Error?) -> Void) {
    completionHandler(nil)
    changed()
  }
}
