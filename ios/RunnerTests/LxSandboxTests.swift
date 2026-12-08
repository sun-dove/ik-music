import Foundation
import Network
import WebKit
import XCTest
@testable import Runner

/// 正式 iOS 原生验收门；运行真实 WKWebView，不以模拟器结果替代后台真机验收。
@MainActor
final class LxSandboxTests: XCTestCase {
  private let controlWorld = WKContentWorld.world(name: "LukMusicLxSandbox")
  private static var webKitPrepared = false

  override func setUp() async throws {
    try await super.setUp()
    guard !Self.webKitPrepared else { return }
    // 首次准备模拟器的 WebKit 系统进程；不改变生产会话和脚本的时限。
    let loaded = expectation(description: "模拟器 WebKit 系统环境就绪")
    let navigation = LxControlNavigation { loaded.fulfill() }
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    let view = WKWebView(frame: .zero, configuration: configuration)
    view.navigationDelegate = navigation
    defer { view.navigationDelegate = nil; view.stopLoading() }
    view.loadHTMLString("<!doctype html><body></body>", baseURL: URL(string: "about:blank"))
    await fulfillment(of: [loaded], timeout: 30)
    guard navigation.finished else {
      throw LxSandboxFailure(code: "environment", message: "Simulator WebKit did not become ready")
    }
    Self.webKitPrepared = true
  }

