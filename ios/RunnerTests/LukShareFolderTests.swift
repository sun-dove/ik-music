import Foundation
import XCTest
@testable import Runner

final class LukShareFolderTests: XCTestCase {
  private let fm = FileManager.default
  private var scratch: URL!
  private var suite: String!
  private var prefs: UserDefaults!

  override func setUpWithError() throws {
    suite = "LukMusic.ShareFolderGate.\(UUID().uuidString)"
    prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
    scratch = fm.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
    try fm.createDirectory(at: scratch, withIntermediateDirectories: false)
  }

  override func tearDownWithError() throws {
    if let scratch = scratch, fm.fileExists(atPath: scratch.path) { try fm.removeItem(at: scratch) }
    prefs?.removePersistentDomain(forName: suite)
  }

  func testDocumentRoundTripRepeatAndInvalidInput() throws {
    let sample = try LukSharedMessage(text: " 合成文本\nhttps://example.invalid/playlist?id=1 ")
    let file = try LukSharedInbox.save(sample, in: scratch)
    let restored = try LukSharedInbox.read(file)
    XCTAssertEqual(restored.id, sample.id)
    XCTAssertEqual(restored.text, "合成文本\nhttps://example.invalid/playlist?id=1")
    XCTAssertEqual(try LukSharedInbox.save(restored, in: scratch), file)
    XCTAssertEqual(try fm.contentsOfDirectory(atPath: scratch.path).count, 1)
    XCTAssertThrowsError(try LukSharedMessage(text: "\n"))
    XCTAssertThrowsError(try LukSharedMessage(text: String(repeating: "a", count: 2 * 1024 * 1024 + 1)))
    try Data("broken".utf8).write(to: file)
    XCTAssertThrowsError(try LukSharedInbox.read(file))
  }

  func testAuthorizedDownloadSurvivesFolderSwitchRestartAndConflicts() throws {
    let first = scratch.appendingPathComponent("第一次选择")
    let second = scratch.appendingPathComponent("第二次选择")
    let support = scratch.appendingPathComponent("LukMusicDownloadedAudio")
    let local = support.appendingPathComponent(String(repeating: "a", count: 64)).appendingPathComponent("样例.mp3")
    for url in [first.appendingPathComponent("netease/mp3"), second, local.deletingLastPathComponent()] {
      try fm.createDirectory(at: url, withIntermediateDirectories: true)
    }
    let original = first.appendingPathComponent("netease/mp3/样例.mp3")
    try Data([9]).write(to: original)
    try Data([1, 2, 3, 4]).write(to: local)
    let folder = LukDownloadFolders(defaults: prefs, mirror: support)
    let a = try XCTUnwrap(try folder.select(first)["id"])
    let b = try XCTUnwrap(try folder.select(second)["id"])
    XCTAssertNotEqual(a, b)
    let restarted = LukDownloadFolders(defaults: prefs, mirror: support)
    XCTAssertEqual(try restarted.select(first)["id"], a)
    try restarted.check(a)
    let folders = ["netease", "mp3"]
    XCTAssertThrowsError(try restarted.publish(a, source: local.path, folders: folders, name: "样例.mp3", bytes: 99))
    XCTAssertThrowsError(try restarted.publish(a, source: local.path, folders: ["..", "mp3"], name: "样例.mp3", bytes: 4))
    let result = try restarted.publish(a, source: local.path, folders: folders, name: "样例.mp3", bytes: 4)
    let name = try XCTUnwrap(result["name"] as? String)
    XCTAssertNotEqual(name, "样例.mp3")
    let published = first.appendingPathComponent("netease/mp3").appendingPathComponent(name)
    XCTAssertEqual(try Data(contentsOf: original), Data([9]))
    XCTAssertEqual(try Data(contentsOf: published), Data([1, 2, 3, 4]))
    XCTAssertEqual(try restarted.publish(a, source: local.path, folders: folders, name: "样例.mp3", bytes: 4)["name"] as? String, name)
    XCTAssertEqual(try restarted.location(local.path), "第一次选择/netease/mp3/\(name)")
    XCTAssertEqual(try fm.contentsOfDirectory(atPath: second.path).count, 0)
    try Data([8]).write(to: published)
    XCTAssertThrowsError(try restarted.remove(local.path))
    XCTAssertEqual(try Data(contentsOf: published), Data([8]))
    try Data([1, 2, 3, 4]).write(to: published)
    try restarted.remove(local.path)
    XCTAssertFalse(fm.fileExists(atPath: published.path))
    XCTAssertEqual(try Data(contentsOf: original), Data([9]))
    try fm.removeItem(at: first)
    XCTAssertThrowsError(try restarted.check(a))
    try restarted.check(b)
    XCTAssertEqual(try Data(contentsOf: local), Data([1, 2, 3, 4]))
  }

  func testFolderAddModifyRemoveRestartFailureAndSingleFiles() throws {
    let source = scratch.appendingPathComponent("source", isDirectory: true)
    let library = scratch.appendingPathComponent("local_music", isDirectory: true)
    for dir in [source, library, source.appendingPathComponent("album")] {
      try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    let independent = library.appendingPathComponent("single.mp3")
    try Data([9]).write(to: independent)
    let track = source.appendingPathComponent("same.mp3")
    let nested = source.appendingPathComponent("album/same.mp3")
    try Data([1, 2]).write(to: track)
    try Data([3]).write(to: nested)
    try Data([8]).write(to: source.appendingPathComponent("notes.pdf"))
    let kinds: Set<String> = ["mp3", "lrc"]
    let mirror = LukFolderMirror(defaults: prefs, library: library)
    try mirror.synchronize(selection: source, extensions: kinds)
    let owned = library.appendingPathComponent("LukMusic-Folders")
    let snapshot = try XCTUnwrap(fm.contentsOfDirectory(at: owned, includingPropertiesForKeys: nil).first)
    XCTAssertEqual(try Data(contentsOf: snapshot.appendingPathComponent("same.mp3")), Data([1, 2]))
    XCTAssertEqual(try Data(contentsOf: snapshot.appendingPathComponent("album/same.mp3")), Data([3]))
    XCTAssertFalse(fm.fileExists(atPath: snapshot.appendingPathComponent("notes.pdf").path))
    let restarted = LukFolderMirror(defaults: prefs, library: library)
    try restarted.synchronize(selection: nil, extensions: kinds)
    try Data([4, 5, 6]).write(to: track)
    try fm.removeItem(at: nested)
    try Data("[00:01.00]合成".utf8).write(to: source.appendingPathComponent("same.lrc"))
    try restarted.synchronize(selection: nil, extensions: kinds)
    XCTAssertEqual(try Data(contentsOf: snapshot.appendingPathComponent("same.mp3")), Data([4, 5, 6]))
    XCTAssertTrue(fm.fileExists(atPath: snapshot.appendingPathComponent("same.lrc").path))
    XCTAssertFalse(fm.fileExists(atPath: snapshot.appendingPathComponent("album/same.mp3").path))
    try fm.removeItem(at: source)
    XCTAssertThrowsError(try restarted.synchronize(selection: nil, extensions: kinds))
    XCTAssertThrowsError(try restarted.synchronize(selection: library, extensions: kinds))
    XCTAssertEqual(try Data(contentsOf: snapshot.appendingPathComponent("same.mp3")), Data([4, 5, 6]))
    XCTAssertEqual(try Data(contentsOf: independent), Data([9]))
  }
}
