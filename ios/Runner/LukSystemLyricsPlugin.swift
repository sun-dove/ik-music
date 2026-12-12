import ActivityKit
import AVKit
import Flutter
import WidgetKit

struct LukLyricsPublication {
  typealias Content = LukLyricsActivity.ContentState
  private(set) var committed: Content?
  private var pending: Content?
  private var generation = 0

  mutating func request(_ next: Content, force: Bool = false) -> Int? {
    guard force || next != (pending ?? committed) else { return nil }
    generation += 1
    pending = next
    return generation
  }

  mutating func finish(_ ticket: Int) {
    guard ticket == generation, let pending else { return }
    committed = pending
    self.pending = nil
  }

  mutating func reset(_ content: Content? = nil) {
    generation += 1
    pending = nil
    committed = content
  }
}

final class LukSystemLyricsPlugin: NSObject, FlutterPlugin {
  private let channel: FlutterMethodChannel
  private let picture = LukLyricsPicture()
  private var timeline = LukLyricsTimeline()
  private var activity: Activity<LukLyricsActivity>?
  private var observation: Task<Void, Never>?
  private var publication: Task<Void, Never>?
  private var updates = LukLyricsPublication()
  private var retiring = Set<String>()
  private var dismissed = false
  private var cardLyrics = false
  private var snapshot: LukWidgetSnapshot?
  private var timer: Timer?
  private var message: String?
  private var ready = false
  private var authority = ""

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(name: "ik.music/ios.systemLyrics", binaryMessenger: registrar.messenger())
    let plugin = LukSystemLyricsPlugin(channel)
    registrar.addMethodCallDelegate(plugin, channel: channel)
  }

  private init(_ channel: FlutterMethodChannel) {
    self.channel = channel
    super.init()
    NotificationCenter.default.addObserver(self, selector: #selector(unlocked(_:)),
      name: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil)
    picture.timeline = { [weak self] in self?.timeline ?? LukLyricsTimeline() }
    picture.changed = { [weak self] error in
      guard let self else { return }
      if let error { self.message = error }
      self.schedule(); self.notify()
    }
    picture.command = { [weak self] action, value, completion in
      guard let self else { completion(false); return }
      self.command(action, value, completion)
    }
  }

  private func command(_ name: String, _ value: Double?, _ completion: @escaping (Bool) -> Void) {
    guard ready else { completion(false); return }
    var finished = false
    func finish(_ accepted: Bool) {
      guard !finished else { return }
      finished = true; completion(accepted)
    }
    var data: [String: Any] = ["action": name, "key": timeline.key]
    if let value { data["position"] = value }
    channel.invokeMethod("command", arguments: data) { finish(($0 as? Bool) == true) }
    DispatchQueue.main.asyncAfter(deadline: .now() + 8) { finish(false) }
  }

  private var state: [String: Any] {
    ["pipSupported": AVPictureInPictureController.isPictureInPictureSupported(),
     "pipPrepared": picture.prepared, "pipActive": picture.active,
     "pipPossible": picture.possible, "pipPhase": picture.phase, "frames": picture.frames,
     "revision": timeline.revision, "position": timeline.seconds(at: ProcessInfo.processInfo.systemUptime),
     "lockAllowed": ActivityAuthorizationInfo().areActivitiesEnabled,
     "lockActive": activity != nil, "dismissed": dismissed, "message": message ?? ""]
  }
  private func notify() { if ready { channel.invokeMethod("state", arguments: state) } }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    switch call.method {
    case "ready":
      if let client = args["owner"] as? String, client != authority {
        authority = client; timeline = LukLyricsTimeline(); cardLyrics = false
      }
      ready = true
      Task { @MainActor [weak self] in
        LukWidgetPlayback.command = { [weak self] action in
          guard let self, self.ready else { throw LukPlaybackError.unavailable }
          let accepted: Bool = await withCheckedContinuation { continuation in
            self.command(action, nil) { continuation.resume(returning: $0) }
          }
          if !accepted { throw LukPlaybackError.noTrack }
        }
      }
      restoreActivity(reconnect: true)
      result(state)
    case "state":
      restoreActivity()
      result(state)
    case "sync":
      let previousKey = timeline.key
      guard args["owner"] as? String == authority,
            timeline.update(args, now: ProcessInfo.processInfo.systemUptime) else { result(false); return }
      cardLyrics = args["cardLyrics"] as? Bool ?? (previousKey == timeline.key && cardLyrics)
      let home = LukWidgetSnapshot(title: timeline.title, artist: timeline.artist, playing: timeline.playing)
      if snapshot != home {
        snapshot = home
        if let file = LukWidgetSnapshot.file, let data = try? JSONEncoder().encode(home) {
          do {
            try data.write(to: file, options: .atomic)
            WidgetCenter.shared.reloadTimelines(ofKind: "LukMusicPlayer")
          } catch { snapshot = nil }
        }
      }
      if timeline.key.isEmpty {
        if picture.prepared { picture.stop() }
        endActivity()
      } else {
        picture.refresh(force: args["discontinuity"] as? Bool == true)
        publish(force: args["forcePublish"] as? Bool == true)
      }
      result(true)
    case "startPicture":
      message = nil
      guard !timeline.key.isEmpty else { result(failure("no_song", "请先选择歌曲")); return }
      guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first(where: {
        $0.activationState == .foregroundActive
      }), var view = scene.windows.first(where: \.isKeyWindow)?.rootViewController else {
        result(failure("foreground", "请在 LukMusic 前台打开画中画")); return
      }
      while let top = view.presentedViewController { view = top }
      guard picture.show(from: view) else { result(failure("pip_unavailable", "当前设备无法准备画中画")); return }
      schedule(); result(state)
    case "stopPicture": picture.stop(); result(state)
    case "startLock":
      message = nil
      guard !timeline.key.isEmpty else { result(failure("no_song", "请先选择歌曲")); return }
      guard ActivityAuthorizationInfo().areActivitiesEnabled else {
        result(failure("live_disabled", "请在系统设置中允许 LukMusic 实时活动")); return
      }
      restoreActivity()
      do {
        if activity == nil {
          guard UIApplication.shared.applicationState == .active else {
            result(failure("foreground", "请在 LukMusic 前台开启桌面歌词")); return
          }
          let content = currentContent()
          let new = try Activity.request(attributes: LukLyricsActivity(session: UUID()),
            content: ActivityContent(state: content, staleDate: nil), pushType: nil)
          observe(new); notify()
        } else {
          publish(force: true)
        }
        result(state)
      } catch { result(failure("live_failed", error.localizedDescription)) }
    case "stopLock": endActivity(); result(state)
    default: result(FlutterMethodNotImplemented)
    }
  }

  private func failure(_ code: String, _ text: String) -> FlutterError {
    message = text; notify(); return FlutterError(code: code, message: text, details: nil)
  }

  @objc private func unlocked(_ notification: Notification) {
    guard ready else { return }
    restoreActivity(reconnect: true)
    publish(force: true)
    channel.invokeMethod("refresh", arguments: [:])
  }

  private func restoreActivity(reconnect: Bool = false) {
    if activity?.activityState == .dismissed { dismissed = true }
    let available = Activity<LukLyricsActivity>.activities.filter {
      !retiring.contains($0.id) && ($0.activityState == .active || $0.activityState == .stale)
    }
    if let existing = available.first(where: { $0.id == activity?.id }) ?? available.first {
      if reconnect || existing.id != activity?.id || observation == nil { observe(existing) }
    } else if activity != nil {
      detachActivity()
    }
    schedule()
  }

  private func observe(_ current: Activity<LukLyricsActivity>) {
    publication?.cancel(); publication = nil
    updates.reset(current.content.state)
    dismissed = false
    activity = current
    observation?.cancel()
    observation = Task { @MainActor [weak self] in
      for await status in current.activityStateUpdates {
        guard !Task.isCancelled, let self, self.activity?.id == current.id else { return }
        if status == .ended || status == .dismissed {
          self.dismissed = status == .dismissed
          self.detachActivity(); self.notify(); return
        }
        if status == .stale { self.publish(force: true) }
      }
    }
    schedule()
  }

  private func detachActivity() {
    activity = nil
    observation?.cancel(); observation = nil
    publication?.cancel(); publication = nil
    updates.reset()
    schedule()
  }

  private func endActivity() {
    guard let old = activity else { return }
    retiring.insert(old.id)
    detachActivity()
    Task { @MainActor [weak self] in
      await old.end(nil, dismissalPolicy: .immediate)
      self?.retiring.remove(old.id)
    }
    notify()
  }

  private func schedule() {
    let needed = picture.prepared || activity != nil
    if !needed { timer?.invalidate(); timer = nil; return }
    let interval = picture.prepared ? 0.05 : 0.25
    guard timer?.isValid != true || timer?.timeInterval != interval else { return }
    timer?.invalidate()
    let ticker = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
      self?.picture.refresh(); self?.publish()
    }
    ticker.tolerance = interval / 5
    timer = ticker; RunLoop.main.add(ticker, forMode: .common)
  }

  private func currentContent() -> LukLyricsActivity.ContentState {
    let row = timeline.display(at: ProcessInfo.processInfo.systemUptime)
    // ActivityKit 动态数据有容量上限；歌词时间轴本身保留全部行。
    func visible(_ text: String) -> String {
      guard text.utf8.count > 380 else { return text }
      var result = "", bytes = 0
      for char in text {
        let count = String(char).utf8.count
        if bytes + count > 370 { break }
        result.append(char); bytes += count
      }
      return result + "…"
    }
    return .init(title: visible(timeline.title), artist: visible(timeline.artist),
                 line: visible(row.line), detail: visible(row.detail), playing: timeline.speed > 0,
                 cardLyrics: cardLyrics)
  }

  private func publish(force: Bool = false) {
    guard let current = activity, !timeline.key.isEmpty else { return }
    let next = currentContent()
    guard let ticket = updates.request(next, force: force) else { return }
    publication?.cancel()
    let timestamp = Date()
    publication = Task { @MainActor [weak self] in
      guard !Task.isCancelled, self?.activity?.id == current.id else { return }
      let content = ActivityContent(state: next, staleDate: nil)
      if #available(iOS 17.2, *) {
        await current.update(content, timestamp: timestamp)
      } else {
        await current.update(content)
      }
      guard !Task.isCancelled, let self, self.activity?.id == current.id else { return }
      self.updates.finish(ticket)
      self.publication = nil
    }
  }
}
