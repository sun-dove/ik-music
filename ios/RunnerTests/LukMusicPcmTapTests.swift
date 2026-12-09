import AVFoundation
import CryptoKit
import Foundation
import Network
import XCTest
@testable import Runner

/// 正式 PCM 首门：素材由 ffmpeg 生成，必须经真实 AVPlayer 解码和音频回调。
/// 此门证明 PCM 通路，不能代替真机听感、后台或完整 DSP 验收。
@MainActor
final class LukMusicPcmTapTests: XCTestCase {
  private struct Fixture: Decodable {
    let name: String
    let sampleRate: Int
  }

  private struct GateError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
  }

  private func fixtureDirectory() throws -> URL {
    try XCTUnwrap(Bundle(for: Self.self).url(
      forResource: "lukmusic-pcm-fixtures", withExtension: nil))
  }

  private func attach(_ tap: LukMusicPcmTap, to item: AVPlayerItem) async throws {
    let ready = expectation(description: "PCM audio track prepared")
    var completed = false
    var failure: Error?
    tap.attach(to: item) { error in
      failure = error
      completed = true
      ready.fulfill()
    }
    await fulfillment(of: [ready], timeout: 15)
    guard completed else { throw GateError("audio track loading timed out") }
    if let failure { throw failure }
  }

  private func waitForFrames(_ tap: LukMusicPcmTap, player: AVPlayer,
                             from position: Double = 0,
                             afterNonzeroSamples prior: UInt64 = 0) async throws {
    let deadline = Date().addingTimeInterval(15)
    while Date() < deadline {
      let snapshot = tap.snapshot()
      if player.rate > 0, player.timeControlStatus == .playing,
         player.currentTime().seconds >= position + 0.25,
         (snapshot["nonzeroSamples"]?.uint64Value ?? 0) >= prior + 4096,
         (snapshot["audibleCallbacks"]?.uint64Value ?? 0) >= 2,
         (snapshot["lastAudibleSourceEndSeconds"]?.doubleValue ?? -1) >= position + 0.25 {
        tap.markProbeEvent(18, at: player.currentTime())
        return
      }
      if let error = player.error ?? player.currentItem?.error { throw error }
      if (snapshot["status"]?.intValue ?? 0) != 0 {
        throw GateError("unsupported PCM format or callback error: \(snapshot)")
      }
      try await Task.sleep(nanoseconds: 50_000_000)
    }
    throw GateError("实际播放未推进0.25秒或缺少后续非零PCM：clock=\(player.currentTime().seconds),\(tap.snapshot())")
  }

  private func pauseAndDrain(_ player: AVPlayer, tap: LukMusicPcmTap) async throws {
    player.pause()
    let position = player.currentTime().seconds
    let first = tap.snapshot()
    let initialSamples = first["nonzeroSamples"]!.uint64Value
    let sampleRate = first["sampleRate"]!.doubleValue
    let channels = first["channels"]!.uint64Value
    let duration = player.currentItem?.duration.seconds ?? .nan
    guard duration.isFinite, duration > 0, sampleRate > 0, channels > 0,
          initialSamples > 0 else {
      throw GateError("有限音频暂停门缺少有效时长或 PCM 时间：duration=\(duration),\(first)")
    }
    // 暂停后 sink 可以持续输出零样本；只有非零输入计入预取工作量。
    // duration=0 也可能含排出的残余音频，故绝不据时间范围把它归作静音。
    let assetSamples = UInt64(ceil(duration * sampleRate)) * channels
    let observationSeconds = max(5, duration - position + 1)
    let deadline = Date().addingTimeInterval(observationSeconds)
    var lastSamples = initialSamples
    var stableSince = Date()
    while Date() < deadline {
      try await Task.sleep(nanoseconds: 50_000_000)
      guard player.rate == 0, player.timeControlStatus == .paused,
            abs(player.currentTime().seconds - position) <= 0.02 else {
        throw GateError("暂停后实际播放时钟仍推进：\(position) -> \(player.currentTime().seconds)")
      }
      let report = tap.snapshot()
      let samples = report["nonzeroSamples"]!.uint64Value
      let paddingFrames = report["maximumCallbackFrames"]!.uint64Value
      let sourceEnd = report["lastAudibleSourceEndSeconds"]!.doubleValue
      guard samples >= initialSamples,
            samples - initialSamples <= assetSamples + paddingFrames * channels,
            sourceEnd.isFinite, sourceEnd >= 0,
            sourceEnd <= duration + Double(paddingFrames) / sampleRate else {
        throw GateError("暂停非零PCM越过有限素材边界：duration=\(duration),initial=\(initialSamples),\(report)")
      }
      if samples != lastSamples {
        lastSamples = samples
        stableSince = Date()
      } else if Date().timeIntervalSince(stableSince) >= 0.5 {
        tap.markProbeEvent(19, at: player.currentTime())
        print("LUKMUSIC_IOS_PCM_PAUSE_PASS=position:\(position),duration:\(duration),nonzeroSamples:\(samples),prefetchedNonzero:\(samples - initialSamples),sourceEnd:\(sourceEnd),totalSinkFrames:\(report["processedFrames"]!)")
        return
      }
    }
    throw GateError("暂停后 \(observationSeconds) 秒内非零PCM未稳定：duration=\(duration),\(tap.snapshot())")
  }

  private func waitForReset(_ tap: LukMusicPcmTap, player: AVPlayer,
                            epoch: UInt64, target: Double,
                            afterCallback: UInt64) async throws {
    let deadline = Date().addingTimeInterval(15)
    while Date() < deadline {
      let snapshot = tap.snapshot()
      if let error = player.error ?? player.currentItem?.error { throw error }
      guard snapshot["status"]?.intValue == 0 else {
        throw GateError("seek 后 PCM 处理失败：\(snapshot)")
      }
      if snapshot["resetApplied"]?.uint64Value == epoch,
         player.rate > 0, player.timeControlStatus == .playing,
         player.currentTime().seconds >= target + 0.25,
         (snapshot["nonzeroSamplesSinceReset"]?.uint64Value ?? 0) >= 4096,
         (snapshot["audibleCallbacksSinceReset"]?.uint64Value ?? 0) >= 2,
         (snapshot["lastAudibleSourceEndSeconds"]?.doubleValue ?? -1) >= target + 0.25 {
        let block = snapshot["maximumCallbackFrames"]!.doubleValue / snapshot["sampleRate"]!.doubleValue
        let input = snapshot["inputEnergySinceReset"]!.doubleValue
        let output = snapshot["outputEnergySinceReset"]!.doubleValue
        guard snapshot["resetRequested"]?.uint64Value == epoch,
              (snapshot["resetCallback"]?.uint64Value ?? 0) > afterCallback,
              let start = snapshot["resetFirstSourceSeconds"]?.doubleValue,
              start >= target - block, start < target + 1,
              input > 0, abs(output / input - 0.25) < 0.002 else {
          throw GateError("seek 重置未由新时间范围的真实 PCM 确认：\(snapshot)")
        }
        return
      }
      try await Task.sleep(nanoseconds: 50_000_000)
    }
    throw GateError("seek 没有目标后0.25秒播放及非零PCM确认：clock=\(player.currentTime().seconds),\(tap.snapshot())")
  }

  private func dumpTrace(_ tap: LukMusicPcmTap, scene: String) throws {
    let rows = tap.traceSnapshot()
    let report = tap.snapshot()
    let payload: [String: Any] = ["scene": scene, "snapshot": report, "trace": rows]
    if let json = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]),
       let text = String(data: json, encoding: .utf8) {
      print("LUKMUSIC_IOS_PCM_TRACE=\(text)")
    }
    let count = report["traceCount"]!.uint64Value
    let capacity = report["traceCapacity"]!.uint64Value
    guard count <= capacity, UInt64(rows.count) == count else {
      throw GateError("\(scene): trace 不完整，不能据此确认生命周期；\(rows.count)/\(count)，容量\(capacity)")
    }
  }

  private func runLifecycle(
    _ scene: String,
    preEffects: Bool = false,
    body: (PcmHTTPFixtureServer, AVQueuePlayer, LukMusicPcmTap) async throws -> Void
  ) async throws {
    try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
    try AVAudioSession.sharedInstance().setActive(true)
    let server = try PcmHTTPFixtureServer(directory: fixtureDirectory())
    try await server.start()
    let player = AVQueuePlayer()
    let tap = LukMusicPcmTap()
    tap.probeGain = 0.5
    tap.probePreEffects = preEffects
    let scene = "\(preEffects ? "pre" : "post")-\(scene)"
    do {
      try await body(server, player, tap)
      player.pause()
      player.removeAllItems()
      tap.detach()
      try await Task.sleep(nanoseconds: 300_000_000)
      try dumpTrace(tap, scene: scene)
      server.stop()
      print("LUKMUSIC_IOS_PCM_SCENE_PASS=\(scene)")
    } catch {
      player.pause()
      player.removeAllItems()
      tap.detach()
      try? await Task.sleep(nanoseconds: 300_000_000)
      do { try dumpTrace(tap, scene: scene) }
      catch { print("LUKMUSIC_IOS_PCM_TRACE_FAILURE=\(scene):\(error)") }
      server.stop()
      print("LUKMUSIC_IOS_PCM_SCENE_FAILURE=\(scene):\(error)")
      throw error
    }
  }

  private func startProbe(_ name: String, server: PcmHTTPFixtureServer,
                          player: AVQueuePlayer, tap: LukMusicPcmTap,
                          initialPosition: Double = 0) async throws {
    let item = AVPlayerItem(url: server.url(name))
    try await attach(tap, to: item)
    player.insert(item, after: nil)
    if initialPosition > 0 {
      let complete = await withCheckedContinuation { continuation in
        player.seek(to: CMTime(seconds: initialPosition, preferredTimescale: 48000),
                    toleranceBefore: .zero, toleranceAfter: .zero) {
          continuation.resume(returning: $0)
        }
      }
      guard complete else { throw GateError("生命周期初始定位失败") }
    }
    tap.markProbeEvent(10, at: player.currentTime())
    let nonzeroBefore = tap.snapshot()["nonzeroSamples"]!.uint64Value
    player.play()
    try await waitForFrames(tap, player: player, from: initialPosition,
                            afterNonzeroSamples: nonzeroBefore)
  }

  private func probeSeek(_ target: Double, player: AVQueuePlayer,
                         tap: LukMusicPcmTap) async throws {
    player.pause()
    tap.markProbeEvent(11, at: player.currentTime())
    // 直接记录实际 seek 边界，不用前置暂停门挡住这个独立场景。
    tap.markProbeEvent(12, at: CMTime(seconds: target, preferredTimescale: 48000))
    let sought = await withCheckedContinuation { continuation in
      player.seek(to: CMTime(seconds: target, preferredTimescale: 48000),
                  toleranceBefore: .zero, toleranceAfter: .zero) { done in
        tap.markProbeEvent(13, at: CMTime(seconds: target, preferredTimescale: 48000))
        continuation.resume(returning: done)
      }
    }
    guard sought, abs(player.currentTime().seconds - target) < 0.1 else {
      throw GateError("seek 未成功定位到 \(target)")
    }
    let beforeReset = tap.snapshot()["callbacks"]!.uint64Value
    let epoch = tap.requestHistoryReset(
      afterSeekTo: CMTime(seconds: target, preferredTimescale: 48000))
    guard epoch > 0 else { throw GateError("seek 重置请求没有生成 epoch") }
    tap.markProbeEvent(15, at: player.currentTime())
    player.play()
    try await waitForReset(tap, player: player, epoch: epoch,
                           target: target, afterCallback: beforeReset)
    player.pause()
    tap.markProbeEvent(16, at: player.currentTime())
    try await Task.sleep(nanoseconds: 500_000_000)
    // 从 seek begin 起定位第一个目标范围有声块，不能漏掉 reset 前已处理的新数据。
    let trace = tap.traceSnapshot()
    let begin = trace.last(where: { $0["event"]?.intValue == 12 })!
    let completedAtBegin = begin["completed"]!.uint64Value
    guard trace.allSatisfy({ row in
      let entered = row["entered"]!.uint64Value
      let completed = row["completed"]!.uint64Value
      return row["inFlight"]!.uint64Value <= 1 && entered >= completed && entered - completed <= 1
    }) else {
      throw GateError("出现并发或异常回调边界，不能确认首个目标PCM的reset顺序")
    }
    let report = tap.snapshot()
    let block = report["maximumCallbackFrames"]!.doubleValue / report["sampleRate"]!.doubleValue
    let firstTarget = trace.first { row in
      guard row["event"]?.intValue == 1, row["callback"]!.uint64Value > completedAtBegin,
            row["nonzeroSamples"]!.uint64Value > 0,
            row["startScale"]!.doubleValue > 0, row["durationScale"]!.doubleValue > 0 else { return false }
      let start = row["startValue"]!.doubleValue / row["startScale"]!.doubleValue
      let duration = row["durationValue"]!.doubleValue / row["durationScale"]!.doubleValue
      return start >= target - block && start < target + 1 &&
        start + duration + 1 / report["sampleRate"]!.doubleValue >= target
    }
    guard let firstTarget,
          firstTarget["callback"]!.uint64Value == report["resetCallback"]!.uint64Value,
          firstTarget["resetConsumed"]!.uint64Value == epoch else {
      throw GateError("第一个目标有声PCM未消费对应reset，不能进入有状态DSP：\(String(describing: firstTarget))")
    }
  }

  private func verify(_ snapshot: [String: NSNumber], sampleRate: Int,
                      context: String) throws {
    // AVFoundation 可以重采样；首门记录实际采样率，后续 DSP 必须据此配置。
    guard snapshot["formatSupported"]?.boolValue == true,
          [44100, 48000].contains(snapshot["sampleRate"]?.intValue ?? 0),
          snapshot["channels"]?.intValue == 2,
          snapshot["status"]?.intValue == 0,
          (snapshot["callbacks"]?.uint64Value ?? 0) > 1,
          (snapshot["processedFrames"]?.uint64Value ?? 0) >= 4096 else {
      throw GateError("\(context), source=\(sampleRate): invalid PCM report \(snapshot)")
    }
    let input = snapshot["inputEnergy"]?.doubleValue ?? 0
    let output = snapshot["outputEnergy"]?.doubleValue ?? 0
    guard input > 0, abs(output / input - 0.25) < 0.002 else {
      throw GateError("\(context): PCM gain was not applied to real audio, energy \(input)/\(output)")
    }
  }

  private func verifyAllFormats(preEffects: Bool) async throws {
    try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
    try AVAudioSession.sharedInstance().setActive(true)
    let directory = try fixtureDirectory()
    let fixtures = try JSONDecoder().decode([Fixture].self,
      from: Data(contentsOf: directory.appendingPathComponent("manifest.json")))
    XCTAssertEqual(fixtures.count, 8, "必须覆盖全部 44.1/48kHz × WAV/MP3/AAC/FLAC")
    let server = try PcmHTTPFixtureServer(directory: directory)
    try await server.start()
    defer { server.stop() }
    var completed = 0
    for remote in [false, true] {
      for fixture in fixtures {
        let context = "\(preEffects ? "pre" : "post")/\(remote ? "http" : "local")/\(fixture.name)"
        let url = remote ? server.url(fixture.name) : directory.appendingPathComponent(fixture.name)
        let item = AVPlayerItem(url: url)
        let tap = LukMusicPcmTap()
        tap.probeGain = 0.5
        tap.probePreEffects = preEffects
        let player = AVQueuePlayer()
        defer {
          player.pause()
          player.removeAllItems()
          tap.detach()
        }
        do {
          try await attach(tap, to: item)
          player.insert(item, after: nil)
          player.play()
          try await waitForFrames(tap, player: player)
          // 暂停后读取累计能量，避免取两次原子读时跨入同一回调。
          player.pause()
          try await Task.sleep(nanoseconds: 300_000_000)
          try verify(tap.snapshot(), sampleRate: fixture.sampleRate, context: context)
          completed += 1
          print("LUKMUSIC_IOS_PCM_PASS=\(context):\(tap.snapshot())")
        } catch {
          XCTFail("\(context): \(error)")
          print("LUKMUSIC_IOS_PCM_FAILURE=\(context):\(error)")
        }
      }
    }
    XCTAssertEqual(completed, 16, "格式失败不能静默跳过或截断其余验收项")
  }

  func testAllPostEffectsLocalAndHTTPFormatsProduceModifiedPCM() async throws {
    try await verifyAllFormats(preEffects: false)
  }

  func testAllPreEffectsLocalAndHTTPFormatsProduceModifiedPCM() async throws {
    try await verifyAllFormats(preEffects: true)
  }

  private func verifyPause(preEffects: Bool) async throws {
    try await runLifecycle("pause", preEffects: preEffects) { server, player, tap in
      try await startProbe("probe-48000.m4a", server: server, player: player, tap: tap)
      tap.markProbeEvent(11, at: player.currentTime())
      try await pauseAndDrain(player, tap: tap)
      let pausedPosition = player.currentTime().seconds
      let beforeResume = tap.snapshot()["nonzeroSamples"]!.uint64Value
      tap.markProbeEvent(20, at: player.currentTime())
      player.play()
      try await waitForFrames(tap, player: player, from: pausedPosition,
                              afterNonzeroSamples: beforeResume)
    }
  }

  private func verifyForwardSeek(preEffects: Bool) async throws {
    try await runLifecycle("forward-seek", preEffects: preEffects) { server, player, tap in
      try await startProbe("probe-48000.m4a", server: server, player: player, tap: tap)
      try await probeSeek(6, player: player, tap: tap)
    }
  }

  private func verifyBackwardSeek(preEffects: Bool) async throws {
    try await runLifecycle("backward-seek", preEffects: preEffects) { server, player, tap in
      try await startProbe("probe-48000.m4a", server: server,
                           player: player, tap: tap, initialPosition: 6)
      try await probeSeek(1, player: player, tap: tap)
    }
  }

  private func verifySwitch(preEffects: Bool) async throws {
    try await runLifecycle("switch", preEffects: preEffects) { server, player, tap in
      try await startProbe("probe-48000.m4a", server: server, player: player, tap: tap)
      tap.markProbeEvent(17, at: player.currentTime())
      player.pause()
      player.removeAllItems()
      tap.detach()
      try await Task.sleep(nanoseconds: 300_000_000)
      let oldFrames = tap.snapshot()["processedFrames"]!.uint64Value
      let next = LukMusicPcmTap()
      next.probeGain = 0.5
      next.probePreEffects = preEffects
      defer { player.pause(); player.removeAllItems(); next.detach() }
      try await startProbe("probe-44100.flac", server: server, player: player, tap: next)
      player.pause()
      try await Task.sleep(nanoseconds: 500_000_000)
      try verify(next.snapshot(), sampleRate: 44100, context: "switch")
      guard tap.snapshot()["processedFrames"]!.uint64Value == oldFrames else {
        throw GateError("旧item在换歌后继续处理PCM")
      }
      player.removeAllItems()
      next.detach()
      try await Task.sleep(nanoseconds: 300_000_000)
      try dumpTrace(next, scene: "\(preEffects ? "pre" : "post")-switch-new")
    }
  }

  private func verifyRebuild(preEffects: Bool) async throws {
    try await runLifecycle("rebuild", preEffects: preEffects) { server, player, tap in
      try await startProbe("probe-48000.m4a", server: server, player: player, tap: tap)
      player.pause()
      player.removeAllItems()
      tap.detach()
      try await Task.sleep(nanoseconds: 300_000_000)
      let oldFrames = tap.snapshot()["processedFrames"]!.uint64Value
      let rebuilt = AVQueuePlayer()
      let next = LukMusicPcmTap()
      next.probeGain = 0.5
      next.probePreEffects = preEffects
      defer { rebuilt.pause(); rebuilt.removeAllItems(); next.detach() }
      try await startProbe("probe-48000.mp3", server: server, player: rebuilt, tap: next)
      rebuilt.pause()
      try await Task.sleep(nanoseconds: 500_000_000)
      try verify(next.snapshot(), sampleRate: 48000, context: "rebuild")
      guard tap.snapshot()["processedFrames"]!.uint64Value == oldFrames else {
        throw GateError("旧播放器在重建后继续处理PCM")
      }
      rebuilt.removeAllItems()
      next.detach()
      try await Task.sleep(nanoseconds: 300_000_000)
      try dumpTrace(next, scene: "\(preEffects ? "pre" : "post")-rebuild-new")
    }
  }

  func testPostEffectsPause() async throws { try await verifyPause(preEffects: false) }
  func testPreEffectsPause() async throws { try await verifyPause(preEffects: true) }
  func testPostEffectsForwardSeek() async throws { try await verifyForwardSeek(preEffects: false) }
  func testPreEffectsForwardSeek() async throws { try await verifyForwardSeek(preEffects: true) }
  func testPostEffectsBackwardSeek() async throws { try await verifyBackwardSeek(preEffects: false) }
  func testPreEffectsBackwardSeek() async throws { try await verifyBackwardSeek(preEffects: true) }
  func testPostEffectsSwitch() async throws { try await verifySwitch(preEffects: false) }
  func testPreEffectsSwitch() async throws { try await verifySwitch(preEffects: true) }
  func testPostEffectsRebuild() async throws { try await verifyRebuild(preEffects: false) }
  func testPreEffectsRebuild() async throws { try await verifyRebuild(preEffects: true) }

  // 以下五门独立收证，只回答 PCM 内容连续性；不改变旧首门和 reset 消费条件。
  private struct ReferenceChunk {
    let first: Int
    let frames: Int
    let pts: CMTime
    let format: [String: Any]

    var report: [String: Any] {
      ["first": first, "frames": frames, "ptsValue": pts.value,
       "ptsScale": pts.timescale, "ptsFlags": pts.flags.rawValue,
       "ptsEpoch": pts.epoch, "asbd": format]
    }
  }

  private struct ContentReference {
    var left: [UInt32] = []
    var right: [UInt32] = []
    var chunks: [ReferenceChunk] = []

    func timelineFrame(_ index: Int) -> Double {
      guard let chunk = chunks.last(where: { $0.first <= index }) else { return .nan }
      return chunk.pts.seconds * 48000 + Double(index - chunk.first)
    }

    func indexAtTimelineFrame(_ frame: Double) -> Int? {
      for chunk in chunks {
        let relative = frame - chunk.pts.seconds * 48000
        if relative >= 0, relative < Double(chunk.frames) {
          let offset = Int(relative.rounded())
          return offset < chunk.frames ? chunk.first + offset : nil
        }
      }
      return nil
    }

    func matching(_ words: [UInt32]) -> [Int] {
      guard !words.isEmpty, words.count % 2 == 0,
            words.count / 2 <= left.count else { return [] }
      let frames = words.count / 2
      var matches: [Int] = []
      for start in 0...(left.count - frames) {
        if left[start] != words[0] || right[start] != words[1] { continue }
        var same = true
        for frame in 0..<frames {
          if left[start + frame] != words[frame * 2] ||
             right[start + frame] != words[frame * 2 + 1] {
            same = false
            break
          }
        }
        if same { matches.append(start) }
      }
      return matches
    }

    func hash(start: Int, frames: Int, first: Int, last: Int) -> UInt64? {
      guard first >= 0, last < frames, first <= last,
            start + first >= 0, start + last < left.count else { return nil }
      var hash: UInt64 = 14695981039346656037
      for channel in [left, right] {
        for frame in 0..<frames {
          let word: UInt32 = frame >= first && frame <= last ? channel[start + frame] : 0
          hash = (hash ^ UInt64(word)) &* 1099511628211
        }
      }
      return hash
    }
  }

  private static var exportedReferenceManifests: [String: Data] = [:]

  /// 只在非实时 XCTest 主线程、创建播放器前运行；不触及 tap 音频回调。
  /// 相同完整参考在一个测试进程中仅附一次，失败测试仍保留附件与摘要引用。
  private func exportContentReference(_ reference: ContentReference,
                                      fixtureURL: URL,
                                      requestedStart: Double? = nil) throws -> [String: Any] {
    guard !reference.left.isEmpty, reference.left.count == reference.right.count,
          reference.left.count <= 1_048_576 else {
      throw GateError("完整参考导出帧数无效或超过8MiB预算")
    }
    // 既有参考读取把Float32LE直接拷入UInt32；显式确认该解释的主机前提。
    guard UInt32(littleEndian: 0x01020304) == 0x01020304 else {
      throw GateError("参考UInt32读取需小端主机，当前主机不能导出为可信位值")
    }
    var interleaved = [UInt32]()
    interleaved.reserveCapacity(reference.left.count * 2)
    for frame in reference.left.indices {
      // 显式写 littleEndian，不能靠本次模拟器或真机的本机字节序猜测文件格式。
      interleaved.append(reference.left[frame].littleEndian)
      interleaved.append(reference.right[frame].littleEndian)
    }
    let pcm = interleaved.withUnsafeBytes { Data($0) }
    let fixture = try Data(contentsOf: fixtureURL)
    func digest(_ data: Data) -> String {
      SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
    let hash = digest(pcm)
    let pcmName = "LukMusic-PCM-reference-\(hash).f32le"
    let manifestName = "LukMusic-PCM-reference-\(hash)-manifest"
    var manifest: [String: Any] = [
      "schemaVersion": 1, "kind": "LukMusicApplePCMReference",
      "fixtureFile": fixtureURL.lastPathComponent,
      "fixtureByteLength": fixture.count, "fixtureSha256": digest(fixture),
      "sampleRate": 48000, "channels": 2, "frameCount": reference.left.count,
      "sampleFormat": "Float32", "byteOrder": "little", "nativeByteOrder": "little",
      "interleaved": true,
      "channelOrder": ["left", "right"], "byteLength": pcm.count,
      "pcmSha256": hash, "completeDecode": true,
      "planarWordsFnv1a64": String(try XCTUnwrap(reference.hash(start: 0,
        frames: reference.left.count, first: 0, last: reference.left.count - 1)), radix: 16),
      "pcmAttachmentName": pcmName, "manifestAttachmentName": manifestName,
      "chunks": reference.chunks.map { $0.report },
      "evidenceRole": "diagnostic_reference_not_a_relaxed_content_gate",
    ]
    if let requestedStart {
      manifest["decodeRange"] = ["requestedStartSeconds": requestedStart,
        "requestedEnd": "positive_infinity", "actualFrames": reference.left.count,
        "note": "AVAssetReader范围解码不保证与AVPlayer定位预取上下文等价"]
    }
    let summary = try JSONSerialization.data(withJSONObject: manifest, options: [.sortedKeys])
    if let previous = Self.exportedReferenceManifests[hash] {
      guard previous == summary else {
        throw GateError("相同PCM摘要关联不同PTS/素材元数据，不能复用附件")
      }
    } else {
      let binary = XCTAttachment(data: pcm, uniformTypeIdentifier: "public.data")
      binary.name = pcmName
      binary.lifetime = .keepAlways
      add(binary)
      let metadata = XCTAttachment(data: summary, uniformTypeIdentifier: "public.json")
      metadata.name = manifestName
      metadata.lifetime = .keepAlways
      add(metadata)
      Self.exportedReferenceManifests[hash] = summary
    }
    print("LUKMUSIC_IOS_PCM_REFERENCE=\(String(decoding: summary, as: UTF8.self))")
    return manifest
  }

  private func decodeContentReference(_ url: URL,
                                      startingAt seconds: Double? = nil) throws -> ContentReference {
    let asset = AVURLAsset(url: url)
    let reader = try AVAssetReader(asset: asset)
    if let seconds {
      reader.timeRange = CMTimeRange(start: CMTime(seconds: seconds, preferredTimescale: 48000),
                                    duration: .positiveInfinity)
    }
    let track = try XCTUnwrap(asset.tracks(withMediaType: .audio).first)
    let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
      AVFormatIDKey: kAudioFormatLinearPCM,
      AVSampleRateKey: 48000,
      AVNumberOfChannelsKey: 2,
      AVLinearPCMBitDepthKey: 32,
      AVLinearPCMIsFloatKey: true,
      AVLinearPCMIsBigEndianKey: false,
      AVLinearPCMIsNonInterleaved: false,
    ])
    output.alwaysCopiesSampleData = false
    guard reader.canAdd(output) else { throw GateError("参考解码器不能添加Float32输出") }
    reader.add(output)
    guard reader.startReading() else {
      throw reader.error ?? GateError("参考解码器启动失败")
    }
    var reference = ContentReference()
    while let sample = output.copyNextSampleBuffer() {
      let frames = CMSampleBufferGetNumSamples(sample)
      let description = try XCTUnwrap(CMSampleBufferGetFormatDescription(sample))
      let asbd = try XCTUnwrap(CMAudioFormatDescriptionGetStreamBasicDescription(description)).pointee
      let format: [String: Any] = [
        "sampleRate": asbd.mSampleRate, "formatID": asbd.mFormatID,
        "flags": asbd.mFormatFlags, "bytesPerFrame": asbd.mBytesPerFrame,
        "channels": asbd.mChannelsPerFrame, "bits": asbd.mBitsPerChannel,
      ]
      guard asbd.mSampleRate == 48000, asbd.mChannelsPerFrame == 2,
            asbd.mFormatID == kAudioFormatLinearPCM, asbd.mBitsPerChannel == 32,
            asbd.mBytesPerFrame == 8,
            asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0,
            asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0,
            asbd.mFormatFlags & kAudioFormatFlagIsBigEndian == 0 else {
        throw GateError("参考解码ASBD不符：\(format)")
      }
      let pts = CMSampleBufferGetPresentationTimeStamp(sample)
      guard pts.isNumeric, frames > 0 else {
        throw GateError("参考解码缺少数值PTS或样本数：\(pts)/\(frames)")
      }
      let block = try XCTUnwrap(CMSampleBufferGetDataBuffer(sample))
      guard CMBlockBufferGetDataLength(block) == frames * 8 else {
        throw GateError("参考PCM长度不等于样本数×声道数×4")
      }
      var words = [UInt32](repeating: 0, count: frames * 2)
      let status = words.withUnsafeMutableBytes { bytes in
        CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: frames * 8,
                                   destination: bytes.baseAddress!)
      }
      guard status == kCMBlockBufferNoErr else {
        throw GateError("参考PCM拷贝失败：\(status)")
      }
      reference.chunks.append(ReferenceChunk(first: reference.left.count,
        frames: frames, pts: pts, format: format))
      for frame in 0..<frames {
        reference.left.append(words[frame * 2])
        reference.right.append(words[frame * 2 + 1])
      }
    }
    guard reader.status == .completed, !reference.left.isEmpty else {
      throw reader.error ?? GateError("参考未完整解码：\(reader.status.rawValue)")
    }
    return reference
  }

  private func contentClock(_ player: AVQueuePlayer, atLeast seconds: Double) async throws {
    let deadline = Date().addingTimeInterval(15)
    while Date() < deadline {
      if let error = player.error ?? player.currentItem?.error { throw error }
      if player.rate > 0, player.timeControlStatus == .playing,
         player.currentTime().seconds >= seconds { return }
      try await Task.sleep(nanoseconds: 50_000_000)
    }
    throw GateError("内容门播放时钟未到\(seconds)：\(player.currentTime().seconds)")
  }

  private func alignContent(_ tap: LukMusicPcmTap, reference: ContentReference,
                            scene: String, initial: Double,
                            seekTarget: Double?) -> ([String: Any], [String]) {
    let trace = tap.traceSnapshot()
    let captured = tap.contentSnapshot()
    let snapshot = tap.snapshot()
    var issues: [String] = []
    var rows: [[String: Any]] = []
    let payloads = Dictionary(uniqueKeysWithValues: captured.compactMap { row -> (Int, [[NSNumber]])? in
      guard let sequence = row["sequence"] as? NSNumber,
            let windows = row["windows"] as? [[NSNumber]] else { return nil }
      return (sequence.intValue, windows)
    })
    let count = snapshot["traceCount"]!.intValue
    if count > snapshot["traceCapacity"]!.intValue || trace.count != count {
      issues.append("固定记录容量溢出或发布不完整：\(trace.count)/\(count)")
    }
    if snapshot["status"]?.intValue != 0 || trace.contains(where: {
      $0["event"]?.intValue == 1 && $0["result"]?.intValue != 0
    }) { issues.append("原生PCM状态或GetSourceAudio返回错误，不能以已匹配片段掩盖") }
    if snapshot["inFlight"]?.intValue != 0 ||
       snapshot["callbacksEntered"]?.uint64Value != snapshot["callbacksCompleted"]?.uint64Value {
      issues.append("提取时仍有未完成回调，记录不能视为完整")
    }
    if reference.chunks.contains(where: { !$0.pts.isNumeric }) {
      issues.append("参考含无效PTS")
    }
    for pair in zip(reference.chunks, reference.chunks.dropFirst()) {
      let expected = pair.0.pts.seconds * 48000 + Double(pair.0.frames)
      if abs(pair.1.pts.seconds * 48000 - expected) > 0.000001 {
        issues.append("参考PTS不连续：\(pair.0.report) -> \(pair.1.report)")
      }
    }
    let seekBegin = trace.first(where: { $0["event"]?.intValue == 12 })
    let seekCompletedBefore = seekBegin?["completed"]?.uint64Value
    let resume = trace.first(where: { $0["event"]?.intValue == 20 })
    let pauseBoundary = trace.first(where: { $0["event"]?.intValue == 21 })
    let removeBoundary = trace.first(where: { $0["event"]?.intValue == 22 })
    var lastContentEnd: Double?
    var matched = 0
    var afterSeek = false
    var firstInEpoch = true
    var zeroDurationContent = 0
    var positiveDurationZeros = 0
    var resumedMatched = 0
    var pauseCallbacks = 0
    var removeCallbacks = 0
    var boundaryInFlightCallbacks = 0
    var pauseZeroDurationContent = 0
    var removeZeroDurationContent = 0
    var pauseContentCallbacks = 0
    var removeContentCallbacks = 0
    var postSeekMatched = 0
    for row in trace where row["event"]?.intValue == 1 && row["returned"]!.intValue > 0 {
      let sequence = row["sequence"]!.intValue
      let callback = row["callback"]!.uint64Value
      let frames = row["returned"]!.intValue
      let startScale = row["startScale"]!.doubleValue
      let durationScale = row["durationScale"]!.doubleValue
      let labelFrame = startScale > 0 ? row["startValue"]!.doubleValue * 48000 / startScale : nil
      let durationFrames = durationScale > 0 ? row["durationValue"]!.doubleValue * 48000 / durationScale : nil
      var evidence: [String: Any] = ["sequence": sequence, "callback": callback,
        "returned": frames, "labelFrame": labelFrame as Any? ?? NSNull(),
        "durationFrames": durationFrames as Any? ?? NSNull(),
        "flagsOut": row["flagsOut"]!, "resetConsumed": row["resetConsumed"]!]
      let afterRemove = removeBoundary.map { callback > $0["entered"]!.uint64Value } ?? false
      let afterPause = !afterRemove && (pauseBoundary.map {
        callback > $0["entered"]!.uint64Value
      } ?? false)
      let inFlightAtBoundary = [pauseBoundary, removeBoundary].compactMap { $0 }.contains {
        callback > $0["completed"]!.uint64Value && callback <= $0["entered"]!.uint64Value
      }
      if afterRemove { removeCallbacks += 1 }
      else if afterPause { pauseCallbacks += 1 }
      if inFlightAtBoundary { boundaryInFlightCallbacks += 1 }
      evidence["controlRegion"] = afterRemove ? "entered_after_remove_marker" :
        afterPause ? "entered_after_pause_marker" : "before_control_markers"
      evidence["inFlightAtControlBoundary"] = inFlightAtBoundary
      if row["inFlight"]!.intValue > 1 || row["entered"]!.uint64Value < row["completed"]!.uint64Value ||
         row["entered"]!.uint64Value - row["completed"]!.uint64Value > 1 {
        issues.append("cb\(callback)：并发/异常边界，不能断言内容顺序")
      }
      guard row["contentCapture"]?.intValue == 1,
            [1, 2].contains(row["contentLayout"]?.intValue ?? 0),
            let windows = payloads[sequence], windows.count == 5 else {
        evidence["classification"] = "missing_capture"
        rows.append(evidence)
        issues.append("cb\(callback)：缺少固定内容采样或布局不支持")
        continue
      }
      let first = row["firstNonzeroFrame"]!.intValue
      let last = row["lastNonzeroFrame"]!.intValue
      let actualHash = UInt64(bitPattern: row["contentHash"]!.int64Value)
      evidence["contentHash"] = String(actualHash, radix: 16)
      evidence["firstNonzeroFrame"] = first
      evidence["lastNonzeroFrame"] = last
      if first < 0 {
        var zeroHash: UInt64 = 14695981039346656037
        for _ in 0..<(frames * 2) { zeroHash = zeroHash &* 1099511628211 }
        let allZero = windows.flatMap { $0 }.allSatisfy { $0.uint32Value == 0 }
        if actualHash != zeroHash || !allZero || row["paddingZeroBits"]!.intValue != 1 {
          issues.append("cb\(callback)：零块的位模式或全块hash不符")
        }
        if let durationFrames, durationFrames > 0 {
          positiveDurationZeros += 1
          issues.append("cb\(callback)：有时间长度的全零PCM不能唯一映射，合法静音仍需独立验收")
        }
        evidence["classification"] = "unmapped_zero_sink"
        rows.append(evidence)
        continue
      }
      let windowStart = row["window3Start"]!.intValue
      let words = windows[3].map { $0.uint32Value }
      let candidates = reference.matching(words).map { $0 - windowStart }
      var verified: [(start: Int, first: Int, last: Int, padding: Bool)] = []
      for candidate in candidates {
        if reference.hash(start: candidate, frames: frames, first: 0, last: frames - 1) == actualHash {
          verified.append((candidate, 0, frames - 1, false))
        } else if row["paddingZeroBits"]!.intValue == 1,
                  reference.hash(start: candidate, frames: frames, first: first, last: last) == actualHash {
          verified.append((candidate, first, last, true))
        }
      }
      evidence["candidateOffsets"] = candidates
      evidence["verifiedCount"] = verified.count
      guard verified.count == 1, let match = verified.first else {
        evidence["classification"] = "unclassified"
        let candidate = candidates.first ?? labelFrame.flatMap { reference.indexAtTimelineFrame($0) }
        if let candidate {
          difference: for window in 0..<windows.count {
            let offset = row["window\(window)Start"]!.intValue
            for sample in 0..<windows[window].count {
              let index = candidate + offset + sample / 2
              if index < 0 || index >= reference.left.count { continue }
              let expected = sample % 2 == 0 ? reference.left[index] : reference.right[index]
              let actual = windows[window][sample].uint32Value
              if expected != actual {
                evidence["firstCapturedDifference"] = ["window": window,
                  "callbackFrame": offset + sample / 2, "referenceFrame": index,
                  "channel": sample % 2, "expectedBits": String(expected, radix: 16),
                  "actualBits": String(actual, radix: 16)]
                break difference
              }
            }
          }
          if evidence["firstCapturedDifference"] == nil {
            evidence["firstCapturedDifference"] = "窗口未包含差异；完整块hash不符，不能猜测内部样本"
          }
        } else {
          evidence["firstCapturedDifference"] = "无可比较参考offset；原始窗口和ASBD/PTS见附件"
        }
        issues.append("cb\(callback)：内容未唯一整块匹配，候选\(candidates)，整块通过\(verified.count)")
        rows.append(evidence)
        continue
      }
      let contentFirst = reference.timelineFrame(match.start + match.first)
      let contentEnd = reference.timelineFrame(match.start + match.last) + 1
      guard contentFirst.isFinite, contentEnd.isFinite else {
        evidence["classification"] = "invalid_reference_time"
        rows.append(evidence)
        issues.append("cb\(callback)：参考内容时间无效")
        continue
      }
      evidence["classification"] = match.padding ? "matched_with_zero_padding" : "matched"
      evidence["referenceOffset"] = match.start
      evidence["contentFirstFrame"] = contentFirst
      evidence["contentEndFrame"] = contentEnd
      let contentBlockStart = contentFirst - Double(match.first)
      evidence["labelMinusContentFrames"] = labelFrame.map { $0 - contentBlockStart } as Any? ?? NSNull()
      if let resume, callback > resume["entered"]!.uint64Value { resumedMatched += 1 }
      if afterRemove { removeContentCallbacks += 1 }
      else if afterPause { pauseContentCallbacks += 1 }
      if durationFrames == 0 {
        zeroDurationContent += 1
        if afterRemove { removeZeroDurationContent += 1 }
        else if afterPause { pauseZeroDurationContent += 1 }
      }
      if let seekCompletedBefore, callback > seekCompletedBefore, !afterSeek {
        let targetFrame = seekTarget! * 48000
        let startsTarget = abs(contentFirst - targetFrame) <= 0.000001
        let continuesOld = lastContentEnd.map { abs(contentFirst - $0) <= 0.000001 } ?? false
        if startsTarget && !continuesOld {
          afterSeek = true
          firstInEpoch = true
          lastContentEnd = nil
        } else if continuesOld && !startsTarget &&
                    !(contentFirst < targetFrame && contentEnd > targetFrame) {
          evidence["seekBoundary"] = "old_contiguous_tail"
        } else {
          evidence["seekBoundary"] = "unclassified_or_ambiguous"
          evidence["targetDeltaFrames"] = contentFirst - targetFrame
          issues.append("cb\(callback)：seek边界内容既非确定旧连续尾部，也非精确目标首帧，内容\(contentFirst)..<\(contentEnd)，目标\(targetFrame)")
          rows.append(evidence)
          matched += 1
          continue
        }
      }
      if firstInEpoch {
        let expectedFirst = (afterSeek ? seekTarget! : initial) * 48000
        evidence["epochFirstDeltaFrames"] = contentFirst - expectedFirst
        if abs(contentFirst - expectedFirst) > 0.000001 {
          issues.append("cb\(callback)：\(afterSeek ? "seek" : "起播")首内容帧\(contentFirst)，应为\(expectedFirst)，差\(contentFirst - expectedFirst)帧")
        }
        if afterSeek, row["resetConsumed"]?.uint64Value != snapshot["resetRequested"]?.uint64Value {
          issues.append("cb\(callback)：首目标内容块未先消费对应reset")
        }
        firstInEpoch = false
      }
      if let lastContentEnd {
        evidence["contentGapFrames"] = contentFirst - lastContentEnd
        if abs(contentFirst - lastContentEnd) > 0.000001 {
          issues.append("cb\(callback)：相邻内容gap/overlap=\(contentFirst - lastContentEnd)帧")
        }
      }
      lastContentEnd = contentEnd
      if afterSeek { postSeekMatched += 1 }
      matched += 1
      rows.append(evidence)
    }
    if matched < 2 { issues.append("唯一整块内容不足2块：\(matched)") }
    if seekTarget != nil && (!afterSeek || postSeekMatched < 2) {
      issues.append("缺少seek后从精确目标起连续的至少两块内容：\(postSeekMatched)")
    }
    if scene == "pause-resume" && (resume == nil || resumedMatched < 2) {
      issues.append("恢复播放后缺少至少两个新内容块：\(resumedMatched)")
    }
    if scene == "baseline" {
      let expectedEnd = reference.timelineFrame(reference.left.count - 1) + 1
      if lastContentEnd == nil || abs(lastContentEnd! - expectedEnd) > 0.000001 {
        issues.append("连续基线未完整覆盖参考尾部：\(String(describing: lastContentEnd))/\(expectedEnd)")
      }
    }
    let prepares = trace.filter { $0["event"]?.intValue == 2 }
    if prepares.isEmpty || prepares.contains(where: {
      $0["sampleRate"]?.intValue != 48000 || $0["channels"]?.intValue != 2
    }) { issues.append("tap prepare缺失或非48k双声道，不能与参考直接bit匹配") }
    let report: [String: Any] = ["scene": scene, "matchedCallbacks": matched,
      "zeroDurationContentCallbacks": zeroDurationContent,
      "positiveDurationZeroCallbacks": positiveDurationZeros,
      "resumedMatchedCallbacks": resumedMatched,
      "pauseBoundary": pauseBoundary as Any? ?? NSNull(),
      "removeBoundary": removeBoundary as Any? ?? NSNull(),
      "afterPauseCallbacks": pauseCallbacks, "afterRemoveCallbacks": removeCallbacks,
      "afterPauseContentCallbacks": pauseContentCallbacks,
      "afterRemoveContentCallbacks": removeContentCallbacks,
      "inFlightAtControlBoundaryCallbacks": boundaryInFlightCallbacks,
      "pauseZeroDurationContentCallbacks": pauseZeroDurationContent,
      "removeZeroDurationContentCallbacks": removeZeroDurationContent,
      "removeTailBranch": removeZeroDurationContent > 0 ? "observed_and_matched" : "not_reproduced",
      "postSeekMatchedCallbacks": postSeekMatched,
      "referenceFrames": reference.left.count,
      "referenceChunks": reference.chunks.map { $0.report },
      "prepare": prepares, "snapshot": snapshot, "alignment": rows,
      "trace": trace, "capturedWindows": captured, "issues": issues,
      "legalSilenceGate": "pending_not_covered"]
    return (report, issues)
  }

  private func runContentScene(_ scene: String, initial: Double = 0,
                               seekTarget: Double? = nil) async throws {
    try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
    try AVAudioSession.sharedInstance().setActive(true)
    let directory = try fixtureDirectory()
    var reference: ContentReference?
    var referenceError: Error?
    do { reference = try decodeContentReference(directory.appendingPathComponent("probe-48000.m4a")) }
    catch { referenceError = error }
    let server = try PcmHTTPFixtureServer(directory: directory)
    try await server.start()
    let tap = LukMusicPcmTap()
    tap.probePreEffects = true
    tap.probeContentCapture = true
    tap.probeGain = 0.5
    let player = AVQueuePlayer()
    var executionError: Error?
    do {
      let item = AVPlayerItem(url: server.url("probe-48000.m4a"))
      try await attach(tap, to: item)
      player.insert(item, after: nil)
      if initial > 0 {
        let result = await withCheckedContinuation { continuation in
          player.seek(to: CMTime(seconds: initial, preferredTimescale: 48000),
                      toleranceBefore: .zero, toleranceAfter: .zero) {
            continuation.resume(returning: $0)
          }
        }
        guard result else { throw GateError("内容门初始seek失败") }
      }
      tap.markProbeEvent(10, at: player.currentTime())
      player.play()
      try await contentClock(player, atLeast: initial + 0.3)
      tap.markProbeEvent(18, at: player.currentTime())
      if scene == "baseline" {
        let deadline = Date().addingTimeInterval(12)
        while Date() < deadline && player.currentItem != nil {
          if let error = player.error ?? item.error { throw error }
          try await Task.sleep(nanoseconds: 50_000_000)
        }
        guard player.currentItem == nil else { throw GateError("连续参考播放未自然结束") }
      } else if let seekTarget {
        player.pause()
        tap.markProbeEvent(11, at: player.currentTime())
        tap.markProbeEvent(12, at: CMTime(seconds: seekTarget, preferredTimescale: 48000))
        let result = await withCheckedContinuation { continuation in
          player.seek(to: CMTime(seconds: seekTarget, preferredTimescale: 48000),
                      toleranceBefore: .zero, toleranceAfter: .zero) {
            tap.markProbeEvent(13, at: CMTime(seconds: seekTarget, preferredTimescale: 48000))
            continuation.resume(returning: $0)
          }
        }
        guard result else { throw GateError("内容门seek失败") }
        _ = tap.requestHistoryReset(afterSeekTo: CMTime(seconds: seekTarget, preferredTimescale: 48000))
        tap.markProbeEvent(15, at: player.currentTime())
        player.play()
        try await contentClock(player, atLeast: seekTarget + 0.3)
        tap.markProbeEvent(16, at: player.currentTime())
      } else if scene == "pause-resume" {
        player.pause()
        let position = player.currentTime().seconds
        tap.markProbeEvent(11, at: player.currentTime())
        try await Task.sleep(nanoseconds: 600_000_000)
        guard player.rate == 0, player.timeControlStatus == .paused,
              abs(player.currentTime().seconds - position) <= 0.02 else {
          throw GateError("内容门暂停时钟仍推进")
        }
        tap.markProbeEvent(20, at: player.currentTime())
        player.play()
        try await contentClock(player, atLeast: position + 0.3)
        tap.markProbeEvent(18, at: player.currentTime())
      }
    } catch { executionError = error }
    // 分别标记调用完成的边界；在途回调单列，不能把 pause 尾块说成 remove 尾块。
    player.pause()
    tap.markProbeEvent(21, at: player.currentTime())
    try? await Task.sleep(nanoseconds: 600_000_000)
    let beforeRemove = player.currentTime()
    player.removeAllItems()
    tap.detach()
    tap.markProbeEvent(22, at: beforeRemove)
    try? await Task.sleep(nanoseconds: 300_000_000)
    server.stop()
    var report: [String: Any]
    var issues: [String]
    if let reference {
      (report, issues) = alignContent(tap, reference: reference, scene: scene,
                                     initial: initial, seekTarget: seekTarget)
    } else {
      issues = ["离线参考失败，已保留独立播放原始证据：\(String(describing: referenceError))"]
      report = ["scene": scene, "referenceFrames": 0, "prepare": tap.traceSnapshot().filter {
        $0["event"]?.intValue == 2
      }, "alignment": [], "trace": tap.traceSnapshot(),
        "capturedWindows": tap.contentSnapshot(), "snapshot": tap.snapshot()]
    }
    if let executionError { issues.insert("执行失败：\(executionError)", at: 0) }
    var attachmentReport = report
    attachmentReport["issues"] = issues
    let data = try JSONSerialization.data(withJSONObject: attachmentReport, options: [.sortedKeys])
    let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.json")
    attachment.name = "LukMusic-PCM-content-\(scene)"
    attachment.lifetime = .keepAlways
    add(attachment)
    let concise: [String: Any] = ["scene": scene,
      "referenceFrames": reference?.left.count ?? 0,
      "referenceFirstChunk": reference?.chunks.first?.report as Any? ?? NSNull(),
      "prepare": report["prepare"]!, "alignment": report["alignment"]!, "issues": issues,
      "afterPauseCallbacks": report["afterPauseCallbacks"] ?? NSNull(),
      "afterRemoveCallbacks": report["afterRemoveCallbacks"] ?? NSNull(),
      "afterPauseContentCallbacks": report["afterPauseContentCallbacks"] ?? NSNull(),
      "afterRemoveContentCallbacks": report["afterRemoveContentCallbacks"] ?? NSNull(),
      "pauseZeroDurationContentCallbacks": report["pauseZeroDurationContentCallbacks"] ?? NSNull(),
      "removeZeroDurationContentCallbacks": report["removeZeroDurationContentCallbacks"] ?? NSNull(),
      "removeTailBranch": report["removeTailBranch"] ?? NSNull(),
      "legalSilenceGate": "pending_not_covered"]
    let summary = try JSONSerialization.data(withJSONObject: concise, options: [.sortedKeys])
    print("LUKMUSIC_IOS_PCM_CONTENT=\(String(decoding: summary, as: UTF8.self))")
    guard issues.isEmpty else {
      throw GateError("\(scene)：内容门失败，\(issues.count)项：\(issues.joined(separator: "; "))")
    }
    if scene == "stop-tail", report["removeTailBranch"] as? String != "observed_and_matched" {
      print("LUKMUSIC_IOS_PCM_CONTENT_NOT_REPRODUCED=stop-tail/remove-duration0-content")
      throw XCTSkip("本轮remove完成后未复现duration=0有声尾块；已保留pause/remove边界证据，此分支尚未通过")
    }
    print("LUKMUSIC_IOS_PCM_CONTENT_PASS=\(scene)")
  }

  func testPreEffectsContentBaseline() async throws {
    try await runContentScene("baseline")
  }
  func testPreEffectsContentPauseResume() async throws {
    try await runContentScene("pause-resume")
  }
  func testPreEffectsContentForwardSeek() async throws {
    try await runContentScene("forward-seek", seekTarget: 6)
  }
  func testPreEffectsContentBackwardSeek() async throws {
    try await runContentScene("backward-seek", initial: 6, seekTarget: 1)
  }
  func testPreEffectsContentStopTail() async throws {
    try await runContentScene("stop-tail")
  }

  // 方案 A 的六个独立对照；不复用 tap 对象，避免 attach 换掉旧 state 后丢失尾回调。
  private enum ContentRecovery: String {
    case coldStart, freshItem, reattachedTap
  }

  private func recoveryTap() -> LukMusicPcmTap {
    let tap = LukMusicPcmTap()
    tap.probePreEffects = true
    tap.probeContentCapture = true
    tap.probeGain = 0.5
    return tap
  }

  private func attachRecoveryTap(_ tap: LukMusicPcmTap, to item: AVPlayerItem) async throws {
    let ready = expectation(description: "独立 tap 挂接完成")
    var completed = false
    var failure: Error?
    tap.attach(to: item) { error in
      failure = error
      completed = true
      tap.markProbeEvent(31, at: item.currentTime())
      ready.fulfill()
    }
    // attach 同步创建 state，随后才异步设置 audioMix；在新 state 上标记，不能在调用前标记。
    tap.markProbeEvent(30, at: item.currentTime())
    await fulfillment(of: [ready], timeout: 15)
    guard completed else { throw GateError("独立 tap 挂接超时") }
    if let failure { throw failure }
  }

  private func seekRecoveryTarget(_ target: Double, player: AVQueuePlayer,
                                  tap: LukMusicPcmTap) async throws {
    guard player.rate == 0 else { throw GateError("初始精确定位前播放器没有暂停") }
    let position = CMTime(seconds: target, preferredTimescale: 48000)
    tap.markProbeEvent(32, at: position)
    let sought = await withCheckedContinuation { continuation in
      player.seek(to: position, toleranceBefore: .zero, toleranceAfter: .zero) {
        tap.markProbeEvent(33, at: position)
        continuation.resume(returning: $0)
      }
    }
    guard sought, player.rate == 0, player.currentTime().isNumeric,
          abs(player.currentTime().seconds * 48000 - target * 48000) <= 0.000001 else {
      throw GateError("暂停状态精确定位失败：target=\(target),clock=\(player.currentTime())")
    }
  }

  private func settleRecoveryTap(_ tap: LukMusicPcmTap, at position: CMTime) async throws {
    let deadline = Date().addingTimeInterval(3)
    var lastEntered = tap.snapshot()["callbacksEntered"]!.uint64Value
    var stableSince = Date()
    while Date() < deadline {
      try await Task.sleep(nanoseconds: 50_000_000)
      let snapshot = tap.snapshot()
      let entered = snapshot["callbacksEntered"]!.uint64Value
      if entered != lastEntered || snapshot["inFlight"]!.intValue != 0 ||
         snapshot["callbacksCompleted"]!.uint64Value != entered {
        lastEntered = entered
        stableSince = Date()
      } else if Date().timeIntervalSince(stableSince) >= 0.3 {
        tap.markProbeEvent(38, at: position)
        return
      }
    }
    throw GateError("卸载 tap 后回调未在有界观察内稳定：\(tap.snapshot())")
  }

  private func alignRecoveryContent(_ tap: LukMusicPcmTap, reference: ContentReference,
                                    generation: String, target: Double) -> ([String: Any], [String]) {
    let trace = tap.traceSnapshot()
    let captured = tap.contentSnapshot()
    let snapshot = tap.snapshot()
    let callbacks = trace.filter { $0["event"]?.intValue == 1 }
    var issues: [String] = []
    var rows: [[String: Any]] = []
    let count = snapshot["traceCount"]!.intValue
    if count > snapshot["traceCapacity"]!.intValue || trace.count != count ||
       trace.enumerated().contains(where: { $0.element["sequence"]!.intValue != $0.offset + 1 }) {
      issues.append("固定记录容量溢出或序列不完整：\(trace.count)/\(count)")
    }
    if snapshot["inFlight"]!.intValue != 0 ||
       snapshot["callbacksEntered"]!.uint64Value != snapshot["callbacksCompleted"]!.uint64Value ||
       UInt64(callbacks.count) != snapshot["callbacksEntered"]!.uint64Value ||
       callbacks.enumerated().contains(where: { $0.element["callback"]!.intValue != $0.offset + 1 }) {
      issues.append("回调缺失、未完成或序号不连续，不能只验已发布片段")
    }
    if snapshot["status"]!.intValue != 0 || callbacks.contains(where: { $0["result"]!.intValue != 0 }) {
      issues.append("原生PCM或GetSourceAudio返回错误")
    }
    if trace.contains(where: {
      let entered = $0["entered"]!.uint64Value
      let completed = $0["completed"]!.uint64Value
      return $0["inFlight"]!.intValue > 1 || entered < completed || entered - completed > 1
    }) { issues.append("存在并发或异常回调边界，不能断言内容先后顺序") }
    for pair in zip(reference.chunks, reference.chunks.dropFirst()) {
      if !pair.0.pts.isNumeric || !pair.1.pts.isNumeric ||
         abs(pair.1.pts.seconds * 48000 - pair.0.pts.seconds * 48000 - Double(pair.0.frames)) > 0.000001 {
        issues.append("Apple完整参考的PTS不连续")
      }
    }
    let prepares = trace.filter { $0["event"]?.intValue == 2 }
    if prepares.isEmpty || prepares.contains(where: {
      let flags = $0["formatFlags"]!.uint32Value
      return $0["sampleRate"]!.intValue != 48000 || $0["channels"]!.intValue != 2 ||
      $0["formatID"]!.uint32Value != kAudioFormatLinearPCM || $0["bitsPerChannel"]!.intValue != 32 ||
      flags & kAudioFormatFlagIsFloat == 0 || flags & kAudioFormatFlagIsBigEndian != 0 ||
      $0["bytesPerFrame"]!.intValue != (flags & kAudioFormatFlagIsNonInterleaved != 0 ? 4 : 8)
    }) { issues.append("tap prepare缺失或不是48k双声道Float32参考格式") }
    let markerEvents = [30, 31, 32, 33, 34, 18, 35, 36, 37, 38]
    for event in markerEvents where trace.filter({ $0["event"]!.intValue == event }).count != 1 {
      issues.append("控制边界\(event)缺失或重复")
    }
    let markers = markerEvents.compactMap { event in trace.first { $0["event"]!.intValue == event } }
    for pair in zip(markers, markers.dropFirst()) where pair.0["sequence"]!.intValue >= pair.1["sequence"]!.intValue {
      issues.append("控制边界顺序错误：\(pair.0["event"]!)->\(pair.1["event"]!)")
    }
    let seekBegin = trace.first { $0["event"]!.intValue == 32 }
    let seekEnd = trace.first { $0["event"]!.intValue == 33 }
    let bound = trace.first { $0["event"]!.intValue == 31 }
    let detached = trace.first { $0["event"]!.intValue == 37 }
    let settled = trace.first { $0["event"]!.intValue == 38 }
    if let settled, callbacks.contains(where: {
      $0["callback"]!.uint64Value > settled["entered"]!.uint64Value
    }) { issues.append("旧世代稳定边界之后仍有新回调；不能确认世代隔离") }
    var payloads: [Int: [[NSNumber]]] = [:]
    for capture in captured {
      guard let sequence = capture["sequence"] as? NSNumber,
            let windows = capture["windows"] as? [[NSNumber]],
            payloads[sequence.intValue] == nil else {
        issues.append("内容窗口缺字段或重复序号")
        continue
      }
      payloads[sequence.intValue] = windows
    }
    let captureSequences = Set(trace.filter { $0["contentCapture"]?.intValue == 1 }.map { $0["sequence"]!.intValue })
    if Set(payloads.keys) != captureSequences { issues.append("内容窗口与trace捕获记录不一一对应") }
    var preseekEnd: Double?
    var targetEnd: Double?
    var targetBlocks = 0
    var followingWholeBlocks = 0
    var firstTargetRegion: String?
    var preseekBlocks = 0
    var tailBlocks = 0
    var detachedBlocks = 0
    for row in callbacks {
      let callback = row["callback"]!.uint64Value
      let sequence = row["sequence"]!.intValue
      let frames = row["returned"]!.intValue
      let beforeSeek = seekBegin.map { callback <= $0["completed"]!.uint64Value } ?? false
      let afterSeek = seekEnd.map { callback > $0["entered"]!.uint64Value } ?? false
      let region = beforeSeek ? "before_seek" : afterSeek ? "entered_after_seek_complete" : "seek_inflight"
      let afterDetach = detached.map { callback > $0["entered"]!.uint64Value } ?? false
      var evidence: [String: Any] = ["sequence": sequence, "callback": callback,
        "returned": frames, "controlRegion": region, "enteredAfterDetach": afterDetach]
      evidence["inFlightAtSeekBegin"] = seekBegin.map {
        callback > $0["completed"]!.uint64Value && callback <= $0["entered"]!.uint64Value
      } ?? false
      evidence["bindingRegion"] = bound.map {
        callback <= $0["completed"]!.uint64Value ? "completed_before_binding_complete" :
          callback > $0["entered"]!.uint64Value ? "entered_after_binding_complete" : "binding_inflight"
      } ?? "missing_binding_boundary"
      if afterDetach { detachedBlocks += 1 }
      guard frames >= 0, frames <= row["requested"]!.intValue else {
        evidence["classification"] = "invalid_returned_frames"
        rows.append(evidence)
        issues.append("cb\(callback)：返回帧数越界")
        continue
      }
      if frames == 0 {
        evidence["classification"] = "empty_callback"
        rows.append(evidence)
        continue
      }
      guard row["contentCapture"]!.intValue == 1,
            [1, 2].contains(row["contentLayout"]!.intValue),
            let windows = payloads[sequence], windows.count == 5,
            windows.enumerated().allSatisfy({
              let offset = row["window\($0.offset)Start"]!.intValue
              let count = row["window\($0.offset)Count"]!.intValue
              return count >= 0 && count <= 32 && offset >= 0 && offset + count <= frames &&
                $0.element.count == count * 2
            }) else {
        evidence["classification"] = "missing_capture"
        rows.append(evidence)
        issues.append("cb\(callback)：整块hash或五个固定窗口缺失/不完整")
        continue
      }
      let first = row["firstNonzeroFrame"]!.intValue
      let last = row["lastNonzeroFrame"]!.intValue
      let actualHash = UInt64(bitPattern: row["contentHash"]!.int64Value)
      evidence["contentHash"] = String(actualHash, radix: 16)
      evidence["firstNonzeroFrame"] = first
      evidence["lastNonzeroFrame"] = last
      if first < 0 {
        var zeroHash: UInt64 = 14695981039346656037
        for _ in 0..<(frames * 2) { zeroHash = zeroHash &* 1099511628211 }
        if actualHash != zeroHash || row["paddingZeroBits"]!.intValue != 1 ||
           !windows.flatMap({ $0 }).allSatisfy({ $0.uint32Value == 0 }) {
          issues.append("cb\(callback)：全零块的位模式或完整hash不符")
        }
        if row["durationScale"]!.intValue <= 0 || row["durationValue"]!.int64Value != 0 {
          issues.append("cb\(callback)：非零时长/无效时长的全零块不可唯一映射；合法静音仍待独立验收")
        }
        evidence["classification"] = "unmapped_zero_sink"
        rows.append(evidence)
        continue
      }
      guard first < frames, last >= first, last < frames else {
        issues.append("cb\(callback)：非零内容范围越界")
        evidence["classification"] = "invalid_content_range"
        rows.append(evidence)
        continue
      }
      let candidates = reference.matching(windows[3].map { $0.uint32Value }).map {
        $0 - row["window3Start"]!.intValue
      }
      var verified: [(start: Int, first: Int, last: Int, padding: Bool)] = []
      for candidate in candidates {
        if reference.hash(start: candidate, frames: frames, first: 0, last: frames - 1) == actualHash {
          verified.append((candidate, 0, frames - 1, false))
        } else if row["paddingZeroBits"]!.intValue == 1,
                  reference.hash(start: candidate, frames: frames, first: first, last: last) == actualHash {
          verified.append((candidate, first, last, true))
        }
      }
      evidence["candidateOffsets"] = candidates
      evidence["verifiedCount"] = verified.count
      guard verified.count == 1, let match = verified.first else {
        evidence["classification"] = "unclassified"
        rows.append(evidence)
        issues.append("cb\(callback)：未唯一整块bit/hash匹配，候选\(candidates)，通过\(verified.count)")
        continue
      }
      let firstFrame = reference.timelineFrame(match.start + match.first)
      let endFrame = reference.timelineFrame(match.start + match.last) + 1
      evidence["classification"] = match.padding ? "matched_with_zero_padding" : "matched"
      evidence["referenceOffset"] = match.start
      evidence["contentFirstFrame"] = firstFrame
      evidence["contentEndFrame"] = endFrame
      if beforeSeek {
        evidence["epoch"] = "binding_prefetch"
        if let preseekEnd, abs(firstFrame - preseekEnd) > 0.000001 {
          issues.append("cb\(callback)：定位前预取gap/overlap=\(firstFrame - preseekEnd)帧")
        }
        preseekEnd = endFrame
        preseekBlocks += 1
      } else if let previous = targetEnd {
        evidence["epoch"] = "target"
        evidence["contentGapFrames"] = firstFrame - previous
        if abs(firstFrame - previous) > 0.000001 {
          issues.append("cb\(callback)：目标世代gap/overlap=\(firstFrame - previous)帧")
        }
        targetEnd = endFrame
        targetBlocks += 1
        if targetBlocks <= 3, !match.padding, abs(firstFrame - previous) <= 0.000001 {
          followingWholeBlocks += 1
        }
      } else {
        let exactTarget = abs(firstFrame - target * 48000) <= 0.000001
        let oldContinuation = preseekEnd.map { abs(firstFrame - $0) <= 0.000001 } ?? false
        if exactTarget && !oldContinuation {
          evidence["epoch"] = "target_first"
          targetEnd = endFrame
          targetBlocks = 1
          firstTargetRegion = region
        } else if !afterSeek, oldContinuation, !exactTarget,
                  !(firstFrame < target * 48000 && endFrame > target * 48000) {
          evidence["epoch"] = "proven_preseek_tail"
          preseekEnd = endFrame
          tailBlocks += 1
        } else {
          evidence["epoch"] = "unclassified_seek_boundary"
          evidence["targetDeltaFrames"] = firstFrame - target * 48000
          issues.append("cb\(callback)：既非精确目标首帧，也非seek完成前已证明的连续预取尾：\(firstFrame)..<\(endFrame)，目标\(target * 48000)")
        }
      }
      rows.append(evidence)
    }
    if targetBlocks < 3 || followingWholeBlocks < 2 {
      issues.append("缺少精确目标首块及随后至少两个完整参考hash连续块：\(targetBlocks)/\(followingWholeBlocks)")
    }
    let report: [String: Any] = ["generation": generation, "targetSeconds": target,
      "positioningOperation": target == 0 ? "enqueue_at_zero" : "exact_seek_while_paused",
      "targetFirstRegion": firstTargetRegion as Any? ?? NSNull(),
      "targetMatchedCallbacks": targetBlocks, "followingWholeCallbacks": followingWholeBlocks,
      "preseekMatchedCallbacks": preseekBlocks, "preseekTailCallbacks": tailBlocks,
      "callbacksEnteredAfterDetach": detachedBlocks, "prepare": prepares,
      "referenceFrames": reference.left.count, "referenceChunks": reference.chunks.map { $0.report },
      "alignment": rows, "trace": trace, "capturedWindows": captured, "snapshot": snapshot,
      "issues": issues, "legalSilenceGate": "pending_not_covered",
      "statefulDSPGate": "pending_not_enabled"]
    return (report, issues)
  }

  private func runContentRecovery(_ scene: String, mode: ContentRecovery,
                                  initial: Double, target: Double,
                                  fixtureName: String = "probe-48000.m4a",
                                  exportRangeReference: Bool = false) async throws {
    try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
    try AVAudioSession.sharedInstance().setActive(true)
    let directory = try fixtureDirectory()
    var reference: ContentReference?
    var referenceError: Error?
    do { reference = try decodeContentReference(directory.appendingPathComponent(fixtureName)) }
    catch { referenceError = error }
    var referenceExport: [String: Any]?
    var rangeReferenceExport: [String: Any]?
    var referenceExportIssues: [String] = []
    if let reference {
      do {
        referenceExport = try exportContentReference(reference,
          fixtureURL: directory.appendingPathComponent(fixtureName))
      } catch { referenceExportIssues.append("完整参考导出失败：\(error)") }
    }
    if exportRangeReference {
      do {
        let rangeReference = try decodeContentReference(directory.appendingPathComponent(fixtureName),
                                                       startingAt: initial)
        rangeReferenceExport = try exportContentReference(rangeReference,
          fixtureURL: directory.appendingPathComponent(fixtureName), requestedStart: initial)
      } catch { referenceExportIssues.append("独立范围参考导出失败：\(error)") }
    }
    let server = try PcmHTTPFixtureServer(directory: directory)
    try await server.start()
    let asset = AVURLAsset(url: server.url(fixtureName))
    let player = AVQueuePlayer()
    var generations: [(name: String, tap: LukMusicPcmTap, target: Double)] = []
    var items: [AVPlayerItem] = []
    var detached = Set<String>()
    var executionIssues: [String] = referenceExportIssues
    do {
      let firstItem = AVPlayerItem(asset: asset)
      items.append(firstItem)
      let firstTap = recoveryTap()
      let firstName = mode == .coldStart ? "target" : "old"
      generations.append((firstName, firstTap, initial))
      try await attachRecoveryTap(firstTap, to: firstItem)
      // 零起播无须多做一次 seek；32/33 标记入队边界，目标PCM预取仍全部计入。
      if initial == 0 { firstTap.markProbeEvent(32, at: .zero) }
      player.insert(firstItem, after: nil)
      if initial == 0 {
        firstTap.markProbeEvent(33, at: player.currentTime())
      } else {
        try await seekRecoveryTarget(initial, player: player, tap: firstTap)
      }
      firstTap.markProbeEvent(34, at: player.currentTime())
      player.play()
      try await contentClock(player, atLeast: initial + 0.3)
      firstTap.markProbeEvent(18, at: player.currentTime())
      if mode != .coldStart {
        player.pause()
        let oldPosition = player.currentTime()
        firstTap.markProbeEvent(35, at: oldPosition)
        if mode == .freshItem {
          player.removeAllItems()
          firstTap.markProbeEvent(39, at: oldPosition)
        }
        firstTap.markProbeEvent(36, at: oldPosition)
        firstTap.detach()
        detached.insert(firstName)
        firstTap.markProbeEvent(37, at: oldPosition)
        try await settleRecoveryTap(firstTap, at: oldPosition)
        // A2 必须先卸旧 tap；新 tap 挂接后再次 old.detach 会清掉同一 item 的新 audioMix。
        let nextItem = mode == .freshItem ? AVPlayerItem(asset: asset) : firstItem
        if mode == .freshItem { items.append(nextItem) }
        guard nextItem.asset === asset else { throw GateError("对照没有复用同一AVAsset") }
        let nextTap = recoveryTap()
        generations.append(("new", nextTap, target))
        try await attachRecoveryTap(nextTap, to: nextItem)
        if mode == .freshItem { player.insert(nextItem, after: nil) }
        guard player.currentItem === nextItem else { throw GateError("新世代不是当前播放item") }
        try await seekRecoveryTarget(target, player: player, tap: nextTap)
        nextTap.markProbeEvent(34, at: player.currentTime())
        player.play()
        try await contentClock(player, atLeast: target + 0.3)
        nextTap.markProbeEvent(18, at: player.currentTime())
      }
    } catch { executionIssues.append("执行失败：\(error)") }
    player.pause()
    let finalPosition = player.currentTime()
    for generation in generations where !detached.contains(generation.name) {
      generation.tap.markProbeEvent(35, at: finalPosition)
    }
    try? await Task.sleep(nanoseconds: 600_000_000)
    player.removeAllItems()
    for generation in generations where !detached.contains(generation.name) {
      generation.tap.markProbeEvent(39, at: finalPosition)
      generation.tap.markProbeEvent(36, at: finalPosition)
      generation.tap.detach()
      detached.insert(generation.name)
      generation.tap.markProbeEvent(37, at: finalPosition)
      do { try await settleRecoveryTap(generation.tap, at: finalPosition) }
      catch { executionIssues.append("\(generation.name)收尾失败：\(error)") }
    }
    // 旧 tap 始终存活并收证，稳定后发生的晚回调必须由完整性门拒绝。
    try? await Task.sleep(nanoseconds: 300_000_000)
    server.stop()
    var issues = executionIssues
    var summaries: [[String: Any]] = []
    for generation in generations {
      var report: [String: Any]
      let generationIssues: [String]
      if let reference {
        (report, generationIssues) = alignRecoveryContent(generation.tap, reference: reference,
          generation: generation.name, target: generation.target)
      } else {
        generationIssues = ["Apple完整参考解码失败：\(String(describing: referenceError))"]
        report = ["generation": generation.name, "trace": generation.tap.traceSnapshot(),
          "capturedWindows": generation.tap.contentSnapshot(), "snapshot": generation.tap.snapshot()]
      }
      report["scene"] = scene
      report["mode"] = mode.rawValue
      report["fixtureFile"] = fixtureName
      report["executionIssues"] = executionIssues
      report["issues"] = generationIssues
      report["sameAsset"] = items.allSatisfy { $0.asset === asset }
      report["referenceExport"] = referenceExport as Any? ?? NSNull()
      if exportRangeReference {
        report["rangeReferenceExport"] = rangeReferenceExport as Any? ?? NSNull()
      }
      let data = try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys])
      let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.json")
      attachment.name = "LukMusic-PCM-recovery-\(scene)-\(generation.name)"
      attachment.lifetime = .keepAlways
      add(attachment)
      summaries.append(["generation": generation.name, "targetSeconds": generation.target,
        "targetFirstRegion": report["targetFirstRegion"] ?? NSNull(),
        "targetMatchedCallbacks": report["targetMatchedCallbacks"] ?? NSNull(),
        "followingWholeCallbacks": report["followingWholeCallbacks"] ?? NSNull(),
        "preseekMatchedCallbacks": report["preseekMatchedCallbacks"] ?? NSNull(),
        "preseekTailCallbacks": report["preseekTailCallbacks"] ?? NSNull(),
        "alignment": report["alignment"] ?? [], "issues": generationIssues])
      issues.append(contentsOf: generationIssues.map { "\(generation.name)：\($0)" })
    }
    let expectedGenerations = mode == .coldStart ? 1 : 2
    if generations.count != expectedGenerations {
      issues.append("世代未全部执行：\(generations.count)/\(expectedGenerations)")
    }
    let summary = try JSONSerialization.data(withJSONObject: ["scene": scene,
      "mode": mode.rawValue, "generations": summaries, "issues": issues,
      "legalSilenceGate": "pending_not_covered", "statefulDSPGate": "pending_not_enabled"], options: [.sortedKeys])
    print("LUKMUSIC_IOS_PCM_RECOVERY=\(String(decoding: summary, as: UTF8.self))")
    guard issues.isEmpty else {
      throw GateError("\(scene)：独立世代内容门失败，\(issues.count)项：\(issues.joined(separator: "; "))")
    }
    print("LUKMUSIC_IOS_PCM_RECOVERY_PASS=\(scene)")
  }

  func testPreEffectsContentColdStartAtOneSecond() async throws {
    try await runContentRecovery("cold-start-1s", mode: .coldStart, initial: 1, target: 1)
  }
  func testPreEffectsContentColdStartAtSixSeconds() async throws {
    try await runContentRecovery("cold-start-6s", mode: .coldStart, initial: 6, target: 6)
  }
  func testPreEffectsContentFreshItemForwardSeek() async throws {
    try await runContentRecovery("fresh-item-forward", mode: .freshItem, initial: 0, target: 6)
  }
  func testPreEffectsContentFreshItemBackwardSeek() async throws {
    try await runContentRecovery("fresh-item-backward", mode: .freshItem, initial: 6, target: 1)
  }
  func testPreEffectsContentReattachedTapForwardSeek() async throws {
    try await runContentRecovery("reattached-tap-forward", mode: .reattachedTap, initial: 0, target: 6)
  }
  func testPreEffectsContentReattachedTapBackwardSeek() async throws {
    try await runContentRecovery("reattached-tap-backward", mode: .reattachedTap, initial: 6, target: 1)
  }

  // 独立诊断保留全部原严格断言；无损或关闭PNS的结果不替代原AAC内容门。
  func testPreEffectsCodecDefaultAACAtOneSecond() async throws {
    try await runContentRecovery("codec-default-aac-1s", mode: .coldStart, initial: 1, target: 1,
      exportRangeReference: true)
  }
  func testPreEffectsCodecNoPNSAtOneSecond() async throws {
    try await runContentRecovery("codec-nopns-aac-1s", mode: .coldStart, initial: 1, target: 1,
      fixtureName: "probe-codec-nopns-48000.m4a", exportRangeReference: true)
  }
  func testPreEffectsCodecLosslessAtOneSecond() async throws {
    try await runContentRecovery("codec-lossless-1s", mode: .coldStart, initial: 1, target: 1,
      fixtureName: "probe-codec-lossless-48000.wav", exportRangeReference: true)
  }
}

