import XCTest
@testable import Runner

/// 正式 iOS 原生验收门；运行真实 WKWebView，不以模拟器结果替代后台真机验收。
@MainActor
final class LxSandboxTests: XCTestCase {
  private func create(_ id: String = "fixture", in pool: LxWKSessionPool) async throws {
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
      pool.create(id) { result in
        switch result {
        case .success: continuation.resume(returning: ())
        case .failure(let error): continuation.resume(throwing: error)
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
        case .failure(let error): continuation.resume(throwing: error)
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

  func testCSPBlocksDirectFetchEvenAfterMetaRemoval() async throws {
    let pool = LxWKSessionPool()
    defer { pool.closeAll() }
    try await create(in: pool)
    _ = try await evaluate("""
      let fixtureNetwork='pending',fixtureViolation='';
      document.addEventListener('securitypolicyviolation',e=>{fixtureViolation=e.effectiveDirective;});
      document.querySelector('meta[http-equiv]').remove();
      fetch('https://127.0.0.1:9/lukmusic-isolation-gate').then(
        ()=>{fixtureNetwork='unexpected';},()=>{fixtureNetwork='blocked';});
      'requested';
      """, in: pool)
    var state = ""
    for _ in 0..<50 {
      state = try await evaluate("fixtureNetwork+':'+fixtureViolation", in: pool)
      if state == "blocked:connect-src" { break }
      try await Task.sleep(nanoseconds: 20_000_000)
    }
    XCTAssertEqual(state, "blocked:connect-src")
    _ = try await evaluate("location.href='https://127.0.0.1:9/navigation';'requested'", in: pool)
    try await Task.sleep(nanoseconds: 100_000_000)
    let location = try await evaluate("location.href", in: pool)
    XCTAssertEqual(location, "about:blank")
  }
}
