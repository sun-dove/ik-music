import ActivityKit
import AVKit
import Flutter
import WidgetKit

final class LukSystemLyricsPlugin: NSObject, FlutterPlugin {
  private let channel: FlutterMethodChannel
  private let picture = LukLyricsPicture()
  private var timeline = LukLyricsTimeline()
  private var activity: Activity<LukLyricsActivity>?
  private var observation: Task<Void, Never>?
  private var publication: Task<Void, Never>?
  private var lastContent: LukLyricsActivity.ContentState?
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
     "lockActive": activity != nil, "message": message ?? ""]
  }
  private func notify() { if ready { channel.invokeMethod("state", arguments: state) } }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    switch call.method {
    case "ready":
      if let client = args["owner"] as? String, client != authority {
        authority = client; timeline = LukLyricsTimeline()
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
      if activity == nil, let existing = Activity<LukLyricsActivity>.activities.first(where: {
        $0.activityState == .active || $0.activityState == .stale
      }) { observe(existing) }
      result(state)
    case "state": result(state)
    case "sync":
      guard args["owner"] as? String == authority,
            timeline.update(args, now: ProcessInfo.processInfo.systemUptime) else { result(false); return }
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
        publish()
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
      do {
        if activity == nil {
          let content = currentContent()
          let new = try Activity.request(attributes: LukLyricsActivity(session: UUID()),
            content: ActivityContent(state: content, staleDate: nil), pushType: nil)
          lastContent = content; observe(new)
        }
        schedule(); result(state)
      } catch { result(failure("live_failed", error.localizedDescription)) }
    case "stopLock": endActivity(); result(state)
    default: result(FlutterMethodNotImplemented)
    }
  }

  private func failure(_ code: String, _ text: String) -> FlutterError {
    message = text; notify(); return FlutterError(code: code, message: text, details: nil)
  }

  private func observe(_ current: Activity<LukLyricsActivity>) {
    activity = current
    observation?.cancel()
    observation = Task { @MainActor [weak self] in
      for await status in current.activityStateUpdates {
        guard let self, self.activity?.id == current.id else { return }
        if status == .ended || status == .dismissed {
          self.activity = nil; self.lastContent = nil; self.schedule(); self.notify(); return
        }
      }
    }
    schedule(); notify()
  }

  private func endActivity() {
    guard let old = activity else { return }
    activity = nil; observation?.cancel(); lastContent = nil
    let pending = publication; publication = nil
    Task { await pending?.value; await old.end(nil, dismissalPolicy: .immediate) }
    schedule(); notify()
  }

  private func schedule() {
    let needed = picture.prepared || activity != nil
    if !needed { timer?.invalidate(); timer = nil; return }
    let interval = picture.prepared ? 0.05 : 0.25
    guard timer?.timeInterval != interval else { return }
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
                 line: visible(row.line), detail: visible(row.detail), playing: timeline.speed > 0)
  }

  private func publish() {
    guard let current = activity else { return }
    let next = currentContent()
    guard next != lastContent else { return }
    lastContent = next
    let previous = publication
    publication = Task { @MainActor [weak self] in
      await previous?.value
      guard self?.activity?.id == current.id, self?.lastContent == next else { return }
      await current.update(ActivityContent(state: next, staleDate: nil))
    }
  }
}