/// 独立合法静音门：原内容门的所有失败保持；无效 sink 只记录为待验证，不能冒充媒体静音。
extension LukMusicPcmTapTests {
  private enum LegalSilenceScene: String {
    case crossing, seek, pauseResume
  }

  private func silenceTime(_ row: [String: NSNumber], duration: Bool = false) -> CMTime {
    let prefix = duration ? "duration" : "start"
    return CMTime(value: row["\(prefix)Value"]!.int64Value,
      timescale: row["\(prefix)Scale"]!.int32Value,
      flags: CMTimeFlags(rawValue: row["\(prefix)Flags"]!.uint32Value),
      epoch: row["\(prefix)Epoch"]!.int64Value)
  }

  private func verifySilenceReferences(_ full: ContentReference, range: ContentReference,
                                       fixtureURL: URL, manifest: [String: Any]) throws {
    let data = try Data(contentsOf: fixtureURL)
    let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    guard manifest["fileName"] as? String == fixtureURL.lastPathComponent,
          (manifest["byteLength"] as? NSNumber)?.intValue == data.count,
          manifest["sha256"] as? String == digest,
          (manifest["sampleRate"] as? NSNumber)?.intValue == 48000,
          (manifest["channels"] as? NSNumber)?.intValue == 2,
          (manifest["frameCount"] as? NSNumber)?.intValue == 384000,
          (manifest["zeroStartFrame"] as? NSNumber)?.intValue == 48000,
          (manifest["zeroEndFrameExclusive"] as? NSNumber)?.intValue == 144000,
          full.left.count == 384000, full.right.count == 384000,
          range.left.count == 312000, range.right.count == 312000 else {
      throw GateError("独立静音素材SHA、清单或完整/1.5秒范围参考帧数不符")
    }
    for (reference, initial) in [(full, 0), (range, 72000)] {
      var expected = initial
      for chunk in reference.chunks {
        guard chunk.pts.isNumeric, chunk.pts.epoch == 0, chunk.frames > 0,
              abs(chunk.pts.seconds * 48000 - Double(expected)) <= 0.000001 else {
          throw GateError("合法静音参考PTS不连续：\(chunk.report)，期望\(expected)")
        }
        expected += chunk.frames
      }
      guard expected == 384000 else { throw GateError("合法静音参考未解码到8秒") }
    }
    // 完整检查每一个 Float32 位值，精确零不能用能量阈值或抽样替代。
    for frame in full.left.indices {
      for word in [full.left[frame], full.right[frame]] {
        let zero = frame >= 48000 && frame < 144000
        guard Float(bitPattern: word).isFinite, zero ? word == 0 : word & 0x7fffffff != 0 else {
          throw GateError("Apple参考第\(frame)帧的合法零区/非零锚点不符")
        }
      }
    }
    for frame in range.left.indices where
      range.left[frame] != full.left[frame + 72000] ||
      range.right[frame] != full.right[frame + 72000] {
      throw GateError("无损素材完整与范围解码第\(frame + 72000)帧位值不同")
    }
  }

