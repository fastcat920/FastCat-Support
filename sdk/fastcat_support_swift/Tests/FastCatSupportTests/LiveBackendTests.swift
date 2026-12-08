import Foundation
import XCTest

@testable import FastCatSupport

/// Run ONLY against a disposable initialized server, never production:
/// FASTCAT_SWIFT_TEST_URL=http://127.0.0.1:18643 swift test --filter LiveBackendTests
@MainActor final class LiveBackendTests: XCTestCase {
  func testRealBackendChatAttachmentConsentPushAndSessionRestore() async throws {
    guard let address = ProcessInfo.processInfo.environment["FASTCAT_SWIFT_TEST_URL"],
      let base = URL(string: address), ["localhost", "127.0.0.1"].contains(base.host ?? "")
    else { throw XCTSkip("Requires a disposable local FastCat backend") }
    let http = URLSession(configuration: .ephemeral)
    func call(_ path: String, _ body: FastCatObject? = nil, cookie: String? = nil) async throws -> (
      FastCatObject, HTTPURLResponse
    ) {
      var request = URLRequest(url: base.appendingPathComponent("api/" + path))
      request.httpMethod = body == nil ? "GET" : "POST"
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
      request.setValue(cookie, forHTTPHeaderField: "Cookie")
      if let body { request.httpBody = try JSONEncoder().encode(body) }
      let (data, response) = try await http.data(for: request)
      let r = response as! HTTPURLResponse
      XCTAssertTrue(
        (200..<300).contains(r.statusCode), "\(path): \(String(data: data, encoding: .utf8) ?? "")")
      return (try JSONDecoder().decode(FastCatObject.self, from: data), r)
    }
    // Use URLComponents for the query rather than appending a path containing '?'.
    var req = URLRequest(url: URL(string: address + "/api/widget/config?client=sdk")!)
    req.httpMethod = "GET"
    let (configData, _) = try await http.data(for: req)
    let actualConfig = try JSONDecoder().decode(FastCatObject.self, from: configData)
    let store = MemoryStore()
    let configuration = FastCatConfiguration(
      baseURL: base, appKey: actualConfig.text("appKey"),
      user: .init(
        id: "swift-live-" + UUID().uuidString, email: "swift-visitor@local.test",
        profile: ["platform": .string("ios")]))
    let client = FastCatSupport(configuration: configuration, store: store)
    client.diagnosticHandlers["basic"] = { request in
      try request.checkAuthorization()
      return [
        "summary": .string("Swift diagnostic fixture"), "appVersion": .string("1.0"),
        "platform": .string("ios"),
      ]
    }
    client.visible = true
    client.soundEnabled = false
    await client.connect()
    XCTAssertNil(client.errorText)
    XCTAssertFalse(client.conversationID.isEmpty)
    let conversation = client.conversationID
    await client.send("Swift live contract test")
    try await client.refresh()
    XCTAssertTrue(client.messages.contains { $0.body == "Swift live contract test" })
    XCTAssertTrue(client.pending.isEmpty)
    await client.send(.init(data: Data("Attachment fixture".utf8), filename: "fixture.txt"))
    try await client.refresh()
    for _ in 0..<40 {
      if client.messages.contains(where: { !$0.attachment.isEmpty }) { break }
      try await Task.sleep(nanoseconds: 50_000_000)
    }
    XCTAssertNil(client.errorText)
    let attachment = try XCTUnwrap(client.messages.first { !$0.attachment.isEmpty })
    let bytes = try await client.attachment(attachment.attachment.text("id"))
    XCTAssertEqual(bytes, Data("Attachment fixture".utf8))
    let (_, login) = try await call(
      "login",
      [
        "email": .string("swift@local.test"),
        "password": .string("swift-integration-test-password"),
      ])
    let cookie = try XCTUnwrap(
      login.value(forHTTPHeaderField: "Set-Cookie")?.components(separatedBy: ";").first)
    _ = try await call(
      "conversations/" + conversation + "/messages",
      ["body": .string("SSE live reply"), "clientId": .string(UUID().uuidString)], cookie: cookie)
    for _ in 0..<40 {
      if client.messages.contains(where: { $0.body == "SSE live reply" }) { break }
      try await Task.sleep(nanoseconds: 50_000_000)
    }
    XCTAssertTrue(
      client.messages.contains(where: { $0.body == "SSE live reply" }),
      "Staff reply must arrive over SSE without manual refresh")
    let (diagnostic, _) = try await call(
      "conversations/" + conversation + "/assistance",
      ["capability": .string("basic"), "reason": .string("Swift fixture")], cookie: cookie)
    await client.setConsent(scope: "query", grant: true)
    var completed = false
    for _ in 0..<40 {
      let state = try await client.assistance()
      if state.rows("requests").contains(where: {
        $0.text("id") == diagnostic.text("id") && $0.text("status") == "succeeded"
      }) {
        completed = true
        break
      }
      try await Task.sleep(nanoseconds: 50_000_000)
    }
    XCTAssertTrue(completed)
    try await client.registerAPNsToken(Data(repeating: 0xab, count: 32))
    try await client.unregisterPushDevice()
    await client.stop()
    let restored = FastCatSupport(configuration: configuration, store: store)
    await restored.connect()
    XCTAssertEqual(restored.conversationID, conversation)
    XCTAssertNil(restored.errorText)
    try await restored.logout()
    XCTAssertTrue(restored.conversationID.isEmpty)
  }
}
