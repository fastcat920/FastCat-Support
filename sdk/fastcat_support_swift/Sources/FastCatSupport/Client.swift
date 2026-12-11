import Combine
import CryptoKit
import Foundation

#if canImport(AudioToolbox)
  import AudioToolbox
#endif

@MainActor public final class FastCatSupport: ObservableObject {
  public let configuration: FastCatConfiguration
  public var identityProvider: (() async throws -> FastCatIdentityProof)?
  public var onUnreadCount: ((Int) -> Void)?
  public var onIncomingMessage: ((FastCatMessage) -> Void)?
  public var onOpenRequested: (() -> Void)?
  public var diagnosticHandlers:
    [String: (FastCatAssistanceRequest) async throws -> FastCatObject] = [:]
  public var repairHandlers: [String: FastCatRepairHandler] = [:]
  public var routeOptions: (() async throws -> [FastCatObject])?
  @Published public internal(set) var messages: [FastCatMessage] = []
  @Published public internal(set) var pending: [FastCatPendingMessage] = []
  @Published public internal(set) var appearance: FastCatObject = [:]
  @Published public internal(set) var automation: FastCatObject = [:]
  @Published public internal(set) var consentBusy = false
  @Published public internal(set) var assistanceProgress = FastCatAssistanceProgress()
  @Published public internal(set) var assistanceState: FastCatObject = [:] {
    didSet { assistanceProgress.merge(assistanceState) }
  }
  @Published public internal(set) var unreadCount = 0
  @Published public internal(set) var errorText: String?
  @Published public internal(set) var connected = false
  @Published public internal(set) var loaded = false
  @Published public internal(set) var scrollGeneration = 0
  @Published public internal(set) var hasOlderMessages = false
  @Published public var soundEnabled = true
  public var hostLanguage = Locale.current.languageCode ?? "en"
  public var english: Bool {
    let language = appearance.text("language")
    return (language == "auto" || language.isEmpty ? hostLanguage : language).hasPrefix("en")
  }
  public func text(_ zh: String, _ en: String) -> String { english ? en : zh }
  public internal(set) var session: FastCatObject = [:]
  public var conversationID: String { session.text("id") }
  let store: FastCatSessionStore
  let namespace: String
  let http: URLSession
  let redirects: FastCatRedirectPolicy
  var visible = false, readCursor = 0, peerRead = 0, peerDelivered = 0
  var lastSequence = 0, baseline = false, refreshing = false
  var refreshRequested = false, acknowledgedDelivered = 0
  var streamTask: Task<Void, Never>?, heartbeatTask: Task<Void, Never>?
  var consentSessionID =
    UUID().uuidString.replacingOccurrences(of: "-", with: "")
    + UUID().uuidString.replacingOccurrences(of: "-", with: "")
  var connecting = false
  var epoch = 0
  var inFlight = Set<String>()
  var apnsToken: Data?
  var assistanceTask: Task<Void, Never>?
  var diagnosticResults:
    [String: (row: FastCatObject, grant: FastCatObject, report: FastCatObject)] = [:]
  var processingAssistance = false
  var seenNotifications = Set<String>()
  var attachmentCache = NSCache<NSString, NSData>()
  public init(
    configuration: FastCatConfiguration, store: FastCatSessionStore = FastCatKeychainStore(),
    session: URLSession = URLSession(configuration: .ephemeral)
  ) {
    self.configuration = configuration
    self.store = store
    self.http = session
    self.redirects = FastCatRedirectPolicy(origin: configuration.baseURL)
    self.namespace =
      "fastcat-swift:"
      + SHA256.hash(
        data: Data(
          (configuration.baseURL.absoluteString + "|" + configuration.appKey + "|"
            + configuration.user.id).utf8)
      ).map { String(format: "%02x", $0) }.joined()
    attachmentCache.totalCostLimit = 32 * 1024 * 1024
  }
  deinit {
    streamTask?.cancel()
    heartbeatTask?.cancel()
  }
  func url(_ path: String, query: [String: String] = [:]) throws -> URL {
    let base = configuration.baseURL
    guard
      base.scheme == "https"
        || (base.scheme == "http" && ["localhost", "127.0.0.1", "::1"].contains(base.host ?? "")),
      base.user == nil, !configuration.user.id.isEmpty, !configuration.appKey.isEmpty
    else { throw FastCatError.invalidConfiguration }
    guard var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else {
      throw FastCatError.invalidConfiguration
    }
    components.path = "/api/widget" + path
    components.fragment = nil
    components.queryItems =
      (["appKey": configuration.appKey, "client": "sdk"].merging(query) { _, n in n }).sorted {
        $0.key < $1.key
      }.map { URLQueryItem(name: $0.key, value: $0.value) }
    guard let url = components.url else { throw FastCatError.invalidConfiguration }
    return url
  }
  func request(
    _ path: String, method: String = "GET", query: [String: String] = [:],
    body: FastCatObject? = nil
  ) throws -> URLRequest {
    var request = URLRequest(url: try url(path, query: query))
    request.httpMethod = method
    request.timeoutInterval = 30
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    if !session.text("token").isEmpty {
      request.setValue("Bearer " + session.text("token"), forHTTPHeaderField: "Authorization")
    }
    if let body { request.httpBody = try JSONEncoder().encode(body) }
    return request
  }
  func decode(_ data: Data, _ response: URLResponse) throws -> FastCatObject {
    guard let response = response as? HTTPURLResponse else { throw FastCatError.invalidResponse }
    guard (200..<300).contains(response.statusCode) else {
      throw FastCatError.response(response.statusCode)
    }
    return try JSONDecoder().decode(FastCatObject.self, from: data)
  }
  func api(
    _ path: String, method: String = "GET", query: [String: String] = [:],
    body: FastCatObject? = nil
  ) async throws -> FastCatObject {
    let req = try request(path, method: method, query: query, body: body)
    let identity = session.text("token")
    let generation = epoch
    let (data, response) = try await http.data(for: req, delegate: redirects)
    guard generation == epoch, identity == session.text("token"), !Task.isCancelled else {
      throw CancellationError()
    }
    return try decode(data, response)
  }
  func persist(_ value: FastCatObject, key: String) throws {
    try store.write(JSONEncoder().encode(value), key: namespace + ":" + key)
  }
  func restore(_ key: String) throws -> FastCatObject {
    guard let data = try store.read(namespace + ":" + key) else { return [:] }
    return try JSONDecoder().decode(FastCatObject.self, from: data)
  }
  public func connect(email: String? = nil) async {
    guard streamTask == nil, !connecting else { return }
    connecting = true
    let generation = epoch
    defer { connecting = false }
    do {
      errorText = nil
      appearance = try restore("appearance")
      let config = try await api("/config")
      appearance = config.object("widget")
      try persist(appearance, key: "appearance")
      if session.isEmpty { session = try restore("session") }
      if !session.isEmpty {
        do {
          _ = try await api("", query: ["id": conversationID, "limit": "1"])
        } catch FastCatError.response(let code) where code == 401 || code == 403 {
          session = [:]
          try store.remove(namespace + ":session")
        }
      }
      if session.isEmpty {
        let address = (email?.isEmpty == false ? email : configuration.user.email) ?? ""
        guard !address.isEmpty else {
          loaded = true
          return
        }
        var profile = configuration.user.profile
        profile["externalId"] = .string(configuration.user.id)
        var body: FastCatObject = ["email": .string(address), "profile": .object(profile)]
        if let proof = try await identityProvider?() {
          body["identityToken"] = .string(proof.token)
          body["deviceId"] = .string(proof.deviceID)
        }
        session = try await api("/start", method: "POST", body: body)
        try persist(session, key: "session")
      }
      try await updateProfile(configuration.user.profile)
      try await refresh()
      loaded = true
      if visible {
        try await registerAssistance()
        scheduleAssistance()
      }
      if let apnsToken { try await registerAPNsToken(apnsToken) }
      try await pushVisibility()
      guard generation == epoch, !Task.isCancelled else { return }
      if visible { scrollGeneration += 1 }
      streamTask = Task { [weak self] in await self?.listen() }
      heartbeatTask = Task { [weak self] in
        while !Task.isCancelled {
          try? await Task.sleep(nanoseconds: 25_000_000_000)
          guard !Task.isCancelled, let self else { return }
          do {
            try await self.pushVisibility()
            if self.visible {
              try await self.registerAssistance()
              self.scheduleAssistance()
            }
          } catch { self.show(error) }
        }
      }
    } catch {
      loaded = true
      show(error)
    }
  }
  public func refresh() async throws {
    guard !conversationID.isEmpty else { return }
    if refreshing {
      refreshRequested = true
      return
    }
    refreshing = true
    defer {
      refreshing = false
      if refreshRequested {
        refreshRequested = false
        Task { [weak self] in do { try await self?.refresh() } catch { self?.show(error) } }
      }
    }
    var cursor = lastSequence
    var page: FastCatObject = [:]
    var allRows: [FastCatObject] = []
    repeat {
      page = try await api(
        "", query: ["id": conversationID, "after": String(cursor), "limit": "200"])
      allRows += page.rows("messages")
      let next = page.integer("nextCursor")
      if page["hasMore"] != .bool(true) { break }
      guard next > cursor else { throw FastCatError.invalidResponse }
      cursor = next
      try Task.checkCancellation()
    } while true
    page["messages"] = .array(allRows.map(FastCatJSON.object))
    let rows = page.rows("messages").map(FastCatMessage.init)
    let known = Set(messages.map(\.id))
    let incoming = rows.filter {
      !known.contains($0.id) && !$0.own && !["system", "welcome"].contains($0.raw.text("source"))
    }
    var merged = Dictionary(messages.map { ($0.id, $0) }, uniquingKeysWith: { _, n in n })
    for row in rows { merged[row.id] = row }
    messages = merged.values.sorted { $0.sequence < $1.sequence }
    let previousDraft = automation
    automation = page.object("automation")
    let receipts = page.object("receipts")
    peerRead = receipts.integer("readSeq")
    peerDelivered = receipts.integer("deliveredSeq")
    readCursor = max(readCursor, receipts.integer("ownReadSeq"))
    lastSequence = messages.map(\.sequence).max() ?? lastSequence
    unreadCount = visible ? 0 : receipts.integer("unreadCount")
    onUnreadCount?(unreadCount)
    pending.removeAll { item in
      rows.contains { $0.id == item.serverID || $0.raw.text("client_id") == item.id }
    }
    if !baseline || !incoming.isEmpty
      || automation != previousDraft
        && (automation.text("draft") != previousDraft.text("draft")
          || automation["typing"] != previousDraft["typing"])
    {
      scrollGeneration += 1
    }
    if baseline {
      for message in incoming { onIncomingMessage?(message) }
      #if canImport(AudioToolbox)
        if visible && soundEnabled && !incoming.isEmpty { AudioServicesPlaySystemSound(1057) }
      #endif
    }
    baseline = true
    if lastSequence > acknowledgedDelivered || visible && lastSequence > readCursor {
      _ = try await api(
        "/receipts", method: "POST",
        body: [
          "id": .string(conversationID), "deliveredSeq": .number(Double(lastSequence)),
          "readSeq": .number(Double(visible ? lastSequence : readCursor)),
        ])
      acknowledgedDelivered = lastSequence
      if visible { readCursor = lastSequence }
    }
    hasOlderMessages = false
    assistanceState = try await assistance()
    scheduleAssistance()
  }
  func listen() async {
    var delay: UInt64 = 1
    while !Task.isCancelled {
      do {
        var req = try request("/events", query: ["id": conversationID])
        req.timeoutInterval = 90
        let (bytes, response) = try await http.bytes(for: req, delegate: redirects)
        guard let status = response as? HTTPURLResponse, status.statusCode == 200 else {
          throw FastCatError.invalidResponse
        }
        connected = true
        delay = 1
        for try await line in bytes.lines {
          try Task.checkCancellation()
          if line.hasPrefix("data:") { try await refresh() }
        }
      } catch {
        if Task.isCancelled { return }
        connected = false
      }
      if Task.isCancelled { return }
      do { try await refresh() } catch { show(error) }
      try? await Task.sleep(nanoseconds: delay * 1_000_000_000)
      delay = min(delay * 2, 30)
    }
  }
  public func send(_ text: String) async {
    await submit(text: text.trimmingCharacters(in: .whitespacesAndNewlines), attachment: nil)
  }
  public func send(_ attachment: FastCatAttachment) async {
    await submit(text: "", attachment: attachment)
  }
  func submit(text: String, attachment: FastCatAttachment?) async {
    guard !conversationID.isEmpty, !text.isEmpty || attachment != nil else { return }
    let item = FastCatPendingMessage(id: UUID().uuidString, text: text, attachment: attachment)
    pending.append(item)
    scrollGeneration += 1
    await retry(item.id)
  }
  public func retry(_ id: String) async {
    guard let index = pending.firstIndex(where: { $0.id == id }), pending[index].status != .sent,
      inFlight.insert(id).inserted
    else { return }
    defer { inFlight.remove(id) }
    let generation = epoch
    let identity = session.text("token")
    pending[index].status = .sending
    let item = pending[index]
    do {
      let result: FastCatObject
      if let file = item.attachment {
        guard !file.data.isEmpty, file.data.count <= 8 * 1024 * 1024 else {
          throw FastCatError.attachmentTooLarge
        }
        var req = try request("/attachments", method: "POST", query: ["id": conversationID])
        req.timeoutInterval = 60
        req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        req.setValue(
          file.filename.addingPercentEncoding(withAllowedCharacters: .alphanumerics),
          forHTTPHeaderField: "X-Filename")
        req.setValue(id, forHTTPHeaderField: "X-Client-Id")
        req.httpBody = file.data
        let (data, response) = try await http.data(for: req, delegate: redirects)
        guard generation == epoch, identity == session.text("token") else {
          throw CancellationError()
        }
        result = try decode(data, response)
      } else {
        result = try await api(
          "/messages", method: "POST",
          body: [
            "id": .string(conversationID), "body": .string(item.text), "clientId": .string(id),
          ])
      }
      if let i = pending.firstIndex(where: { $0.id == id }) {
        pending[i].status = .sent
        pending[i].serverID = result.text("id")
      }
      try await refresh()
      scrollGeneration += 1
    } catch {
      if let i = pending.firstIndex(where: { $0.id == id }), pending[i].serverID == nil {
        pending[i].status = .failed
      }
      show(error)
    }
  }
  public func attachment(_ id: String) async throws -> Data {
    if let cached = attachmentCache.object(forKey: id as NSString) { return cached as Data }
    let identity = session.text("token")
    let generation = epoch
    let req = try request("/attachments/" + id, query: ["id": conversationID])
    let (data, response) = try await http.data(for: req, delegate: redirects)
    guard generation == epoch, identity == session.text("token") else { throw CancellationError() }
    guard data.count <= 8 * 1024 * 1024, (response as? HTTPURLResponse)?.statusCode == 200 else {
      throw FastCatError.invalidResponse
    }
    attachmentCache.setObject(data as NSData, forKey: id as NSString, cost: data.count)
    return data
  }
  public func updateProfile(_ profile: FastCatObject) async throws {
    var value = profile
    value["externalId"] = .string(configuration.user.id)
    _ = try await api(
      "/profile", method: "POST", body: ["id": .string(conversationID), "profile": .object(value)])
  }
  public func unregisterPushDevice() async throws {
    guard !conversationID.isEmpty else {
      apnsToken = nil
      return
    }
    _ = try await api(
      "/push/device", method: "DELETE",
      body: ["id": .string(conversationID), "deviceId": .string(try deviceID())])
    apnsToken = nil
  }
  public func requestHuman() async {
    do {
      _ = try await api("/handoff", method: "POST", body: ["id": .string(conversationID)])
      try await refresh()
    } catch { show(error) }
  }
  public func reconnect() async {
    streamTask?.cancel()
    streamTask = nil
    heartbeatTask?.cancel()
    heartbeatTask = nil
    epoch += 1
    connected = false
    await connect()
  }
  public func setVisible(_ value: Bool) async {
    visible = value
    if value { scrollGeneration += 1 }
    do {
      try await pushVisibility()
      if value { try await refresh() }
    } catch { show(error) }
  }
  public func stop() async {
    visible = false
    diagnosticResults.removeAll()
    epoch += 1
    streamTask?.cancel()
    streamTask = nil
    heartbeatTask?.cancel()
    heartbeatTask = nil
    connected = false
    try? await pushVisibility()
    if !conversationID.isEmpty {
      _ = try? await assistance(
        action: "scope_end",
        body: ["deviceId": .string(try deviceID()), "consentSessionId": .string(consentSessionID)])
    }
    assistanceState = [:]
  }
  public func logout() async throws {
    if !conversationID.isEmpty {
      _ = try await api(
        "/session", method: "POST",
        body: ["id": .string(conversationID), "action": .string("revoke")])
    }
    await stop()
    apnsToken = nil
    try store.remove(namespace + ":session")
    session = [:]
    assistanceProgress = FastCatAssistanceProgress()
    messages = []
    pending = []
    attachmentCache.removeAllObjects()
    unreadCount = 0
    onUnreadCount?(0)
    baseline = false
    lastSequence = 0
    acknowledgedDelivered = 0
  }
  func scheduleAssistance() {
    guard visible, assistanceTask == nil else { return }
    assistanceTask = Task { [weak self] in
      guard let self else { return }
      defer { self.assistanceTask = nil }
      do { try await self.processAssistance() } catch { self.show(error) }
    }
  }
  func show(_ error: Error) {
    if error is CancellationError { return }
    if case FastCatError.response(let code) = error, code == 401 || code == 403 {
      errorText = text("会话或授权已失效，请重新连接", "Session expired. Please reconnect.")
    } else if case FastCatError.response(429) = error {
      errorText = text("请求过于频繁，请稍后重试", "Too many requests. Try again shortly.")
    } else if case FastCatError.attachmentTooLarge = error {
      errorText = text("请选择不超过 8 MB 的文件", "Choose a file up to 8 MB.")
    } else {
      errorText = text("操作未完成，请检查网络后重试", "Unable to complete. Check your connection and retry.")
    }
  }
  func deviceID() throws -> String {
    let current = try restore("installation")
    if !current.text("id").isEmpty { return current.text("id") }
    let id = UUID().uuidString
    try persist(["id": .string(id)], key: "installation")
    return id
  }
  public func registerAPNsToken(_ data: Data) async throws {
    apnsToken = data
    guard !conversationID.isEmpty else { return }
    let token = data.map { String(format: "%02x", $0) }.joined()
    guard !token.isEmpty else { return }
    _ = try await api(
      "/push/device", method: "PUT",
      body: [
        "id": .string(conversationID), "deviceId": .string(try deviceID()),
        "provider": .string("apns"), "token": .string(token),
        "environment": .string(configuration.apnsEnvironment.rawValue),
        "language": .string(english ? "en" : "zh"),
      ])
    try await pushVisibility()
  }
  func pushVisibility() async throws {
    guard !conversationID.isEmpty else { return }
    _ = try await api(
      "/push/device", method: "PATCH",
      body: [
        "id": .string(conversationID), "deviceId": .string(try deviceID()),
        "foreground": .bool(visible),
      ])
  }
  @discardableResult public func handleNotification(_ info: [AnyHashable: Any]) -> Bool {
    guard info["type"] as? String == "support.reply",
      info["conversationId"] as? String == conversationID, let id = info["messageId"] as? String,
      seenNotifications.insert(id).inserted
    else { return false }
    onOpenRequested?()
    return true
  }
}