  private func alignLegalSilence(_ tap: LukMusicPcmTap, reference: ContentReference,
                                 scene: LegalSilenceScene, resetEpoch: UInt64)
    -> ([String: Any], [String]) {
    let trace = tap.traceSnapshot()
    let captured = tap.contentSnapshot()
    let snapshot = tap.snapshot()
    let callbacks = trace.filter { $0["event"]?.intValue == 1 }
    var issues: [String] = []
    var alignment: [[String: Any]] = []
    let count = snapshot["traceCount"]!.intValue
    if count > snapshot["traceCapacity"]!.intValue || trace.count != count ||
       trace.enumerated().contains(where: { $0.element["sequence"]!.intValue != $0.offset + 1 }) {
      issues.append("固定记录容量溢出或序列不完整：\(trace.count)/\(count)")
    }
    if snapshot["inFlight"]!.intValue != 0 ||
       snapshot["callbacksEntered"]!.uint64Value != snapshot["callbacksCompleted"]!.uint64Value ||
       UInt64(callbacks.count) != snapshot["callbacksEntered"]!.uint64Value ||
       callbacks.enumerated().contains(where: { $0.element["callback"]!.intValue != $0.offset + 1 }) {
      issues.append("回调缺失、未完成或序号不连续")
    }
    if snapshot["status"]!.intValue != 0 || callbacks.contains(where: { $0["result"]!.intValue != 0 }) {
      issues.append("原生PCM或GetSourceAudio返回错误")
    }
    if trace.contains(where: {
      let entered = $0["entered"]!.uint64Value
      let completed = $0["completed"]!.uint64Value
      return $0["inFlight"]!.intValue > 1 || entered < completed || entered - completed > 1
    }) { issues.append("出现并发或异常回调边界") }
    let prepares = trace.filter { $0["event"]?.intValue == 2 }
    if prepares.isEmpty || prepares.contains(where: {
      let flags = $0["formatFlags"]!.uint32Value
      return $0["sampleRate"]!.intValue != 48000 || $0["channels"]!.intValue != 2 ||
        $0["formatID"]!.uint32Value != kAudioFormatLinearPCM || $0["bitsPerChannel"]!.intValue != 32 ||
        flags & kAudioFormatFlagIsFloat == 0 || flags & kAudioFormatFlagIsBigEndian != 0 ||
        $0["bytesPerFrame"]!.intValue != (flags & kAudioFormatFlagIsNonInterleaved != 0 ? 4 : 8)
    }) { issues.append("tap prepare缺失或不是48k双声道Float32") }
    var events = [30, 31, 70]
    if scene == .seek { events += [71, 72, 73, 74, 14, 75, 76, 77] }
    if scene == .pauseResume { events += [80, 81, 82, 83] }
    events += [90, 91, 92, 93, 38]
    for event in events where trace.filter({ $0["event"]!.intValue == event }).count != 1 {
      issues.append("控制边界\(event)缺失或重复")
    }
    let markers = events.compactMap { event in trace.first { $0["event"]!.intValue == event } }
    for pair in zip(markers, markers.dropFirst()) where
      pair.0["sequence"]!.intValue >= pair.1["sequence"]!.intValue {
      issues.append("控制边界顺序错误：\(pair.0["event"]!)->\(pair.1["event"]!)")
    }
    if trace.contains(where: { !Set(events + [1, 2, 3]).contains($0["event"]!.intValue) }) {
      issues.append("存在未分类的控制记录")
    }
    let seekBegin = trace.first { $0["event"]!.intValue == 73 }
    let seekEnd = trace.first { $0["event"]!.intValue == 74 }
    let detached = trace.first { $0["event"]!.intValue == 93 }
    if let settled = trace.first(where: { $0["event"]!.intValue == 38 }),
       callbacks.contains(where: { $0["callback"]!.uint64Value > settled["entered"]!.uint64Value }) {
      issues.append("卸载稳定边界之后仍有新回调")
    }
    var payloads: [Int: [[NSNumber]]] = [:]
    for capture in captured {
      guard let sequence = capture["sequence"] as? NSNumber,
            let windows = capture["windows"] as? [[NSNumber]], payloads[sequence.intValue] == nil else {
        issues.append("内容窗口缺字段或重复序号")
        continue
      }
      payloads[sequence.intValue] = windows
    }
    let captureSequences = Set(trace.filter { $0["contentCapture"]?.intValue == 1 }
      .map { $0["sequence"]!.intValue })
    if Set(payloads.keys) != captureSequences { issues.append("内容窗口与trace未一一对应") }
    var oldEnd: Int?
    var targetEnd: Int?
    var targetRows: [[String: NSNumber]] = []
    var sourceZeroBlocks = 0
    var targetZeroFrames = 0
    var beforeAnchors = 0
    var afterAnchors = 0
    var pendingSinkBlocks = 0
    var windowWordCount = 0
    for row in callbacks {
      let callback = row["callback"]!.uint64Value
      let sequence = row["sequence"]!.intValue
      let frames = row["returned"]!.intValue
      let beforeSeek = seekBegin.map { callback <= $0["completed"]!.uint64Value } ?? false
      let afterSeek = seekEnd.map { callback > $0["entered"]!.uint64Value } ?? false
      var evidence: [String: Any] = ["sequence": sequence, "callback": callback, "returned": frames,
        "controlRegion": scene != .seek ? "continuous" : beforeSeek ? "before_seek" :
          afterSeek ? "entered_after_seek_complete" : "seek_inflight",
        "enteredAfterDetach": detached.map { callback > $0["entered"]!.uint64Value } ?? false]
      guard frames >= 0, frames <= row["requested"]!.intValue else {
        evidence["classification"] = "unknown_invalid_returned_frames"
        alignment.append(evidence)
        issues.append("cb\(callback)：返回帧数越界")
        continue
      }
      if frames == 0 {
        evidence["classification"] = "empty_callback_no_media_progress"
        if row["resetConsumed"]!.uint64Value != 0 { issues.append("cb\(callback)：空回调消费reset") }
        alignment.append(evidence)
        continue
      }
      guard row["contentCapture"]!.intValue == 1, [1, 2].contains(row["contentLayout"]!.intValue),
            let windows = payloads[sequence], windows.count == 5,
            windows.enumerated().allSatisfy({
              let start = row["window\($0.offset)Start"]!.intValue
              let count = row["window\($0.offset)Count"]!.intValue
              return start >= 0 && count >= 0 && count <= 32 && start + count <= frames &&
                $0.element.count == count * 2
            }) else {
        evidence["classification"] = "unknown_missing_capture"
        alignment.append(evidence)
        issues.append("cb\(callback)：整块hash或5窗口缺失/越界")
        continue
      }
      let actualHash = UInt64(bitPattern: row["contentHash"]!.int64Value)
      let first = row["firstNonzeroFrame"]!.intValue
      let last = row["lastNonzeroFrame"]!.intValue
      let activeFrames = first >= 0 ? last - first + 1 : 0
      let starts = [0, frames > 32 ? (frames - 32) / 2 : 0, max(0, frames - 32),
        max(0, first), activeFrames > 32 ? last + 1 - 32 : max(0, first)]
      guard (first == -1 && last == -1) || (first >= 0 && first <= last && last < frames),
            windows.enumerated().allSatisfy({ index, _ in
              row["window\(index)Start"]!.intValue == starts[index] &&
                row["window\(index)Count"]!.intValue == min(32, index >= 3 ? activeFrames : frames - starts[index])
            }) else {
        evidence["classification"] = "unknown_capture_geometry"
        alignment.append(evidence)
        issues.append("cb\(callback)：5窗口位置/长度或非零边界不完整")
        continue
      }
      let startTime = silenceTime(row)
      let duration = silenceTime(row, duration: true)
      let validRange = startTime.isNumeric && startTime.epoch == 0 && duration.isNumeric &&
        duration.epoch == 0 && duration.seconds > 0
      evidence["contentHash"] = String(actualHash, radix: 16)
      evidence["validPositiveMediaRange"] = validRange
      if first == -1 && last == -1 && !validRange {
        var zeroHash: UInt64 = 14695981039346656037
        for _ in 0..<(frames * 2) { zeroHash = zeroHash &* 1099511628211 }
        let exactZeros = actualHash == zeroHash && row["paddingZeroBits"]!.intValue == 1 &&
          row["nonzeroSamples"]!.uint64Value == 0 && row["inputEnergyBits"]!.int64Value == 0 &&
          row["sampleCount"]!.intValue == frames * 2 &&
          windows.flatMap { $0 }.allSatisfy { $0.uint32Value == 0 }
        evidence["classification"] = exactZeros ? "observed_sink_pending_validation" : "unknown_zero_bits"
        evidence["countsAsMediaProgress"] = false
        if exactZeros { pendingSinkBlocks += 1 }
        issues.append("cb\(callback)：\(exactZeros ? "无效/零时长全零sink仍待独立验证，不能计媒体进度" : "全零标记与整块位值不符")")
        if row["resetConsumed"]!.uint64Value != 0 { issues.append("cb\(callback)：非媒体sink消费reset") }
        alignment.append(evidence)
        continue
      }
      guard validRange, startTime.seconds >= 0,
            abs(startTime.seconds * 48000 - (startTime.seconds * 48000).rounded()) <= 0.000001,
            abs(duration.seconds * 48000 - Double(frames)) <= 0.000001,
            let referenceStart = reference.indexAtTimelineFrame(startTime.seconds * 48000),
            referenceStart + frames <= reference.left.count else {
        evidence["classification"] = "unknown_media_time_or_duration"
        alignment.append(evidence)
        issues.append("cb\(callback)：PTS/时长与返回帧数不能完整映射参考")
        continue
      }
      let start = Int((startTime.seconds * 48000).rounded())
      let end = start + frames
      let expectedHash = reference.hash(start: referenceStart, frames: frames, first: 0, last: frames - 1)
      let windowsExact = windows.enumerated().allSatisfy { index, words in
        let offset = row["window\(index)Start"]!.intValue
        return words.enumerated().allSatisfy { wordIndex, word in
          let frame = referenceStart + offset + wordIndex / 2
          return word.uint32Value == (wordIndex % 2 == 0 ? reference.left[frame] : reference.right[frame])
        }
      }
      var expectedFirst = -1
      var expectedLast = -1
      var expectedNonzero = 0
      for frame in 0..<frames {
        for word in [reference.left[referenceStart + frame], reference.right[referenceStart + frame]]
          where word & 0x7fffffff != 0 {
          if expectedFirst < 0 { expectedFirst = frame }
          expectedLast = frame
          expectedNonzero += 1
        }
      }
      evidence["referenceFirstFrame"] = start
      evidence["referenceEndFrame"] = end
      evidence["referenceHash"] = expectedHash.map { String($0, radix: 16) } ?? "missing"
      evidence["windowsExact"] = windowsExact
      evidence["wholeHashExact"] = expectedHash == actualHash
      guard expectedHash == actualHash, windowsExact, first == expectedFirst, last == expectedLast,
            row["sampleCount"]!.intValue == frames * 2,
            row["nonzeroSamples"]!.intValue == expectedNonzero else {
        evidence["classification"] = "unknown_reference_mismatch"
        alignment.append(evidence)
        issues.append("cb\(callback)：整块hash、全部窗口或非零边界不符")
        continue
      }
      let sourceZero = expectedNonzero == 0
      if sourceZero && (start < 48000 || end > 144000 || row["inputEnergyBits"]!.int64Value != 0) {
        evidence["classification"] = "unknown_zero_outside_fixture_silence"
        alignment.append(evidence)
        issues.append("cb\(callback)：全零块不在素材已知静音区")
        continue
      }
      evidence["classification"] = sourceZero ? "matched_legal_source_silence" : "matched_source_content"
      windowWordCount += windows.reduce(0) { $0 + $1.count }
      if end <= 48000 && expectedNonzero == frames * 2 { beforeAnchors += 1 }
      var target = scene != .seek
      if scene == .seek {
        let oldContinuation = oldEnd.map { $0 == start } ?? (start == 0)
        if beforeSeek || (targetEnd == nil && !afterSeek && oldContinuation && start != 72000) {
          evidence["epoch"] = beforeSeek ? "before_seek" : "proven_preseek_tail"
          if !oldContinuation { issues.append("cb\(callback)：seek前内容gap/overlap") }
          oldEnd = end
        } else if targetEnd != nil || (start == 72000 && !oldContinuation) {
          target = true
        } else {
          evidence["epoch"] = "unknown_seek_boundary"
          issues.append("cb\(callback)：不能唯一归入原连续流或1.5秒目标流")
        }
      }
      if target {
        let expectedStart = targetEnd ?? (scene == .seek ? 72000 : 0)
        evidence["epoch"] = targetEnd == nil ? "target_first" : "target"
        evidence["contentGapFrames"] = start - expectedStart
        if start != expectedStart { issues.append("cb\(callback)：目标媒体gap/overlap=\(start - expectedStart)帧") }
        targetEnd = end
        targetRows.append(row)
        targetZeroFrames += max(0, min(end, 144000) - max(start, scene == .seek ? 72000 : 48000))
        if sourceZero { sourceZeroBlocks += 1 }
        if start >= 144000 && expectedNonzero == frames * 2 { afterAnchors += 1 }
      }
      alignment.append(evidence)
    }
    if beforeAnchors < 1 || afterAnchors < 2 || sourceZeroBlocks < 1 ||
       targetZeroFrames != (scene == .seek ? 72000 : 96000) || (targetEnd ?? 0) < 160800 {
      issues.append("缺少两侧非零锚点或静音区完整连续覆盖：前\(beforeAnchors)，后\(afterAnchors)，静音块\(sourceZeroBlocks)，零区帧\(targetZeroFrames)，目标末帧\(targetEnd ?? -1)")
    }
    let consumed = callbacks.filter { $0["resetConsumed"]!.uint64Value != 0 }
    if scene == .seek {
      if resetEpoch == 0 || consumed.count != 1 ||
         snapshot["resetRequested"]!.uint64Value != resetEpoch ||
         snapshot["resetApplied"]!.uint64Value != resetEpoch ||
         targetRows.first?["firstNonzeroFrame"]?.intValue != -1 ||
         targetRows.first?["resetConsumed"]?.uint64Value != resetEpoch ||
         targetRows.first?["resetAfterProcess"]?.uint64Value != resetEpoch ||
         consumed.first?["callback"]?.uint64Value != targetRows.first?["callback"]?.uint64Value {
        issues.append("seek后的第一个合法静音PCM未消费对应reset；不得等后续有声块才确认")
      }
    } else if !consumed.isEmpty || snapshot["resetRequested"]!.uint64Value != 0 ||
      snapshot["resetApplied"]!.uint64Value != 0 {
      issues.append("连续/暂停恢复场景意外请求或消费reset")
    }
    let input = snapshot["inputEnergy"]!.doubleValue
    let output = snapshot["outputEnergy"]!.doubleValue
    if input <= 0 || abs(output / input - 0.25) >= 0.002 { issues.append("真实PCM探针增益能量不符") }
    return (["alignment": alignment, "trace": trace, "capturedWindows": captured,
      "snapshot": snapshot, "prepare": prepares, "sourceSilenceCallbacks": sourceZeroBlocks,
      "targetSilenceFrames": targetZeroFrames, "pendingSinkCallbacks": pendingSinkBlocks,
      "matchedWindowWords": windowWordCount, "beforeNonzeroAnchors": beforeAnchors,
      "afterNonzeroAnchors": afterAnchors, "targetMatchedCallbacks": targetRows.count,
      "referenceFrames": reference.left.count, "referenceChunks": reference.chunks.map { $0.report },
      "resetEpoch": resetEpoch, "statefulDSPGate": "pending_not_enabled"], issues)
  }

