import Foundation

enum LukDownloadIssue: LocalizedError {
  case permission(String)
  case write(String)
  var code: String {
    switch self { case .permission: return "permission"; case .write: return "write" }
  }
  var errorDescription: String? {
    switch self { case .permission(let text), .write(let text): return text }
  }
}

/// 每项任务保留入队时的授权。当前设置保存在 Flutter 端；原生按编号恢复书签。
final class LukDownloadFolders {
  private struct Grant: Codable {
    let bookmark: Data
    let path: String
    let name: String
  }
  private struct Receipt: Codable {
    let id: String
    let folderName: String
    let folders: [String]
    let name: String
    let temporary: String
  }
  private let fm = FileManager.default
  private let defaults: UserDefaults
  private let mirror: URL?
  private let grantsPreference = "lukmusic.downloadFolders.bookmarks.v1"

  init(defaults: UserDefaults = .standard, mirror: URL? = nil) {
    self.defaults = defaults
    self.mirror = mirror
  }

  private var grants: [String: Data] {
    defaults.dictionary(forKey: grantsPreference) as? [String: Data] ?? [:]
  }

  private func save(_ url: URL, id: String) throws {
    do {
      let mark = try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
      let grant = Grant(bookmark: mark, path: url.standardizedFileURL.path, name: url.lastPathComponent)
      var updated = grants
      updated[id] = try JSONEncoder().encode(grant)
      defaults.set(updated, forKey: grantsPreference)
    } catch { throw LukDownloadIssue.permission("无法保存“\(url.lastPathComponent)”的授权，请重新选择") }
  }

