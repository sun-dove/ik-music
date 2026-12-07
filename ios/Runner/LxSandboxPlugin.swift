import Flutter
import Foundation
import WebKit

struct LxSandboxFailure: Error {
  let code: String
  let message: String

  static let cancelled = LxSandboxFailure(code: "cancelled", message: "Session closed")
  static let script = LxSandboxFailure(code: "script", message: "Script evaluation failed")
  static let timeout = LxSandboxFailure(code: "timeout", message: "Script evaluation timed out")

  var flutterError: FlutterError {
    FlutterError(code: code, message: message, details: nil)
  }
}

/// 仅 iOS 入口注册；脚本没有文件、账号或原生网络桥。
final class LxSandboxPlugin: NSObject, FlutterPlugin {
  private let sessions = LxWKSessionPool()

  static func register(with registrar: FlutterPluginRegistrar) {
    let plugin = LxSandboxPlugin()
    let channel = FlutterMethodChannel(
      name: "app.videomusic.player/lx_sandbox", binaryMessenger: registrar.messenger())
    registrar.addMethodCallDelegate(plugin, channel: channel)
    registrar.publish(plugin)
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard let arguments = call.arguments as? [String: Any],
          let id = arguments["id"] as? String, id.utf16.count <= 160 else {
      result(FlutterError(code: "arguments", message: "Invalid session", details: nil))
      return
    }
    switch call.method {
    case "create":
      sessions.create(id) { outcome in
        switch outcome {
        case .success: result(nil)
        case .failure(let error): result(error.flutterError)
        }
      }
    case "evaluate":
      guard let code = arguments["code"] as? String else {
        result(LxSandboxFailure.script.flutterError)
        return
      }
      sessions.evaluate(id, code: code) { outcome in
        switch outcome {
        case .success(let value): result(value)
        case .failure(let error): result(error.flutterError)
        }
      }
    case "close":
      sessions.close(id)
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  func detachFromEngine(for registrar: FlutterPluginRegistrar) {
    sessions.closeAll()
  }
}

/// Flutter 与 WKWebView 均在主线程调用此对象；每个会话独立排队。
final class LxWKSessionPool {
  private var sessions: [String: LxWKSession] = [:]
  private let evaluationTimeout: TimeInterval

  init(evaluationTimeout: TimeInterval = 12) {
    self.evaluationTimeout = evaluationTimeout
  }

  var count: Int { sessions.count }

  func create(_ id: String, completion: @escaping (Result<Void, LxSandboxFailure>) -> Void) {
    guard id.utf16.count <= 160 else {
      completion(.failure(LxSandboxFailure(code: "arguments", message: "Invalid session")))
      return
    }
    guard sessions[id] == nil, sessions.count < 3 else {
      completion(.failure(LxSandboxFailure(code: "busy", message: "Sandbox session limit")))
      return
    }
    let session = LxWKSession(evaluationTimeout: evaluationTimeout)
    sessions[id] = session
    session.onClose = { [weak self, weak session] in
      if let session = session, self?.sessions[id] === session {
        self?.sessions.removeValue(forKey: id)
      }
    }
    session.start(completion: completion)
  }

  func evaluate(_ id: String, code: String,
                completion: @escaping (Result<String, LxSandboxFailure>) -> Void) {
    guard let session = sessions[id] else {
      completion(.failure(.cancelled))
      return
    }
    session.evaluate(code, completion: completion)
  }

  func close(_ id: String) {
    sessions.removeValue(forKey: id)?.close()
  }

  func closeAll() {
    let active = Array(sessions.values)
    sessions.removeAll()
    active.forEach { $0.close() }
  }
}

private enum LxWKRules {
  private static var cached: WKContentRuleList?
  private static var pending: [(WKContentRuleList?) -> Void] = []

  static func load(_ completion: @escaping (WKContentRuleList?) -> Void) {
    if let cached = cached {
      completion(cached)
      return
    }
    pending.append(completion)
    guard pending.count == 1 else { return }
    let rules = #"[{"trigger":{"url-filter":".*"},"action":{"type":"block"}}]"#
    WKContentRuleListStore.default().compileContentRuleList(
      forIdentifier: "LukMusicLxDenyAllV1", encodedContentRuleList: rules
    ) { rule, _ in
      DispatchQueue.main.async {
        cached = rule
        let callbacks = pending
        pending.removeAll()
        callbacks.forEach { $0(rule) }
      }
    }
  }
}

private final class LxWKEvaluation {
  private var completion: ((Result<String, LxSandboxFailure>) -> Void)?
  let code: String
  var timer: DispatchWorkItem?

  init(code: String, completion: @escaping (Result<String, LxSandboxFailure>) -> Void) {
    self.code = code
    self.completion = completion
  }

  func finish(_ outcome: Result<String, LxSandboxFailure>) {
    timer?.cancel()
    timer = nil
    let callback = completion
    completion = nil
    callback?(outcome)
  }
}

/// WK 没有公开的逐会话堆上限或强制杀进程 API；有界取消不代表硬内存隔离。
private final class LxWKSession: NSObject, WKNavigationDelegate, WKUIDelegate {
  private let evaluationTimeout: TimeInterval
  private let world = WKContentWorld.world(name: "LukMusicLxSandbox")
  private var view: WKWebView?
  private var starting: ((Result<Void, LxSandboxFailure>) -> Void)?
  private var startTimer: DispatchWorkItem?
  private var queue: [LxWKEvaluation] = []
  private var active: LxWKEvaluation?
  private var initialNavigation = true
  private var ready = false
  private var closed = false
  var onClose: (() -> Void)?

  init(evaluationTimeout: TimeInterval) {
    self.evaluationTimeout = evaluationTimeout
  }

  func start(completion: @escaping (Result<Void, LxSandboxFailure>) -> Void) {
    starting = completion
    let timer = DispatchWorkItem { [weak self] in self?.close(reason: .timeout) }
    startTimer = timer
    DispatchQueue.main.asyncAfter(deadline: .now() + 12, execute: timer)
    LxWKRules.load { [weak self] rules in
      guard let self = self, !self.closed else { return }
      guard let rules = rules else {
        self.close(reason: LxSandboxFailure(code: "unsupported", message: "Sandbox rules unavailable"))
        return
      }
      let configuration = WKWebViewConfiguration()
      configuration.websiteDataStore = .nonPersistent()
      configuration.processPool = WKProcessPool()
      configuration.userContentController.add(rules)
      configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
      configuration.mediaTypesRequiringUserActionForPlayback = .all
      let view = WKWebView(frame: .zero, configuration: configuration)
      view.navigationDelegate = self
      view.uiDelegate = self
      self.view = view
      let policy = "default-src 'none'; script-src 'unsafe-eval'; connect-src 'none'; "
        + "img-src 'none'; style-src 'none'; font-src 'none'; media-src 'none'; "
        + "frame-src 'none'; child-src 'none'; worker-src 'none'; object-src 'none'; "
        + "base-uri 'none'; form-action 'none'"
      view.loadHTMLString(
        "<!doctype html><meta http-equiv=\"Content-Security-Policy\" content=\"\(policy)\"><body></body>",
        baseURL: URL(string: "about:blank"))
    }
  }

  func evaluate(_ code: String, completion: @escaping (Result<String, LxSandboxFailure>) -> Void) {
    guard !closed else { completion(.failure(.cancelled)); return }
    guard code.utf8.count <= 2 * 1024 * 1024 else {
      completion(.failure(.script))
      return
    }
    guard queue.count < 32 else {
      completion(.failure(LxSandboxFailure(code: "busy", message: "Evaluation queue limit")))
      return
    }
    queue.append(LxWKEvaluation(code: code, completion: completion))
    runNext()
  }

  private func runNext() {
    guard ready, !closed, active == nil, !queue.isEmpty, let view = view else { return }
    let operation = queue.removeFirst()
    active = operation
    let timer = DispatchWorkItem { [weak self, weak operation] in
      guard let self = self, let operation = operation, self.active === operation else { return }
      self.close(reason: .timeout)
    }
    operation.timer = timer
    DispatchQueue.main.asyncAfter(deadline: .now() + evaluationTimeout, execute: timer)
    // 直接在同一全局环境求值，保留 const __lxV2 等词法状态；不等待返回的 Promise。
    view.evaluateJavaScript(operation.code, in: nil, in: world) { [weak self, weak operation] result in
      guard let self = self, let operation = operation,
            !self.closed, self.active === operation else { return }
      self.active = nil
      switch result {
      case .success(let value):
        if value is NSNull {
          operation.finish(.success(""))
        } else if let value = value as? String, value.utf8.count <= 256 * 1024 {
          operation.finish(.success(value))
        } else {
          operation.finish(.failure(.script))
        }
      case .failure:
        operation.finish(.failure(.script))
      }
      self.runNext()
    }
  }

  func close(reason: LxSandboxFailure = .cancelled) {
    guard !closed else { return }
    closed = true
    startTimer?.cancel()
    startTimer = nil
    let creating = starting
    starting = nil
    let executing = active
    active = nil
    let waiting = queue
    queue.removeAll()
    view?.navigationDelegate = nil
    view?.uiDelegate = nil
    view?.stopLoading()
    view?.removeFromSuperview()
    view = nil
    onClose?()
    onClose = nil
    creating?(.failure(reason))
    executing?.finish(.failure(reason))
    waiting.forEach { $0.finish(.failure(reason)) }
  }

  func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
               decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
    if initialNavigation, navigationAction.request.url?.absoluteString == "about:blank",
       navigationAction.targetFrame?.isMainFrame == true {
      initialNavigation = false
      decisionHandler(.allow)
    } else {
      decisionHandler(.cancel)
    }
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    guard !closed, !ready else { return }
    // Web Crypto 的只读访问器会使共享 prelude 的赋值静默失败，先提供可写的隔离属性。
    let preparation = "Object.defineProperty(globalThis,'crypto',"
      + "{value:undefined,writable:true,configurable:true});"
      + "Object.defineProperty(globalThis,'webkit',"
      + "{value:undefined,writable:false,configurable:false});'ready';"
    webView.evaluateJavaScript(preparation, in: nil, in: world) { [weak self] result in
      guard let self = self, !self.closed else { return }
      guard case .success(let value) = result, value as? String == "ready" else {
        self.close(reason: LxSandboxFailure(code: "unsupported", message: "Sandbox setup failed"))
        return
      }
      self.ready = true
      self.startTimer?.cancel()
      self.startTimer = nil
      let completion = self.starting
      self.starting = nil
      completion?(.success(()))
      self.runNext()
    }
  }

  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
    close(reason: .script)
  }

  func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
               withError error: Error) {
    close(reason: .script)
  }

  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    close(reason: .script)
  }

  func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
               for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
    nil
  }

  func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
               initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
    completionHandler()
  }

  func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
               initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
    completionHandler(false)
  }

  func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String,
               defaultText: String?, initiatedByFrame frame: WKFrameInfo,
               completionHandler: @escaping (String?) -> Void) {
    completionHandler(nil)
  }

  @available(iOS 15.0, *)
  func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
               initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
               decisionHandler: @escaping (WKPermissionDecision) -> Void) {
    decisionHandler(.deny)
  }
}