  private func runLegalSilence(_ scene: LegalSilenceScene) async throws {
    try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
    try AVAudioSession.sharedInstance().setActive(true)
    let directory = try fixtureDirectory()
    let fixtureURL = directory.appendingPathComponent("probe-legal-silence-48000.wav")
    let manifest = try XCTUnwrap(JSONSerialization.jsonObject(with:
      Data(contentsOf: directory.appendingPathComponent("silence-probe.json"))) as? [String: Any])
    // 播放器创建前完整收取两份参考，参考失败不能转成skip或抽样。
    let reference = try decodeContentReference(fixtureURL)
    let rangeReference = try decodeContentReference(fixtureURL, startingAt: 1.5)
    try verifySilenceReferences(reference, range: rangeReference, fixtureURL: fixtureURL, manifest: manifest)
    let referenceExport = try exportContentReference(reference, fixtureURL: fixtureURL)
    let rangeExport = try exportContentReference(rangeReference, fixtureURL: fixtureURL, requestedStart: 1.5)
    let server = try PcmHTTPFixtureServer(directory: directory)
    try await server.start()
    let player = AVQueuePlayer()
    let tap = recoveryTap()
    var executionIssues: [String] = []
    var pauseObservations: [[String: Any]] = []
    var resetEpoch: UInt64 = 0
    do {
      let item = AVPlayerItem(url: server.url(fixtureURL.lastPathComponent))
      try await attachRecoveryTap(tap, to: item)
      player.insert(item, after: nil)
      tap.markProbeEvent(70, at: player.currentTime())
      player.play()
      if scene == .seek {
        try await contentClock(player, atLeast: 0.3)
        tap.markProbeEvent(71, at: player.currentTime())
        player.pause()
        tap.markProbeEvent(72, at: player.currentTime())
        let target = CMTime(seconds: 1.5, preferredTimescale: 48000)
        tap.markProbeEvent(73, at: target)
        let done = await withCheckedContinuation { continuation in
          player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero) { done in
            tap.markProbeEvent(74, at: target)
            continuation.resume(returning: done)
          }
        }
        guard done, player.currentTime().isNumeric,
              abs(player.currentTime().seconds - 1.5) <= 0.000001 else {
          throw GateError("静音中段精确seek失败")
        }
        resetEpoch = tap.requestHistoryReset(afterSeekTo: target)
        tap.markProbeEvent(75, at: player.currentTime())
        tap.markProbeEvent(76, at: player.currentTime())
        player.play()
        try await contentClock(player, atLeast: 1.8)
        tap.markProbeEvent(77, at: player.currentTime())
      } else if scene == .pauseResume {
        try await contentClock(player, atLeast: 1.5)
        player.pause()
        let paused = player.currentTime()
        tap.markProbeEvent(80, at: paused)
        guard paused.isNumeric, paused.seconds >= 1.5, paused.seconds < 2.5 else {
          throw GateError("暂停没有发生在已知静音内部")
        }
        for index in 0..<7 {
          if index > 0 { try await Task.sleep(nanoseconds: 100_000_000) }
          let current = player.currentTime()
          pauseObservations.append(["index": index, "wallTime": Date().timeIntervalSince1970,
            "clockValue": current.value, "clockScale": current.timescale,
            "clockFlags": current.flags.rawValue, "clockEpoch": current.epoch,
            "rate": player.rate, "timeControlStatus": player.timeControlStatus.rawValue,
            "snapshot": tap.snapshot()])
          guard current.isNumeric, player.rate == 0, player.timeControlStatus == .paused,
                abs(current.seconds - paused.seconds) <= 0.02 else {
            throw GateError("合法静音暂停时播放时钟未冻结")
          }
        }
        tap.markProbeEvent(81, at: player.currentTime())
        tap.markProbeEvent(82, at: player.currentTime())
        player.play()
        try await contentClock(player, atLeast: paused.seconds + 0.3)
        guard player.currentTime().seconds < 3 else { throw GateError("恢复推进未在静音内观察到") }
        tap.markProbeEvent(83, at: player.currentTime())
      }
      try await contentClock(player, atLeast: 3.6)
      tap.markProbeEvent(90, at: player.currentTime())
    } catch { executionIssues.append("执行失败：\(error)") }
    player.pause()
    let finalPosition = player.currentTime()
    tap.markProbeEvent(91, at: finalPosition)
    tap.markProbeEvent(92, at: finalPosition)
    player.removeAllItems()
    tap.detach()
    tap.markProbeEvent(93, at: finalPosition)
    do { try await settleRecoveryTap(tap, at: finalPosition) }
    catch { executionIssues.append("收尾失败：\(error)") }
    try? await Task.sleep(nanoseconds: 300_000_000)
    server.stop()
    var (report, issues) = alignLegalSilence(tap, reference: reference, scene: scene, resetEpoch: resetEpoch)
    issues += executionIssues
    report["schemaVersion"] = 1
    report["scene"] = scene.rawValue
    report["fixtureFile"] = fixtureURL.lastPathComponent
    report["fixtureManifest"] = manifest
    report["referenceExport"] = referenceExport
    report["rangeReferenceExport"] = rangeExport
    report["pauseObservations"] = pauseObservations
    report["executionIssues"] = executionIssues
    report["issues"] = issues
    report["legalSilenceGate"] = issues.isEmpty ? "passed" : "failed"
    let data = try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys])
    let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.json")
    attachment.name = "LukMusic-PCM-legal-silence-\(scene.rawValue)"
    attachment.lifetime = .keepAlways
    add(attachment)
    let summary: [String: Any] = ["scene": scene.rawValue, "issues": issues,
      "sourceSilenceCallbacks": report["sourceSilenceCallbacks"]!,
      "targetSilenceFrames": report["targetSilenceFrames"]!,
      "pendingSinkCallbacks": report["pendingSinkCallbacks"]!,
      "alignment": report["alignment"]!, "resetEpoch": resetEpoch,
      "statefulDSPGate": "pending_not_enabled"]
    print("LUKMUSIC_IOS_PCM_LEGAL_SILENCE=\(String(decoding: try JSONSerialization.data(withJSONObject: summary, options: [.sortedKeys]), as: UTF8.self))")
    guard issues.isEmpty else {
      throw GateError("\(scene.rawValue)：合法静音门失败，\(issues.count)项：\(issues.joined(separator: "; "))")
    }
    print("LUKMUSIC_IOS_PCM_LEGAL_SILENCE_PASS=\(scene.rawValue)")
  }

  func testPreEffectsLegalSilenceCrossing() async throws { try await runLegalSilence(.crossing) }
  func testPreEffectsLegalSilenceSeek() async throws { try await runLegalSilence(.seek) }
  func testPreEffectsLegalSilencePauseResume() async throws { try await runLegalSilence(.pauseResume) }
}