  private func scoped<T>(_ url: URL, name: String, _ body: () throws -> T) throws -> T {
    let accessed = url.startAccessingSecurityScopedResource()
    defer { if accessed { url.stopAccessingSecurityScopedResource() } }
    let home = URL(fileURLWithPath: NSHomeDirectory()).resolvingSymlinksInPath().standardizedFileURL.pathComponents
    let path = url.resolvingSymlinksInPath().standardizedFileURL.pathComponents
    let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isWritableKey])
    guard accessed || path.starts(with: home), values?.isDirectory == true, values?.isWritable != false else {
      throw LukDownloadIssue.permission("无法访问下载文件夹“\(name)”，请在“存储位置”重新选择原文件夹")
    }
    return try body()
  }

  private func withGrant<T>(_ id: String, _ body: (URL) throws -> T) throws -> T {
    guard let stored = grants[id], let grant = try? JSONDecoder().decode(Grant.self, from: stored) else {
      throw LukDownloadIssue.permission("下载文件夹授权已失效，请在“存储位置”重新选择原文件夹")
    }
    var stale = false
    guard let url = try? URL(resolvingBookmarkData: grant.bookmark, options: [.withoutUI],
                             relativeTo: nil, bookmarkDataIsStale: &stale) else {
      throw LukDownloadIssue.permission("无法恢复“\(grant.name)”的授权，请在“存储位置”重新选择原文件夹")
    }
    return try scoped(url, name: grant.name) {
      if stale { try save(url, id: id) }
      do { return try body(url) }
      catch let issue as LukDownloadIssue { throw issue }
      catch {
        let os = error as NSError
        if os.domain == NSCocoaErrorDomain && [NSFileWriteNoPermissionError, NSFileReadNoPermissionError].contains(os.code) {
          throw LukDownloadIssue.permission("“\(grant.name)”的写入权限已失效，请重新选择原文件夹")
        }
        throw LukDownloadIssue.write("无法写入“\(grant.name)”：\(error.localizedDescription)")
      }
    }
  }

  private func coordinated<T>(_ folder: URL, _ action: (URL) throws -> T) throws -> T {
    var result: Result<T, Error>?
    var coordination: NSError?
    NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: folder, options: .forMerging, error: &coordination) {
      root in result = Result { try action(root) }
    }
    if let error = coordination { throw error }
    guard let value = result else { throw LukDownloadIssue.write("文件提供者未完成写入，请重试") }
    return try value.get()
  }

  func select(_ url: URL) throws -> [String: String] {
    try scoped(url, name: url.lastPathComponent) {
      do {
        try coordinated(url) { folder in
          let probe = folder.appendingPathComponent(".lukmusic-check-\(UUID().uuidString)")
          try Data([0]).write(to: probe, options: .withoutOverwriting)
          try fm.removeItem(at: probe)
        }
      } catch { throw LukDownloadIssue.write("无法写入“\(url.lastPathComponent)”：\(error.localizedDescription)") }
      let path = url.standardizedFileURL.path
      let entry = grants.first { _, data in
        guard let grant = try? JSONDecoder().decode(Grant.self, from: data) else { return false }
        if grant.path == path { return true }
        var stale = false
        let old = try? URL(resolvingBookmarkData: grant.bookmark, options: [.withoutUI], relativeTo: nil,
                           bookmarkDataIsStale: &stale)
        return old?.standardizedFileURL.path == path
      }
      let id = entry?.key ?? UUID().uuidString
      try save(url, id: id)
      return ["id": id, "name": url.lastPathComponent]
    }
  }

  func check(_ id: String) throws { try withGrant(id) { _ in () } }

  private func local(_ path: String) throws -> URL {
    let root = try mirror ?? fm.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                     appropriateFor: nil, create: false).appendingPathComponent("LukMusicDownloadedAudio")
    let rootParts = root.resolvingSymlinksInPath().standardizedFileURL.pathComponents
    let file = URL(fileURLWithPath: path)
    let parts = file.resolvingSymlinksInPath().standardizedFileURL.pathComponents
    guard parts.starts(with: rootParts), parts.count == rootParts.count + 2,
          parts[rootParts.count].count == 64, parts[rootParts.count].allSatisfy({ $0.isHexDigit }),
          ["mp3", "flac"].contains(file.pathExtension.lowercased()) else { throw LukDownloadIssue.write("无效的应用下载副本") }
    return file
  }

  private func receiptURL(_ file: URL) -> URL {
    file.deletingLastPathComponent().appendingPathComponent(".publication.json")
  }

  private func receipt(_ file: URL) throws -> Receipt? {
    let path = receiptURL(file)
    guard fm.fileExists(atPath: path.path) else { return nil }
    return try JSONDecoder().decode(Receipt.self, from: Data(contentsOf: path))
  }

  private func valid(_ value: String) -> Bool {
    !value.isEmpty && value != "." && value != ".." && !value.contains("/") && !value.contains("\\")
  }

  private func directory(_ root: URL, _ parts: [String], create: Bool) throws -> URL {
    guard parts.count == 2, parts.allSatisfy(valid) else { throw LukDownloadIssue.write("无效的下载子目录") }
    var path = root
    for part in parts {
      path.appendPathComponent(part, isDirectory: true)
      guard (try? fm.destinationOfSymbolicLink(atPath: path.path)) == nil else {
        throw LukDownloadIssue.write("下载子目录含有符号链接")
      }
      if create && !fm.fileExists(atPath: path.path) {
        try fm.createDirectory(at: path, withIntermediateDirectories: false)
      }
    }
    return path
  }

  private func bytes(_ file: URL) throws -> Int64 {
    let values = try file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
    guard values.isRegularFile == true, values.isSymbolicLink != true, let size = values.fileSize else {
      throw LukDownloadIssue.write("无法读取下载文件")
    }
    return Int64(size)
  }

  private func availableName(_ name: String, directory: URL) -> String {
    let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
    var candidate = name, number = 1
    while fm.fileExists(atPath: directory.appendingPathComponent(candidate).path) {
      number += 1
      candidate = "\(base) (\(number))" + (ext.isEmpty ? "" : ".\(ext)")
    }
    return candidate
  }

  func publish(_ id: String, source: String, folders: [String], name: String, bytes expected: Int64) throws -> [String: Any] {
    let file = try local(source)
    guard valid(name), name == file.lastPathComponent, expected > 0, try bytes(file) == expected else {
      throw LukDownloadIssue.write("下载副本的名称或字节数不符，请重试")
    }
    let before = try receipt(file)
    return try withGrant(id) { selected in
      try coordinated(selected) { root in
        let dir = try directory(root, folders, create: true)
        if let prior = before {
          guard prior.id == id, prior.folders == folders, valid(prior.name), valid(prior.temporary) else {
            throw LukDownloadIssue.write("此任务原先使用了另一下载位置")
          }
          let target = dir.appendingPathComponent(prior.name)
          if fm.fileExists(atPath: target.path), (try? bytes(target)) == expected,
             fm.contentsEqual(atPath: file.path, andPath: target.path) {
            return ["bytes": expected, "name": prior.name]
          }
          let abandoned = dir.appendingPathComponent(prior.temporary)
          if (try? bytes(abandoned)) != nil { try fm.removeItem(at: abandoned) }
        }
        let finalName = availableName(name, directory: dir)
        let tempName = ".lukmusic-\(UUID().uuidString).part"
        let temporary = dir.appendingPathComponent(tempName)
        let target = dir.appendingPathComponent(finalName)
        let record = Receipt(id: id, folderName: selected.lastPathComponent, folders: folders,
                             name: finalName, temporary: tempName)
        try JSONEncoder().encode(record).write(to: receiptURL(file), options: .atomic)
        defer { try? fm.removeItem(at: temporary) }
        try fm.copyItem(at: file, to: temporary)
        guard try bytes(temporary) == expected else { throw LukDownloadIssue.write("文件提供者写入的字节数不符，请重试") }
        try fm.moveItem(at: temporary, to: target)
        return ["bytes": expected, "name": finalName]
      }
    }
  }

  func location(_ source: String) throws -> String? {
    guard let record = try receipt(local(source)) else { return nil }
    return ([record.folderName] + record.folders + [record.name]).joined(separator: "/")
  }

  func remove(_ source: String) throws {
    let file = try local(source)
    guard let record = try receipt(file) else { return }
    try withGrant(record.id) { selected in
      try coordinated(selected) { root in
        let dir = try directory(root, record.folders, create: false)
        guard valid(record.name), valid(record.temporary) else { throw LukDownloadIssue.write("无效的下载记录") }
        let target = dir.appendingPathComponent(record.name)
        if fm.fileExists(atPath: target.path) {
          guard (try? bytes(target)) != nil, fm.contentsEqual(atPath: file.path, andPath: target.path) else {
            throw LukDownloadIssue.write("授权目录中的文件已被修改，请在“文件”App 中确认是否删除")
          }
          try fm.removeItem(at: target)
        }
        let temporary = dir.appendingPathComponent(record.temporary)
        if (try? bytes(temporary)) != nil { try fm.removeItem(at: temporary) }
        try fm.removeItem(at: receiptURL(file))
      }
    }
  }
}

