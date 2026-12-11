import XCTest

@testable import FastCatSupport

final class MemoryStore: FastCatSessionStore {
  var values: [String: Data] = [:]
  func read(_ key: String) throws -> Data? { values[key] }
  func write(_ data: Data, key: String) throws { values[key] = data }
  func remove(_ key: String) throws { values.removeValue(forKey: key) }
}
final class ProtocolTests: XCTestCase {
  func testAssistanceProgressMergesTasksWithoutDuplicateEntries() {
    var progress = FastCatAssistanceProgress()
    let first: FastCatObject = [
      "id": .string("a"), "created": .number(100), "status": .string("running"),
    ]
    let second: FastCatObject = [
      "id": .string("b"), "created": .number(200), "status": .string("pending"),
    ]
    progress.merge(["requests": .array([.object(first), .object(second)])])
    progress.merge(["requests": .array([.object(first), .object(second)])])
    XCTAssertEqual(progress.rows.count, 2)
    var complete = first
    complete["status"] = .string("succeeded")
    progress.merge(["requests": .array([.object(complete)])])
    XCTAssertEqual(progress.rows.count, 2)
    XCTAssertEqual(progress.rows.first?.text("status"), "succeeded")
    progress.merge(["repairs": .array([.object(first)])])
    XCTAssertEqual(progress.rows.count, 3)
    XCTAssertEqual(progress.created, 100)
    XCTAssertFalse(FastCatAssistanceProgress.ended("unknown"))
    XCTAssertTrue(FastCatAssistanceProgress.ended("failed"))
  }
  func testJSONRoundTrip() throws {
    let object: FastCatObject = [
      "string": .string("你好"), "bool": .bool(true), "number": .number(42), "null": .null,
      "array": .array([.object(["id": .string("x")])]),
    ]
    XCTAssertEqual(
      try JSONDecoder().decode(FastCatObject.self, from: JSONEncoder().encode(object)), object)
  }
  func testDatesUseSameLocalCalendar() {
    let first = FastCatMessage(raw: ["created": .string("2026-11-07T16:46:00.000Z")])
    let second = FastCatMessage(raw: ["created": .string("2026-11-08T01:00:00Z")])
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
    XCTAssertTrue(first.sameLocalDay(as: second, calendar: calendar))
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    XCTAssertFalse(first.sameLocalDay(as: second, calendar: calendar))
  }
  @MainActor func testAccountIsolationAndRequestCredentials() throws {
    let a = FastCatSupport(
      configuration: .init(
        baseURL: URL(string: "https://support.example.test")!, appKey: "public-key",
        user: .init(id: "a")), store: MemoryStore())
    let b = FastCatSupport(
      configuration: .init(
        baseURL: URL(string: "https://support.example.test")!, appKey: "public-key",
        user: .init(id: "b")), store: MemoryStore())
    XCTAssertNotEqual(a.namespace, b.namespace)
    a.session = ["id": .string("conversation"), "token": .string("private-token")]
    let req = try a.request("/messages", method: "POST", body: ["body": .string("hello")])
    XCTAssertEqual(req.value(forHTTPHeaderField: "Authorization"), "Bearer private-token")
    XCTAssertFalse(req.url!.absoluteString.contains("private-token"))
    XCTAssertTrue(req.url!.absoluteString.contains("client=sdk"))
  }
  @MainActor func testRejectInsecureURLAndExpiredPermission() throws {
    let client = FastCatSupport(
      configuration: .init(
        baseURL: URL(string: "http://remote.example.test")!, appKey: "key", user: .init(id: "user")),
      store: MemoryStore())
    XCTAssertThrowsError(try client.url("/config"))
    let request = FastCatAssistanceRequest(
      id: "id", capability: "basic", expiresAt: Date.distantPast, details: [:], valid: { true })
    XCTAssertThrowsError(try request.checkAuthorization())
  }
}