/// 真实 HTTP progressive download，支持 AVFoundation 的 HEAD / byte-range 请求。
/// 所有网络回调均使用主队列，不让 Network 的 Sendable 回调跨 actor。
private final class PcmHTTPFixtureServer {
  private let listener: NWListener
  private let directory: URL
  private var connections: [NWConnection] = []

  init(directory: URL) throws {
    self.directory = directory
    let parameters = NWParameters.tcp
    parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
    listener = try NWListener(using: parameters)
  }

  func start() async throws {
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
      var resumed = false
      listener.stateUpdateHandler = { state in
        guard !resumed else { return }
        switch state {
        case .ready:
          resumed = true
          continuation.resume()
        case .failed(let error):
          resumed = true
          continuation.resume(throwing: error)
        default: break
        }
      }
      listener.newConnectionHandler = { [weak self] connection in
        guard let self else { connection.cancel(); return }
        self.connections.append(connection)
        connection.start(queue: .main)
        self.receive(connection, data: Data())
      }
      listener.start(queue: .main)
    }
  }

  func stop() {
    connections.forEach { $0.cancel() }
    connections.removeAll()
    listener.cancel()
  }

  func url(_ name: String) -> URL {
    URL(string: "http://127.0.0.1:\(listener.port!.rawValue)/\(name)")!
  }

  private func receive(_ connection: NWConnection, data: Data) {
    connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) {
      [weak self] received, _, complete, error in
      guard let self, error == nil else { connection.cancel(); return }
      var request = data
      if let received { request.append(received) }
      if let text = String(data: request, encoding: .utf8), text.contains("\r\n\r\n") {
        self.respond(connection, request: text)
      } else if !complete, request.count < 16384 {
        self.receive(connection, data: request)
      } else {
        connection.cancel()
      }
    }
  }

  private func respond(_ connection: NWConnection, request: String) {
    let lines = request.components(separatedBy: "\r\n")
    let first = (lines.first ?? "").split(separator: " ")
    guard first.count >= 2 else { connection.cancel(); return }
    let name = String(first[1].dropFirst())
    guard !name.contains("/"), !name.contains(".."),
          let content = try? Data(contentsOf: directory.appendingPathComponent(name)),
          !content.isEmpty else { connection.cancel(); return }
    let mime = ["wav": "audio/wav", "mp3": "audio/mpeg",
                "m4a": "audio/mp4", "flac": "audio/flac"]
    var lower = 0
    var upper = content.count - 1
    var partial = false
    if let line = lines.first(where: { $0.lowercased().hasPrefix("range: bytes=") }),
       let value = line.components(separatedBy: "=").last {
      let range = value.split(separator: "-", omittingEmptySubsequences: false)
      if range.count == 2, let start = Int(range[0]), start >= 0, start < content.count {
        lower = start
        upper = min(Int(range[1]) ?? upper, upper)
        partial = true
      }
    }
    guard upper >= lower else { connection.cancel(); return }
    var headers = "HTTP/1.1 \(partial ? "206 Partial Content" : "200 OK")\r\n"
    headers += "Content-Type: \(mime[(name as NSString).pathExtension] ?? "application/octet-stream")\r\n"
    headers += "Accept-Ranges: bytes\r\nContent-Length: \(upper - lower + 1)\r\n"
    if partial { headers += "Content-Range: bytes \(lower)-\(upper)/\(content.count)\r\n" }
    headers += "Connection: close\r\n\r\n"
    var response = Data(headers.utf8)
    if first[0] != "HEAD" { response.append(content.subdata(in: lower..<(upper + 1))) }
    connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
  }
}
