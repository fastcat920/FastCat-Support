import Foundation
import XCTest

@testable import FastCatSupport

final class MockTransport: URLProtocol {
  static var handler: ((URLRequest) throws -> (Int, FastCatObject))?
  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func startLoading() {
    do {
      let (status, body) = try Self.handler!(request)
      let response = HTTPURLResponse(
        url: request.url!, statusCode: status, httpVersion: nil,
        headerFields: ["Content-Type": "application/json"])!
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      client?.urlProtocol(self, didLoad: try JSONEncoder().encode(body))
      client?.urlProtocolDidFinishLoading(self)
    } catch { client?.urlProtocol(self, didFailWithError: error) }
  }
  override func stopLoading() {}
}
@MainActor final class ClientTests: XCTestCase {
  func client(store: MemoryStore = .init()) -> FastCatSupport {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [MockTransport.self]
    let client = FastCatSupport(
      configuration: .init(
        baseURL: URL(string: "https://support.example.test")!, appKey: "key",
        user: .init(id: "account")), store: store, session: URLSession(configuration: config))
    client.session = ["id": .string("chat"), "token": .string("secret")]
    return client
  }
  nonisolated static func body(_ request: URLRequest) throws -> FastCatObject {
    if let data = request.httpBody {
      return try JSONDecoder().decode(FastCatObject.self, from: data)
    }
    guard let stream = request.httpBodyStream else { return [:] }
    stream.open()
    defer { stream.close() }
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    while stream.hasBytesAvailable {
      let count = stream.read(&buffer, maxLength: buffer.count)
      if count <= 0 { break }
      data.append(contentsOf: buffer.prefix(count))
    }
    return try JSONDecoder().decode(FastCatObject.self, from: data)
  }
  func testPaginationDrainsAllPagesAndRefreshDoesNotScroll() async throws {
    let client = client()
    var after: [Int] = []
    MockTransport.handler = { request in
      if request.url!.path == "/api/widget" {
        let cursor = Int(
          URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!.first {
            $0.name == "after"
          }!.value!)!
        after.append(cursor)
        let ids = cursor == 0 ? Array(1...200) : cursor == 200 ? [201] : []
        return (
          200,
          [
            "messages": .array(
              ids.map {
                .object([
                  "id": .string("m\($0)"), "seq": .number(Double($0)), "role": .string("agent"),
                ])
              }), "nextCursor": .number(Double(ids.last ?? cursor)), "hasMore": .bool(cursor == 0),
            "receipts": .object([:]),
          ]
        )
      }
      return (200, [:])
    }
    try await client.refresh()
    XCTAssertEqual(client.messages.count, 201)
    XCTAssertEqual(after, [0, 200])
    let scroll = client.scrollGeneration
    try await client.refresh()
    XCTAssertEqual(client.scrollGeneration, scroll)
  }
  func testIncomingAndThinkingTriggerScrollEvenWhileReadingHistory() async throws {
    let client = client()
    var stage = 0
    MockTransport.handler = { req in
      guard req.url!.path == "/api/widget" else { return (200, [:]) }
      return (
        200,
        [
          "messages": .array(
            stage == 1
              ? [.object(["id": .string("reply"), "seq": .number(1), "role": .string("agent")])]
              : []),
          "automation": .object([
            "typing": .bool(stage == 2), "draft": .string(stage == 2 ? "hello" : ""),
          ]),
        ]
      )
    }
    try await client.refresh()
    let first = client.scrollGeneration
    stage = 1
    try await client.refresh()
    XCTAssertGreaterThan(client.scrollGeneration, first)
    let second = client.scrollGeneration
    stage = 2
    try await client.refresh()
    XCTAssertGreaterThan(client.scrollGeneration, second)
    let third = client.scrollGeneration
    try await client.refresh()
    XCTAssertEqual(client.scrollGeneration, third)
  }
  func testSendRetryKeepsIdAndPendingUntilServerEcho() async throws {
    let client = client()
    var ids: [String] = []
    var accepted = false
    MockTransport.handler = { req in
      if req.url!.path.hasSuffix("/messages") {
        ids.append(try Self.body(req).text("clientId"))
        if !accepted { throw URLError(.networkConnectionLost) }
        return (200, ["id": .string("server-id")])
      }
      if req.url!.path == "/api/widget" {
        return (
          200,
          [
            "messages": .array(
              accepted
                ? [
                  .object([
                    "id": .string("server-id"), "seq": .number(1), "role": .string("visitor"),
                    "body": .string("hi"),
                  ])
                ] : [])
          ]
        )
      }
      return (200, [:])
    }
    await client.send("hi")
    XCTAssertEqual(client.pending.count, 1)
    XCTAssertEqual(client.pending.first?.status, .failed)
    accepted = true
    await client.retry(client.pending[0].id)
    XCTAssertEqual(ids.count, 2)
    XCTAssertEqual(ids[0], ids[1])
    XCTAssertTrue(client.pending.isEmpty)
    XCTAssertEqual(client.messages.count, 1)
  }
  func testReadReceiptsOnlyReadWhenVisible() async throws {
    let client = client()
    var read: [Int] = []
    MockTransport.handler = { req in
      if req.url!.path.hasSuffix("/receipts") { read.append(try Self.body(req).integer("readSeq")) }
      if req.url!.path == "/api/widget" {
        return (
          200,
          [
            "messages": .array([
              .object(["id": .string("1"), "seq": .number(9), "role": .string("agent")])
            ])
          ]
        )
      }
      return (200, [:])
    }
    try await client.refresh()
    client.visible = true
    try await client.refresh()
    XCTAssertEqual(read, [0, 9])
  }
  func testDiagnosisRequiresConsentAndRepairIsNeverExecutedTwice() async throws {
    let store = MemoryStore()
    let client = client(store: MemoryStore())
    client.visible = true
    let expiry = FastCatJSON.number(Date().addingTimeInterval(600).timeIntervalSince1970 * 1000)
    let row: FastCatObject = [
      "id": .string("repair"), "status": .string("pending"), "operation": .string("reconnect"),
      "expires": expiry,
    ]
    let grant: FastCatObject = [
      "id": .string("grant"), "expires": expiry, "capabilities": .array([.string("reconnect")]),
    ]
    let initial: FastCatObject = [
      "repairs": .array([.object(row)]), "consents": .object(["operation": .object(grant)]),
    ]
    var executions = 0
    var recovered = 0
    var uploads = 0
    let result: FastCatObject = [
      "outcome": .string("succeeded"), "summary": .string("checked"), "verified": .bool(true),
      "snapshotAvailable": .bool(false), "rollback": .string("not_needed"),
    ]
    client.repairHandlers["reconnect"] = .init(
      execute: { request in
        try request.checkAuthorization()
        XCTAssertNotNil(request.executionKey)
        executions += 1
        return result
      },
      recover: { _ in
        recovered += 1
        return result
      })
    client.assistanceState = ["repairs": .array([.object(row)])]
    MockTransport.handler = { req in
      let body = try Self.body(req)
      if body.text("action") == "repair_accept" {
        var running = row
        running["status"] = .string("running")
        return (200, ["repairs": .array([.object(running)])])
      }
      if body.text("action") == "repair_result" {
        uploads += 1
        if uploads == 1 { throw URLError(.networkConnectionLost) }
        return (200, ["repairs": .array([])])
      }
      return (200, [:])
    }
    try await client.processAssistance()
    XCTAssertEqual(executions, 0)
    client.assistanceState = initial
    do {
      try await client.processAssistance()
      XCTFail("Expected lost upload")
    } catch {}
    XCTAssertEqual(executions, 1)
    XCTAssertFalse(client.assistanceState.object("consents").isEmpty)
    try await client.processAssistance()
    try await client.processAssistance()
    XCTAssertEqual(executions, 1)
    XCTAssertEqual(uploads, 2)
    XCTAssertEqual(recovered, 0)
    // A new client using the same durable store only invokes read-only recovery.
    let second = self.client(store: store)
    second.visible = true
    second.assistanceState = initial
    var running = row
    running["status"] = .string("unknown")
    second.assistanceState["repairs"] = .array([.object(running)])
    try second.persist(
      ["repair": .object(["executionKey": .string(String(repeating: "a", count: 64))])],
      key: "repair-ledger:chat")
    second.repairHandlers = client.repairHandlers
    try await second.processAssistance()
    try await second.processAssistance()
    XCTAssertEqual(executions, 1)
    XCTAssertEqual(recovered, 1)
  }
  func testConsentPromptUsesActualScopeAndExpiry() {
    let client = client()
    client.visible = true
    let expiry = FastCatJSON.number(Date().addingTimeInterval(300).timeIntervalSince1970 * 1000)
    let grant: FastCatObject = [
      "id": .string("q"), "expires": expiry, "capabilities": .array([.string("basic")]),
    ]
    let row: FastCatObject = [
      "id": .string("r"), "status": .string("pending"), "expires": expiry,
      "capability": .string("basic"),
    ]
    client.assistanceState = [
      "consents": .object(["query": .object(grant)]), "requests": .array([.object(row)]),
      "device": .object(["capabilities": .array([.string("basic"), .string("logs")])]),
    ]
    XCTAssertTrue(client.activeConsent("query"))
    XCTAssertFalse(client.needsConsent("query"))
    client.hostLanguage = "en"
    XCTAssertFalse(
      client.consentDescription(scope: "query", granted: true).contains("Redacted logs"))
    var expanded = row
    expanded["capability"] = .string("logs")
    client.assistanceState["requests"] = .array([.object(expanded)])
    XCTAssertTrue(client.needsConsent("query"))
    expanded["expires"] = .number(1)
    client.assistanceState["requests"] = .array([.object(expanded)])
    XCTAssertFalse(client.needsConsent("query"))
    var expired = grant
    expired["expires"] = .number(1)
    client.assistanceState["consents"] = .object(["query": .object(expired)])
    XCTAssertFalse(client.activeConsent("query"))
  }
  func testExpiredConsentCannotCollectAndErrorsAreLocalized() async throws {
    let client = client()
    client.visible = true
    var collected = false
    client.diagnosticHandlers["basic"] = { _ in
      collected = true
      return [:]
    }
    client.assistanceState = [
      "requests": .array([
        .object([
          "id": .string("query"), "status": .string("pending"), "capability": .string("basic"),
        ])
      ])
    ]
    try await client.processAssistance()
    XCTAssertFalse(collected)
    client.hostLanguage = "zh"
    client.show(URLError(.secureConnectionFailed))
    XCTAssertEqual(client.errorText, "操作未完成，请检查网络后重试")
    client.hostLanguage = "en"
    client.show(URLError(.secureConnectionFailed))
    XCTAssertEqual(client.errorText, "Unable to complete. Check your connection and retry.")
  }
}
