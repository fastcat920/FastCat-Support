import Foundation

public enum FastCatJSON: Codable, Sendable, Equatable {
  case string(String)
  case number(Double)
  case bool(Bool)
  case object([String: FastCatJSON])
  case array([FastCatJSON])
  case null
  public init(from decoder: Decoder) throws {
    let c = try decoder.singleValueContainer()
    if c.decodeNil() {
      self = .null
    } else if let v = try? c.decode(Bool.self) {
      self = .bool(v)
    } else if let v = try? c.decode(Double.self) {
      self = .number(v)
    } else if let v = try? c.decode(String.self) {
      self = .string(v)
    } else if let v = try? c.decode([String: Self].self) {
      self = .object(v)
    } else {
      self = .array(try c.decode([Self].self))
    }
  }
  public func encode(to encoder: Encoder) throws {
    var c = encoder.singleValueContainer()
    switch self {
    case .string(let v): try c.encode(v)
    case .number(let v): try c.encode(v)
    case .bool(let v): try c.encode(v)
    case .object(let v): try c.encode(v)
    case .array(let v): try c.encode(v)
    case .null: try c.encodeNil()
    }
  }
  public var string: String? {
    if case .string(let v) = self { return v }
    return nil
  }
  public var number: Double? {
    if case .number(let v) = self { return v }
    return nil
  }
  public var object: [String: Self] {
    if case .object(let v) = self { return v }
    return [:]
  }
  public var array: [Self] {
    if case .array(let v) = self { return v }
    return []
  }
}
public typealias FastCatObject = [String: FastCatJSON]
extension Dictionary where Key == String, Value == FastCatJSON {
  func text(_ key: String) -> String { self[key]?.string ?? "" }
  func integer(_ key: String) -> Int {
    guard let value = self[key]?.number, value.isFinite, value >= Double(Int.min),
      value < Double(Int.max)
    else { return 0 }
    return Int(value)
  }
  func rows(_ key: String) -> [FastCatObject] { self[key]?.array.map(\.object) ?? [] }
  func object(_ key: String) -> FastCatObject { self[key]?.object ?? [:] }
}
public struct FastCatUser: Sendable {
  public let id: String, email: String?
  public var profile: FastCatObject
  public init(id: String, email: String? = nil, profile: FastCatObject = [:]) {
    self.id = id
    self.email = email
    self.profile = profile
  }
}
public struct FastCatIdentityProof: Sendable {
  public let deviceID: String, token: String
  public init(deviceID: String, token: String) {
    self.deviceID = deviceID
    self.token = token
  }
}
public enum FastCatAPNsEnvironment: String, Sendable { case sandbox, production }
public struct FastCatConfiguration: Sendable {
  public let baseURL: URL, appKey: String, user: FastCatUser
  public var apnsEnvironment: FastCatAPNsEnvironment
  public init(
    baseURL: URL, appKey: String, user: FastCatUser,
    apnsEnvironment: FastCatAPNsEnvironment = .production
  ) {
    self.baseURL = baseURL
    self.appKey = appKey
    self.user = user
    self.apnsEnvironment = apnsEnvironment
  }
}
public struct FastCatMessage: Identifiable, Equatable, Sendable {
  public let raw: FastCatObject
  public var id: String { raw.text("id") }
  public var body: String { raw.text("body") }
  public var sequence: Int { raw.integer("seq") }
  public var own: Bool { raw.text("role") == "visitor" }
  public var attachment: FastCatObject { raw.object("attachment") }
  public var date: Date? { Self.parseDate(raw.text("created")) }
  public init(raw: FastCatObject) { self.raw = raw }
  public static func parseDate(_ text: String) -> Date? {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return f.date(from: text) ?? ISO8601DateFormatter().date(from: text)
  }
  public func sameLocalDay(as other: Self, calendar: Calendar = .current) -> Bool {
    guard let date, let next = other.date else { return false }
    return calendar.isDate(date, inSameDayAs: next)
  }
}
public struct FastCatAttachment: Sendable {
  public let data: Data, filename: String
  public init(data: Data, filename: String) {
    self.data = data
    self.filename = filename
  }
}
public struct FastCatPendingMessage: Identifiable {
  public enum Status { case sending, sent, failed }
  public let id: String, text: String
  public let attachment: FastCatAttachment?
  public var status: Status = .sending
  public var serverID: String?
}
public enum FastCatError: Error {
  case invalidConfiguration
  case response(Int)
  case invalidResponse, attachmentTooLarge, authorizationExpired
  case secureStorage(Int32)
  case recoveryRequired
}