final class LukFolderMirror {
  private struct Grant: Codable {
    let id: UUID
    let bookmark: Data
  }

  private let defaults: UserDefaults
  private let libraryOverride: URL?
  init(defaults: UserDefaults = .standard, library: URL? = nil) {
    self.defaults = defaults
    libraryOverride = library
  }
  private let key = "LukMusic.localFolderGrant.v1"
  private let fm = FileManager.default
  private var grant: Grant? {
    guard let data = defaults.data(forKey: key) else { return nil }
    return try? JSONDecoder().decode(Grant.self, from: data)
  }
  var hasGrant: Bool { defaults.object(forKey: key) != nil }

  private func resolved(_ grant: Grant) throws -> (URL, Bool) {
    var stale = false
    let url = try URL(resolvingBookmarkData: grant.bookmark, options: [.withoutUI],
                      relativeTo: nil, bookmarkDataIsStale: &stale)
    return (url, stale)
  }

  func watchedURL() throws -> URL? {
    guard hasGrant else { return nil }
    guard let grant = grant else { throw LukFileIssue("文件夹授权无法读取，请重新选择") }
    return try resolved(grant).0
  }

  private func remember(_ url: URL, id: UUID) throws {
    let bookmark = try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
    defaults.set(try JSONEncoder().encode(Grant(id: id, bookmark: bookmark)), forKey: key)
  }

