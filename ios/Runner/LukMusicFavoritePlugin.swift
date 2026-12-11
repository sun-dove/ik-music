import Flutter
import MediaPlayer

final class LukMusicFavoritePlugin: NSObject, FlutterPlugin {
  private let channel: FlutterMethodChannel
  private let command = MPRemoteCommandCenter.shared().likeCommand
  private var token: Any?
  private var enabledObservation: NSKeyValueObservation?
  private var songKey: String?
  private var pending = false

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(name: "ik.music/ios.favorite",
                                       binaryMessenger: registrar.messenger())
    let plugin = LukMusicFavoritePlugin(channel: channel)
    registrar.addMethodCallDelegate(plugin, channel: channel)
  }

  private init(channel: FlutterMethodChannel) {
    self.channel = channel
    super.init()
    command.localizedTitle = "喜欢"
    command.localizedShortTitle = "喜欢"
    token = command.addTarget { [weak self] event in
      guard let self, let feedback = event as? MPFeedbackCommandEvent else {
        return .commandFailed
      }
      // 系统可能从后台队列交付，所有状态与 Flutter 通道在主线程使用。
      let perform = { () -> MPRemoteCommandHandlerStatus in
        guard let key = self.songKey, !self.pending else { return .noActionableNowPlayingItem }
        self.pending = true
        self.channel.invokeMethod("setFavorite", arguments: ["key": key, "liked": !feedback.isNegative]) { [weak self] _ in
          self?.pending = false
        }
        return .success
      }
      return Thread.isMainThread ? perform() : DispatchQueue.main.sync(execute: perform)
    }
    // audio_service 第一次开始播放时会重置共享命令中心的可用动作。
    enabledObservation = command.observe(\.isEnabled, options: [.new]) { [weak self] _, change in
      guard change.newValue == false else { return }
      DispatchQueue.main.async {
        guard let self, self.songKey != nil, !self.command.isEnabled else { return }
        self.command.isEnabled = true
      }
    }
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard call.method == "update" else { result(FlutterMethodNotImplemented); return }
    guard let data = call.arguments as? [String: Any], let liked = data["liked"] as? Bool else {
      result(FlutterError(code: "arguments", message: "收藏状态无效", details: nil))
      return
    }
    songKey = data["key"] as? String
    command.isActive = songKey != nil && liked
    command.isEnabled = songKey != nil
    result(nil)
  }

  deinit {
    enabledObservation?.invalidate()
    if let token { command.removeTarget(token) }
  }
}
