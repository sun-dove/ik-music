import AVFoundation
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
                             after prior: UInt64 = 0) async throws {
    let deadline = Date().addingTimeInterval(15)
    while Date() < deadline {
      let snapshot = tap.snapshot()
      if (snapshot["processedFrames"]?.uint64Value ?? 0) >= prior + 4096,
         (snapshot["callbacks"]?.uint64Value ?? 0) > 1 { return }
      if let error = player.error ?? player.currentItem?.error { throw error }
      if (snapshot["status"]?.intValue ?? 0) != 0 {
        throw GateError("unsupported PCM format or callback error: \(snapshot)")
      }
      try await Task.sleep(nanoseconds: 50_000_000)
    }
    throw GateError("AVPlayer produced no processable PCM: \(tap.snapshot())")
  }

  private func pauseAndDrain(_ player: AVPlayer, tap: LukMusicPcmTap) async throws {
    player.pause()
    let position = player.currentTime().seconds
    let first = tap.snapshot()
    let initialFrames = first["processedFrames"]!.uint64Value
    let sampleRate = first["sampleRate"]!.doubleValue
    let duration = player.currentItem?.duration.seconds ?? .nan
    let resetEpoch = first["resetApplied"]!.uint64Value
    let sourceOrigin = resetEpoch > 0 ? first["resetFirstSourceSeconds"]!.doubleValue : 0
    let initialEpochFrames = resetEpoch > 0
      ? first["framesSinceReset"]!.uint64Value : initialFrames
    guard duration.isFinite, duration > 0, sampleRate > 0,
          sourceOrigin >= 0, sourceOrigin <= duration else {
      throw GateError("有限音频暂停门缺少有效时长或 PCM 时间：duration=\(duration),\(first)")
    }
    // AVPlayer 可继续解码整个有限素材；上限由剩余媒体时长决定。
    // 额外容差只允许一个实际观测到的 callback block，用于解码尾块 padding。
    let assetFrames = UInt64(ceil((duration - sourceOrigin) * sampleRate))
    let observationSeconds = max(5, duration - position + 1)
    let deadline = Date().addingTimeInterval(observationSeconds)
    var lastFrames = initialFrames
    var stableSince = Date()
    while Date() < deadline {
      try await Task.sleep(nanoseconds: 50_000_000)
      guard player.rate == 0, player.timeControlStatus == .paused,
            abs(player.currentTime().seconds - position) <= 0.02 else {
        throw GateError("暂停后实际播放时钟仍推进：\(position) -> \(player.currentTime().seconds)")
      }
      let report = tap.snapshot()
      let frames = report["processedFrames"]!.uint64Value
      let epochFrames = resetEpoch > 0
        ? report["framesSinceReset"]!.uint64Value : frames
      let paddingFrames = report["maximumCallbackFrames"]!.uint64Value
      let sourceEnd = report["lastSourceEndSeconds"]!.doubleValue
      guard report["resetApplied"]!.uint64Value == resetEpoch,
            frames >= initialFrames, epochFrames >= initialEpochFrames,
            epochFrames <= assetFrames + paddingFrames,
            sourceEnd.isFinite, sourceEnd >= sourceOrigin,
            sourceEnd <= duration + Double(paddingFrames) / sampleRate else {
        throw GateError("暂停预取越过有限素材边界：duration=\(duration),origin=\(sourceOrigin),initial=\(initialFrames),\(report)")
      }
      if frames != lastFrames {
        lastFrames = frames
        stableSince = Date()
      } else if Date().timeIntervalSince(stableSince) >= 0.5 {
        print("LUKMUSIC_IOS_PCM_PAUSE_PASS=position:\(position),duration:\(duration),total:\(frames),prefetched:\(frames - initialFrames),epochFrames:\(epochFrames),sourceOrigin:\(sourceOrigin),sourceEnd:\(sourceEnd),paddingFrames:\(paddingFrames)")
        return
      }
    }
    throw GateError("暂停后 \(observationSeconds) 秒内 PCM 预取未停止：duration=\(duration),\(tap.snapshot())")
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
         (snapshot["framesSinceReset"]?.uint64Value ?? 0) >= 4096 {
        guard snapshot["resetRequested"]?.uint64Value == epoch,
              (snapshot["resetCallback"]?.uint64Value ?? 0) > afterCallback,
              let start = snapshot["resetFirstSourceSeconds"]?.doubleValue,
              start >= target - 0.0001, start < target + 1 else {
          throw GateError("seek 重置未由新时间范围的真实 PCM 确认：\(snapshot)")
        }
        return
      }
      try await Task.sleep(nanoseconds: 50_000_000)
    }
    throw GateError("seek 重置没有后续 PCM 确认：\(tap.snapshot())")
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
    body: (PcmHTTPFixtureServer, AVQueuePlayer, LukMusicPcmTap) async throws -> Void
  ) async throws {
    try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
    try AVAudioSession.sharedInstance().setActive(true)
    let server = try PcmHTTPFixtureServer(directory: fixtureDirectory())
    try await server.start()
    let player = AVQueuePlayer()
    let tap = LukMusicPcmTap()
    tap.probeGain = 0.5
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
    player.play()
    try await waitForFrames(tap, player: player)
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
    // 继续记录足够的回调，判断有声/静音、时间范围及首目标块是否漏过 reset。
    try await Task.sleep(nanoseconds: 2_500_000_000)
    try verify(tap.snapshot(), sampleRate: 48000, context: "seek-\(target)")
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

  func testAllLocalAndHTTPFormatsProduceModifiedPCM() async throws {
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
        let context = "\(remote ? "http" : "local")/\(fixture.name)"
        let url = remote ? server.url(fixture.name) : directory.appendingPathComponent(fixture.name)
        let item = AVPlayerItem(url: url)
        let tap = LukMusicPcmTap()
        tap.probeGain = 0.5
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

  func testPauseHasFrozenClockAndBoundedPrefetch() async throws {
    try await runLifecycle("pause") { server, player, tap in
      try await startProbe("probe-48000.m4a", server: server, player: player, tap: tap)
      tap.markProbeEvent(11, at: player.currentTime())
      try await pauseAndDrain(player, tap: tap)
    }
  }

  func testForwardSeekReportsFreshPCMReset() async throws {
    try await runLifecycle("forward-seek") { server, player, tap in
      try await startProbe("probe-48000.m4a", server: server, player: player, tap: tap)
      try await probeSeek(6, player: player, tap: tap)
    }
  }

  func testBackwardSeekReportsFreshPCMReset() async throws {
    try await runLifecycle("backward-seek") { server, player, tap in
      try await startProbe("probe-48000.m4a", server: server,
                           player: player, tap: tap, initialPosition: 6)
      try await probeSeek(1, player: player, tap: tap)
    }
  }

  func testSwitchKeepsPCMItemOwnership() async throws {
    try await runLifecycle("switch") { server, player, tap in
      try await startProbe("probe-48000.m4a", server: server, player: player, tap: tap)
      tap.markProbeEvent(17, at: player.currentTime())
      player.pause()
      player.removeAllItems()
      tap.detach()
      try await Task.sleep(nanoseconds: 300_000_000)
      let oldFrames = tap.snapshot()["processedFrames"]!.uint64Value
      let next = LukMusicPcmTap()
      next.probeGain = 0.5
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
      try dumpTrace(next, scene: "switch-new")
    }
  }

  func testRebuildKeepsPCMPlayerOwnership() async throws {
    try await runLifecycle("rebuild") { server, player, tap in
      try await startProbe("probe-48000.m4a", server: server, player: player, tap: tap)
      player.pause()
      player.removeAllItems()
      tap.detach()
      try await Task.sleep(nanoseconds: 300_000_000)
      let oldFrames = tap.snapshot()["processedFrames"]!.uint64Value
      let rebuilt = AVQueuePlayer()
      let next = LukMusicPcmTap()
      next.probeGain = 0.5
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
      try dumpTrace(next, scene: "rebuild-new")
    }
  }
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