  func synchronize(selection: URL?, extensions: Set<String>) throws {
    let prior = grant
    let url: URL
    let id: UUID
    let renew: Bool
    if let chosen = selection {
      url = chosen
      if let prior = prior, let old = try? resolved(prior).0, old.standardizedFileURL == chosen.standardizedFileURL {
        id = prior.id
      } else { id = UUID() }
      renew = true
    } else {
      guard hasGrant else { return }
      guard let prior = prior else { throw LukFileIssue("文件夹授权失效，请重新选择") }
      do { (url, renew) = try resolved(prior) }
      catch { throw LukFileIssue("无法恢复文件夹授权，请重新选择") }
      id = prior.id
    }
    let accessed = url.startAccessingSecurityScopedResource()
    defer { if accessed { url.stopAccessingSecurityScopedResource() } }
    let home = URL(fileURLWithPath: NSHomeDirectory()).resolvingSymlinksInPath().standardizedFileURL.path + "/"
    let source = url.resolvingSymlinksInPath().standardizedFileURL.path
    guard accessed || source.hasPrefix(home) else { throw LukFileIssue("文件夹访问已失效，请重新授权") }
    guard try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
      throw LukFileIssue("授权文件夹已移走或无法读取，请重新选择")
    }
    let library = try libraryOverride ?? fm.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
      .appendingPathComponent("local_music", isDirectory: true)
    let libraryParts = library.resolvingSymlinksInPath().standardizedFileURL.pathComponents
    let sourceParts = url.resolvingSymlinksInPath().standardizedFileURL.pathComponents
    guard !libraryParts.starts(with: sourceParts), !sourceParts.starts(with: libraryParts) else {
      throw LukFileIssue("请选择应用本地曲库以外的音乐文件夹")
    }
    let owned = library.appendingPathComponent("LukMusic-Folders", isDirectory: true)
    try fm.createDirectory(at: owned, withIntermediateDirectories: true)
    let destination = owned.appendingPathComponent(id.uuidString, isDirectory: true)
    let scratch = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask,
                             appropriateFor: owned, create: true)
    defer { try? fm.removeItem(at: scratch) }
    let staged = scratch.appendingPathComponent("snapshot", isDirectory: true)
    try fm.createDirectory(at: staged, withIntermediateDirectories: false)
    var coordination: NSError?
    var walkError: Error?
    var changed = false
    NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: url, options: .withoutChanges, error: &coordination) { root in
      do { changed = try self.stage(root: root, previous: destination, staged: staged, extensions: extensions) }
      catch { walkError = error }
    }
    if let error = coordination { throw error }
    if let error = walkError { throw error }
    if !fm.fileExists(atPath: destination.path) {
      try fm.moveItem(at: staged, to: destination)
    } else if changed {
      _ = try fm.replaceItemAt(destination, withItemAt: staged, options: [.usingNewMetadataOnly])
    }
    if renew { try remember(url, id: id) }
  }

  private func stage(root: URL, previous: URL, staged: URL, extensions: Set<String>) throws -> Bool {
    let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey,
      .fileSizeKey, .contentModificationDateKey, .ubiquitousItemDownloadingStatusKey]
    var enumerationError: Error?
    guard let walker = fm.enumerator(at: root, includingPropertiesForKeys: Array(keys),
      options: [.skipsHiddenFiles, .skipsPackageDescendants],
      errorHandler: { _, error in enumerationError = error; return false }) else {
      throw LukFileIssue("无法列出所选文件夹")
    }
    let rootParts = root.standardizedFileURL.pathComponents
    var seen = Set<String>()
    var changed = false
    for case let item as URL in walker {
      let values = try item.resourceValues(forKeys: keys)
      if values.isSymbolicLink == true { walker.skipDescendants(); continue }
      guard values.isRegularFile == true, extensions.contains(item.pathExtension.lowercased()) else { continue }
      let parts = item.standardizedFileURL.pathComponents
      guard parts.starts(with: rootParts), parts.count > rootParts.count else { throw LukFileIssue("文件不在授权目录内") }
      let relative = parts.dropFirst(rootParts.count).joined(separator: "/")
      guard seen.insert(relative).inserted else { throw LukFileIssue("目录含有重复文件路径") }
      let dest = staged.appendingPathComponent(relative)
      let old = previous.appendingPathComponent(relative)
      try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
      if let modified = values.contentModificationDate, let size = values.fileSize,
         let before = try? old.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
         before.fileSize == size, before.contentModificationDate == modified {
        do { try fm.linkItem(at: old, to: dest) }
        catch { try fm.copyItem(at: old, to: dest) }
        continue
      }
      guard values.ubiquitousItemDownloadingStatus != .notDownloaded else {
        throw LukFileIssue("请先在“文件”中下载 \(item.lastPathComponent)，再重新扫描")
      }
      try fm.copyItem(at: item, to: dest)
      if let date = values.contentModificationDate {
        try fm.setAttributes([.modificationDate: date], ofItemAtPath: dest.path)
      }
      changed = true
    }
    if let error = enumerationError { throw error }
    if changed || !fm.fileExists(atPath: previous.path) { return true }
    guard let old = fm.enumerator(at: previous, includingPropertiesForKeys: [.isRegularFileKey],
      options: [], errorHandler: { _, error in enumerationError = error; return false }) else {
      throw LukFileIssue("无法核对上一次的文件夹副本")
    }
    var count = 0
    for case let file as URL in old {
      if try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true { count += 1 }
    }
    if let error = enumerationError { throw error }
    return count != seen.count
  }
}
