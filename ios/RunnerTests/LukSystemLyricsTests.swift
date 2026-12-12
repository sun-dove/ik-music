import XCTest
@testable import Runner

final class LukSystemLyricsTests: XCTestCase {
  func testResumePublishesCurrentLineWithoutWaitingForOldUpdate() throws {
    let first = LukLyricsActivity.ContentState(title: "歌名", artist: "歌手", line: "第一句", detail: "第二句", playing: true)
    var next = first
    next.line = "第二句"
    next.detail = "第三句"
    var publication = LukLyricsPublication()
    let interrupted = try XCTUnwrap(publication.request(first))
    XCTAssertNil(publication.request(first))
    let resumed = try XCTUnwrap(publication.request(next, force: true))
    publication.finish(interrupted)
    XCTAssertNil(publication.committed)
    publication.finish(resumed)
    XCTAssertEqual(publication.committed, next)
    XCTAssertNil(publication.request(next))
    let repeated = try XCTUnwrap(publication.request(next, force: true))
    publication.reset()
    publication.finish(repeated)
    XCTAssertNil(publication.committed)
    XCTAssertNotNil(publication.request(next))
  }

  func testLockScreenLineMatchesPlayerAndLegacyActivity() throws {
    let legacy = Data(#"{"title":"歌名","artist":"歌手","line":"当前句","detail":"译文","playing":true}"#.utf8)
    var content = try JSONDecoder().decode(LukLyricsActivity.ContentState.self, from: legacy)
    XCTAssertEqual(content.lockScreenText, "当前句")
    content.cardLyrics = true
    XCTAssertEqual(content.lockScreenText, "译文")
    XCTAssertEqual(content.line, "当前句")
    content.detail = "下一句"
    XCTAssertEqual(content.lockScreenText, "下一句")
    content.cardLyrics = false
    XCTAssertEqual(content.lockScreenText, "当前句")
    content.cardLyrics = true
    content.detail = ""
    XCTAssertEqual(content.lockScreenText, "当前句")
  }

  func testNativeTimelineAcrossAppsAndSeek() {
    var timeline = LukLyricsTimeline()
    let rows: [[String: Any]] = (0...300).map { i in
      ["time": Double(i), "text": "第\(i)秒", "translation": "译\(i)"]
    }
    var state: [String: Any] = ["revision": 1, "key": "本地A", "position": 0.0,
      "duration": 360.0, "speed": 1.0, "offset": 0.0, "lines": rows]
    XCTAssertTrue(timeline.update(state, now: 11))
    XCTAssertEqual(timeline.display(at: 311).line, "第300秒")
    XCTAssertEqual(timeline.display(at: 311).detail, "译300")
    state.removeValue(forKey: "lines")
    state["revision"] = 2; state["position"] = 8.25; state["speed"] = 0.0
    XCTAssertTrue(timeline.update(state, now: 312))
    XCTAssertEqual(timeline.display(at: 400).line, "第8秒")
    state["revision"] = 3; state["position"] = 0.25; state["speed"] = 2.0; state["offset"] = 0.8
    XCTAssertTrue(timeline.update(state, now: 400))
    XCTAssertEqual(timeline.display(at: 401).line, "第3秒")
    state["revision"] = 2; state["key"] = "迟到歌曲"
    XCTAssertFalse(timeline.update(state, now: 402))
    XCTAssertEqual(timeline.key, "本地A")
    state["revision"] = 4; state["key"] = "本地B"; state["statusText"] = "正在载入歌词"
    XCTAssertTrue(timeline.update(state, now: 403))
    XCTAssertEqual(timeline.display(at: 403).line, "正在载入歌词")
  }

  func testWordTimingRespectsMediaOffsetAndWholeGraphemes() {
    let family = "👩‍👩‍👧‍👦"
    let text = "听\(family)好"
    let rows: [[String: Any]] = [
      ["time": 8.0, "text": text, "words": [
        ["word": " 听\(family)", "start": 8.5, "duration": 1.0],
        ["word": "好 ", "start": 10.0, "duration": 0.3],
      ]],
      ["time": 20.0, "text": "普通逐行歌词"],
    ]
    var timeline = LukLyricsTimeline()
    var state: [String: Any] = ["revision": 1, "key": "本地", "position": 8.0,
      "speed": 1.0, "offset": 0.25, "lines": rows, "style": ["fontSize": 31.0]]
    XCTAssertTrue(timeline.update(state, now: 100))
    XCTAssertEqual(timeline.style.fontSize, 31.0)
    XCTAssertEqual(timeline.display(at: 100).highlightedLength, 0)
    XCTAssertEqual(timeline.display(at: 100.25).highlightedLength, 1)
    XCTAssertEqual(timeline.display(at: 100.75).highlightedLength, 1 + family.utf16.count)
    XCTAssertEqual(timeline.display(at: 102).highlightedLength, text.utf16.count)
    XCTAssertNil(timeline.display(at: 112).highlightedLength)
    state.removeValue(forKey: "lines")
    state["revision"] = 2; state["position"] = 8.25; state["speed"] = 0.0; state["style"] = [String: Any]()
    XCTAssertTrue(timeline.update(state, now: 120))
    XCTAssertEqual(timeline.display(at: 300).highlightedLength, 1)
    XCTAssertNil(timeline.style.fontSize)
  }
}
