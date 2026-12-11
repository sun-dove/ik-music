import Foundation

struct LukSharedMessage: Codable {
  let version: Int
  let id: UUID
  let created: Date
  let text: String

  init(text: String) throws {
    version = 1
    id = UUID()
    created = Date()
    self.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    try validate()
  }

  func validate() throws {
    guard version == 1, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      throw LukFileIssue("分享文稿为空或版本不受支持")
    }
    guard text.utf8.count <= 2 * 1024 * 1024 else { throw LukFileIssue("分享文本超过 2 MB") }
  }
}

struct LukFileIssue: LocalizedError {
  let message: String
  init(_ message: String) { self.message = message }
  var errorDescription: String? { message }
}

enum LukSharedInbox {
  static var sharedDirectory: URL? {
    guard let group = Bundle.main.object(forInfoDictionaryKey: "LukMusicAppGroupIdentifier") as? String,
          group.hasPrefix("group."), let container = FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: group) else { return nil }
    return container.appendingPathComponent("LukMusicShareInbox", isDirectory: true)
  }

  static func read(_ url: URL) throws -> LukSharedMessage {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    // 一个 UTF-8 控制字符在 JSON 中可能转义为 6 字节。
    let limit = 12 * 1024 * 1024 + 1024
    var bytes = Data()
    while bytes.count <= limit {
      guard let part = try handle.read(upToCount: min(65536, limit + 1 - bytes.count)),
            !part.isEmpty else { break }
      bytes.append(part)
    }
    guard bytes.count <= limit else { throw LukFileIssue("分享文稿过大") }
    guard let value = try? JSONDecoder().decode(LukSharedMessage.self, from: bytes) else {
      throw LukFileIssue("无法识别此 LukMusic 分享文稿")
    }
    try value.validate()
    return value
  }

  @discardableResult
  static func save(_ value: LukSharedMessage, in directory: URL) throws -> URL {
    try value.validate()
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let destination = directory.appendingPathComponent(value.id.uuidString).appendingPathExtension("lukshare")
    if FileManager.default.fileExists(atPath: destination.path) {
      let previous = try read(destination)
      guard previous.id == value.id, previous.text == value.text, previous.created == value.created else {
        throw LukFileIssue("已有另一份同编号的分享文稿")
      }
      return destination
    }
    try JSONEncoder().encode(value).write(to: destination, options: [.atomic, .completeFileProtection])
    return destination
  }
}