  private func create(_ id: String = "fixture", in pool: LxWKSessionPool) async throws {
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
      pool.create(id) { result in
        switch result {
        case .success: continuation.resume(returning: ())
        case .failure(let error):
          print("LUKMUSIC_IOS_NATIVE_FAILURE=create/\(error.code):\(error.message)")
          continuation.resume(throwing: error)
        }
      }
    }
  }

  private func evaluate(_ code: String, id: String = "fixture",
                        in pool: LxWKSessionPool) async throws -> String {
    try await withCheckedThrowingContinuation { continuation in
      pool.evaluate(id, code: code) { result in
        switch result {
        case .success(let value): continuation.resume(returning: value)
        case .failure(let error):
          print("LUKMUSIC_IOS_NATIVE_FAILURE=evaluate/\(error.code):\(error.message)")
          continuation.resume(throwing: error)
        }
      }
    }
  }

  private func failure(_ result: Result<String, LxSandboxFailure>, code: String,
                       file: StaticString = #filePath, line: UInt = #line) {
    switch result {
    case .success: XCTFail("Expected \(code)", file: file, line: line)
    case .failure(let error): XCTAssertEqual(error.code, code, file: file, line: line)
    }
  }

  private func fetchControl(_ url: String, in view: WKWebView) async throws -> String {
    try await withCheckedThrowingContinuation { continuation in
      view.callAsyncJavaScript("""
        const controller = new AbortController();
        const timer = setTimeout(() => controller.abort(), 5000);
        try {
          const response = await fetch(url, {
            cache: 'no-store', credentials: 'omit', signal: controller.signal
          });
          if (!response.ok) throw Error('HTTP ' + response.status);
          return await response.text();
        } finally { clearTimeout(timer); }
        """, arguments: ["url": url], in: nil, in: controlWorld) { result in
        switch result {
        case .success(let value):
          if let text = value as? String {
            continuation.resume(returning: text)
          } else {
            continuation.resume(throwing: LxSandboxFailure.script)
          }
        case .failure(let error): continuation.resume(throwing: error)
        }
      }
    }
  }

  func testGlobalLexicalStateAndPromiseMicrotasksPersistAcrossEvaluations() async throws {
    let pool = LxWKSessionPool()
    defer { pool.closeAll() }
    try await create(in: pool)
    let first = try await evaluate(
      "const __lxFixture={value:'before'};Promise.resolve().then(()=>{__lxFixture.value='after';});'loaded';",
      in: pool)
    XCTAssertEqual(first, "loaded")
    let second = try await evaluate("__lxFixture.value", in: pool)
    XCTAssertEqual(second, "after")
    let scope = try await evaluate("typeof webkit", in: pool)
    XCTAssertEqual(scope, "undefined")
  }

  func testBrowserCryptoCanBeReplacedByBoundedPrelude() async throws {
    let pool = LxWKSessionPool()
    defer { pool.closeAll() }
    try await create(in: pool)
    let prepared = try await evaluate("""
      globalThis.crypto=(()=>{
        const pool=Uint8Array.from([17,29,41,53]);let offset=0;
        return Object.freeze({getRandomValues(value){
          const bytes=new Uint8Array(value.buffer,value.byteOffset,value.byteLength);
          if(offset+bytes.length>pool.length)throw Error('random byte budget exceeded');
          bytes.set(pool.subarray(offset,offset+bytes.length));offset+=bytes.length;return value;
        }});
      })();'prepared';
      """, in: pool)
    XCTAssertEqual(prepared, "prepared")
    let bytes = try await evaluate("Array.from(crypto.getRandomValues(new Uint8Array(4))).join(',')", in: pool)
    XCTAssertEqual(bytes, "17,29,41,53")
    let exhausted = try await evaluate(
      "(()=>{try{crypto.getRandomValues(new Uint8Array(1));return 'unexpected';}catch(e){return e.message;}})()",
      in: pool)
    XCTAssertEqual(exhausted, "random byte budget exceeded")
  }

  func testConcurrentCallsExecuteInSubmissionOrder() async throws {
    let pool = LxWKSessionPool()
    defer { pool.closeAll() }
    try await create(in: pool)
    _ = try await evaluate("let fixtureOrder=[];'ready'", in: pool)
    let completed = expectation(description: "All queued evaluations complete once")
    completed.expectedFulfillmentCount = 8
    for index in 0..<8 {
      pool.evaluate("fixture", code: "fixtureOrder.push(\(index));fixtureOrder.join(',')") { outcome in
        switch outcome {
        case .success(let value):
          XCTAssertEqual(value, (0...index).map(String.init).joined(separator: ","))
        case .failure(let error): XCTFail(error.code)
        }
        completed.fulfill()
      }
    }
    await fulfillment(of: [completed], timeout: 5)
  }

  func testSessionCapacityDuplicateAndReuseAfterClose() async throws {
    let pool = LxWKSessionPool()
    defer { pool.closeAll() }
    for id in ["one", "two", "three"] { try await create(id, in: pool) }
    XCTAssertEqual(pool.count, 3)
    for id in ["one", "four"] {
      do {
        try await create(id, in: pool)
        XCTFail("Expected session limit")
      } catch let error as LxSandboxFailure {
        XCTAssertEqual(error.code, "busy")
      }
    }
    pool.close("one")
    pool.close("one")
    try await create("one", in: pool)
    let value = try await evaluate("'fresh'", id: "one", in: pool)
    XCTAssertEqual(value, "fresh")
  }

  func testCodeAndReturnByteLimitsDoNotPoisonSession() async throws {
    let pool = LxWKSessionPool()
    defer { pool.closeAll() }
    try await create(in: pool)
    for code in ["/*" + String(repeating: "中", count: 700_000) + "*/'large'",
                 "'x'.repeat(256*1024+1)"] {
      do {
        _ = try await evaluate(code, in: pool)
        XCTFail("Expected size rejection")
      } catch let error as LxSandboxFailure {
        XCTAssertEqual(error.code, "script")
      }
    }
    let value = try await evaluate("'usable'", in: pool)
    XCTAssertEqual(value, "usable")
  }

  func testClosingPendingCreationCompletesOnceAndAllowsSameID() async throws {
    let pool = LxWKSessionPool()
    defer { pool.closeAll() }
    let cancelled = expectation(description: "Creation cancelled")
    pool.create("fixture") { result in
      switch result {
      case .success: XCTFail("Creation was synchronously closed")
      case .failure(let error): XCTAssertEqual(error.code, "cancelled")
      }
      cancelled.fulfill()
    }
    pool.close("fixture")
    await fulfillment(of: [cancelled], timeout: 2)
    try await create(in: pool)
    let value = try await evaluate("'replacement'", in: pool)
    XCTAssertEqual(value, "replacement")
  }

  func testExplicitCloseDoesNotWaitBehindInfiniteLoop() async throws {
    let pool = LxWKSessionPool()
    defer { pool.closeAll() }
    try await create(in: pool)
    let cancelled = expectation(description: "Running and queued operations cancelled")
    cancelled.expectedFulfillmentCount = 2
    pool.evaluate("fixture", code: "while(true){}") { outcome in
      self.failure(outcome, code: "cancelled")
      cancelled.fulfill()
    }
    pool.evaluate("fixture", code: "'queued'") { outcome in
      self.failure(outcome, code: "cancelled")
      cancelled.fulfill()
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { pool.close("fixture") }
    await fulfillment(of: [cancelled], timeout: 2)
    XCTAssertEqual(pool.count, 0)
    try await create(in: pool)
    let value = try await evaluate("'recovered'", in: pool)
    XCTAssertEqual(value, "recovered")
  }

  func testInfiniteEvaluationTimesOutAndReleasesSessionSlot() async throws {
    let pool = LxWKSessionPool(evaluationTimeout: 0.3)
    defer { pool.closeAll() }
    try await create(in: pool)
    let timedOut = expectation(description: "Native evaluation deadline")
    pool.evaluate("fixture", code: "while(true){}") { outcome in
      self.failure(outcome, code: "timeout")
      timedOut.fulfill()
    }
    await fulfillment(of: [timedOut], timeout: 2)
    XCTAssertEqual(pool.count, 0)
    pool.close("fixture")
    try await create(in: pool)
    let value = try await evaluate("'recovered'", in: pool)
    XCTAssertEqual(value, "recovered")
  }

  func testNetworkIsolationBlocksReachableEndpointAfterMetaRemoval() async throws {
    let server = try LxLoopbackHTTPServer()
    defer { server.close() }
    let listening = expectation(description: "本地 HTTP 对照服务就绪")
    server.listener.stateUpdateHandler = { state in
      switch state {
      case .ready, .failed:
        server.listener.stateUpdateHandler = nil
        listening.fulfill()
      default: break
      }
    }
    server.listener.start(queue: .main)
    await fulfillment(of: [listening], timeout: 5)
    guard case .ready = server.listener.state else {
      XCTFail("本地 HTTP 对照服务未能启动：\(server.listener.state)")
      return
    }
    let port = try XCTUnwrap(server.listener.port).rawValue
    let endpoint = "http://127.0.0.1:\(port)/\(server.nonce)"

    // 相同文档、隔离世界和临时存储；对照视图仅省去沙箱的内容规则与 CSP。
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    let control = WKWebView(frame: .zero, configuration: configuration)
    let loaded = expectation(description: "网络正向对照文档加载完成")
    let navigation = LxControlNavigation { loaded.fulfill() }
    control.navigationDelegate = navigation
    defer { control.navigationDelegate = nil; control.stopLoading(); control.removeFromSuperview() }
    control.loadHTMLString("<!doctype html><body></body>", baseURL: URL(string: "about:blank"))
    await fulfillment(of: [loaded], timeout: 10)
    guard navigation.finished, control.url?.absoluteString == "about:blank" else {
      XCTFail("网络正向对照文档未能加载")
      return
    }
    func verifyReachable(_ phase: String) async throws -> Bool {
      let response = try await fetchControl("\(endpoint)?\(phase)", in: control)
      XCTAssertEqual(response, server.nonce, "正向对照必须实际读到 nonce，不能把 ATS、CORS 或网络失败当作隔离成功")
      return response == server.nonce
    }
    guard try await verifyReachable("before") else { return }
    XCTAssertEqual(server.requestCount, 1)
    let requestsBefore = server.requestCount

    let pool = LxWKSessionPool()
    defer { pool.closeAll() }
    try await create(in: pool)
    _ = try await evaluate("""
      let fixtureNetwork='pending';
      document.querySelector('meta[http-equiv]').remove();
      fetch('\(endpoint)?sandbox',{cache:'no-store',credentials:'omit'}).then(
        ()=>{fixtureNetwork='unexpected';},()=>{fixtureNetwork='blocked';});
      'requested';
      """, in: pool)
    var state = "pending"
    for _ in 0..<250 {
      state = try await evaluate("fixtureNetwork", in: pool)
      if state != "pending" { break }
      try await Task.sleep(nanoseconds: 20_000_000)
    }
    XCTAssertEqual(state, "blocked")
    try await Task.sleep(nanoseconds: 250_000_000)
    XCTAssertEqual(server.requestCount, requestsBefore, "被隔离的 fetch 不得抵达本地服务")

    _ = try await evaluate("location.href='\(endpoint)?navigation';'requested'", in: pool)
    try await Task.sleep(nanoseconds: 250_000_000)
    let location = try await evaluate("location.href", in: pool)
    XCTAssertEqual(location, "about:blank")
    XCTAssertEqual(server.requestCount, requestsBefore, "被拒绝的导航不得抵达本地服务")
    guard try await verifyReachable("after") else { return }
    XCTAssertEqual(server.requestCount, requestsBefore + 1, "负向对照之后服务仍须可用")
  }
}

@MainActor
private final class LxControlNavigation: NSObject, WKNavigationDelegate {
  private var completion: (() -> Void)?
  private(set) var finished = false

  init(completion: @escaping () -> Void) { self.completion = completion }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    finished = true
    finish()
  }

  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
    finish()
  }

  func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
               withError error: Error) {
    finish()
  }

  private func finish() {
    let callback = completion
    completion = nil
    callback?()
  }
}

/// 所有回调都在主队列执行；仅监听回环地址，验收结束后关闭监听与连接。
private final class LxLoopbackHTTPServer {
  let nonce = UUID().uuidString
  let listener: NWListener
  private(set) var requestCount = 0
  private var connections: [NWConnection] = []

  init() throws {
    let parameters = NWParameters.tcp
    parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
    listener = try NWListener(using: parameters, on: .any)
    listener.newConnectionHandler = { [weak self] connection in
      guard let self = self else { connection.cancel(); return }
      self.connections.append(connection)
      connection.start(queue: .main)
      self.receiveHeader(connection)
    }
  }

  private func receiveHeader(_ connection: NWConnection, buffered: Data = Data()) {
    connection.receive(minimumIncompleteLength: 1, maximumLength: 8_192) { [weak self] data, _, complete, error in
      guard let self = self, error == nil, let data = data, !data.isEmpty else {
        connection.cancel()
        return
      }
      let request = buffered + data
      guard request.count <= 8_192 else { connection.cancel(); return }
      guard request.range(of: Data("\r\n\r\n".utf8)) != nil else {
        if complete { connection.cancel() } else { self.receiveHeader(connection, buffered: request) }
        return
      }
      self.requestCount += 1
      let response = "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n"
        + "Access-Control-Allow-Origin: *\r\nCache-Control: no-store\r\n"
        + "Content-Length: \(self.nonce.utf8.count)\r\nConnection: close\r\n\r\n\(self.nonce)"
      connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
    }
  }

  func close() {
    listener.stateUpdateHandler = nil
    listener.newConnectionHandler = nil
    listener.cancel()
    connections.forEach { $0.cancel() }
    connections.removeAll()
  }
}
