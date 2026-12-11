import Foundation

@MainActor public struct FastCatAssistanceRequest {
  public let id: String, capability: String, expiresAt: Date
  public let details: FastCatObject
  public var executionKey: String? { details["executionKey"]?.string }
  let valid: () -> Bool
  /// Call before every collection step / before starting a modification.
  /// Once repair execution has started, the host must finish local verification
  /// and rollback even if this authorization is subsequently withdrawn.
  public func checkAuthorization() throws {
    guard Date() < expiresAt, valid() else { throw FastCatError.authorizationExpired }
  }
}
@MainActor public struct FastCatRepairHandler {
  public let execute: (FastCatAssistanceRequest) async throws -> FastCatObject
  /// Read the host's durable execution ledger. This callback MUST NOT execute.
  public let recover: (FastCatAssistanceRequest) async throws -> FastCatObject?
  public let supportsRollback: Bool
  public init(
    supportsRollback: Bool = false,
    execute: @escaping (FastCatAssistanceRequest) async throws -> FastCatObject,
    recover: @escaping (FastCatAssistanceRequest) async throws -> FastCatObject?
  ) {
    self.execute = execute
    self.recover = recover
    self.supportsRollback = supportsRollback
  }
}
@MainActor extension FastCatSupport {
  func assistance(action: String? = nil, body: FastCatObject = [:]) async throws -> FastCatObject {
    guard let action else { return try await api("/assistance", query: ["id": conversationID]) }
    let response = try await api(
      "/assistance", method: "POST",
      body: body.merging(["id": .string(conversationID), "action": .string(action)]) { _, n in n })
    return assistanceState.merging(response) { _, n in n }
  }
  func registerAssistance() async throws {
    let supported = Set(["basic", "status", "network", "logs", "routes"])
    let operations = Set([
      "reconnect", "restart_core", "reapply_proxy", "restore_settings", "switch_route",
    ])
    let routes = try await routeOptions?() ?? []
    guard routes.count <= 3 else { throw FastCatError.invalidConfiguration }
    let repairs = repairHandlers.filter { key, value in
      operations.contains(key)
        && (!["reapply_proxy", "restore_settings", "switch_route"].contains(key)
          || value.supportsRollback)
        && (key != "switch_route" || !routes.isEmpty)
    }.keys
    assistanceState = try await assistance(
      action: "register",
      body: [
        "deviceId": .string(try deviceID()), "consentSessionId": .string(consentSessionID),
        "consentProtocol": .number(1), "repairProtocol": .number(3),
        "capabilities": .array(
          diagnosticHandlers.keys.filter { supported.contains($0) }.sorted().map(FastCatJSON.string)
        ), "repairCapabilities": .array(repairs.sorted().map(FastCatJSON.string)),
        "routeOptions": .array(routes.map(FastCatJSON.object)),
      ])
  }
  public func setConsent(scope: String, grant: Bool, decline: Bool = false) async {
    guard ["query", "operation"].contains(scope), !consentBusy else { return }
    consentBusy = true
    defer { consentBusy = false }
    do {
      if !grant {
        assistanceState["consents"] = .object(
          assistanceState.object("consents").merging([scope: .null]) { _, n in n })
      }
      assistanceState = try await assistance(
        action: grant ? "scope_grant" : decline ? "scope_decline" : "scope_revoke",
        body: [
          "scope": .string(scope), "deviceId": .string(try deviceID()),
          "consentSessionId": .string(consentSessionID),
        ])
      scheduleAssistance()
    } catch { show(error) }
  }
  func uploadDiagnosticResults() async throws {
    for (id, value) in diagnosticResults {
      guard authorized(value.grant, scope: "query", row: value.row) else {
        diagnosticResults.removeValue(forKey: id)
        continue
      }
      assistanceState = try await assistance(
        action: "result",
        body: [
          "deviceId": .string(try deviceID()), "requestId": .string(id),
          "report": .object(value.report),
        ])
      diagnosticResults.removeValue(forKey: id)
    }
  }
  public func consentDescription(scope: String, granted: Bool = false) -> String {
    let device = assistanceState.object("device")
    let grant = assistanceState.object("consents").object(scope)
    let capabilities =
      (granted
      ? grant["capabilities"] : device[scope == "query" ? "capabilities" : "repairCapabilities"])?
      .array.compactMap(\.string) ?? []
    let labels = [
      "basic": text("客户端及系统版本", "App and OS versions"),
      "status": text("连接及内核状态", "Connection and kernel status"),
      "network": text("网络检测", "Network checks"), "logs": text("脱敏日志", "Redacted logs"),
      "routes": text("线路检测", "Route checks"), "reconnect": text("重新连接", "Reconnect"),
      "restart_core": text("重启内核", "Restart core"),
      "reapply_proxy": text("重新应用代理", "Reapply proxy"),
      "restore_settings": text("恢复原设置", "Restore settings"),
      "switch_route": text("临时切换线路验证后恢复", "Temporarily test another route and restore"),
    ]
    var list = capabilities.compactMap { labels[$0] }.joined(separator: "、")
    if scope == "operation", capabilities.contains("switch_route") {
      list +=
        "\n" + text("可验证线路：", "Available routes: ")
        + (granted ? grant.rows("routes") : device.rows("routeOptions")).map { $0.text("label") }
        .joined(separator: "、")
    }
    return
      (scope == "operation"
      ? text(
        "允许本次协助在 30 分钟内执行以下操作，可能短暂断网。可随时撤回。",
        "Allow these repair actions for 30 minutes. Connectivity may briefly stop. Revoke anytime.")
      : text(
        "允许本次会话的 AI 及人工客服查询以下信息，30 分钟有效。不包含修改设置，可随时撤回。",
        "Allow AI and human support to collect this information for 30 minutes. No setting changes. Revoke anytime."
      )) + "\n\n" + list
  }
  func activeConsent(_ scope: String) -> Bool {
    assistanceState.object("consents").object(scope).integer("expires")
      > Int(Date().timeIntervalSince1970 * 1000)
  }
  func needsConsent(_ scope: String) -> Bool {
    let grant = assistanceState.object("consents").object(scope)
    return assistanceState.rows(scope == "query" ? "requests" : "repairs").contains {
      $0.text("status") == "pending"
        && $0.integer("expires") > Int(Date().timeIntervalSince1970 * 1000)
        && !authorized(grant, scope: scope, row: $0)
    }
  }
  func authorized(_ grant: FastCatObject, scope: String, row: FastCatObject) -> Bool {
    guard visible, row.integer("expires") > Int(Date().timeIntervalSince1970 * 1000),
      grant.integer("expires") > Int(Date().timeIntervalSince1970 * 1000),
      grant.text("id") == assistanceState.object("consents").object(scope).text("id")
    else { return false }
    let capability = row.text(scope == "query" ? "capability" : "operation")
    guard grant["capabilities"]?.array.contains(.string(capability)) == true else { return false }
    return capability != "switch_route"
      || grant.rows("routes").contains {
        $0.text("id") == row.text("target_route_id")
          && $0.text("label") == row.text("target_route_label")
      }
  }
  func context(_ row: FastCatObject, grant: FastCatObject, scope: String)
    -> FastCatAssistanceRequest
  {
    FastCatAssistanceRequest(
      id: row.text("id"), capability: row.text(scope == "query" ? "capability" : "operation"),
      expiresAt: Date(
        timeIntervalSince1970: Double(min(row.integer("expires"), grant.integer("expires"))) / 1000),
      details: row,
      valid: { [weak self] in self?.authorized(grant, scope: scope, row: row) == true })
  }
  func processAssistance() async throws {
    guard visible, !processingAssistance else { return }
    processingAssistance = true
    defer { processingAssistance = false }
    try await uploadDiagnosticResults()
    let device = try deviceID()
    let ledgerKey = "repair-ledger:" + conversationID
    var ledger = try restore(ledgerKey)
    // Result uploads can be retried, operation execution cannot.
    for (id, value) in ledger {
      var record = value.object
      if record["result"] != nil, record["uploaded"] != .bool(true) {
        _ = try await assistance(
          action: "repair_result",
          body: [
            "deviceId": .string(device), "requestId": .string(id),
            "executionKey": record["executionKey"] ?? .null, "result": record["result"] ?? .null,
          ])
        record["uploaded"] = .bool(true)
        ledger[id] = .object(record)
        try persist(ledger, key: ledgerKey)
      }
    }
    for scope in ["query", "operation"] {
      let grant = assistanceState.object("consents").object(scope)
      for row in assistanceState.rows(scope == "query" ? "requests" : "repairs") {
        let id = row.text("id")
        let status = row.text("status")
        if scope == "operation", var record = ledger[id]?.object, record["result"] == nil,
          ["running", "unknown"].contains(status),
          let handler = repairHandlers[row.text("operation")]
        {
          // The SDK cannot prove whether a prior callback finished after
          // process death. Recovery is read-only; never dispatch again.
          var recoveryRow = row
          recoveryRow["executionKey"] = record["executionKey"]
          let request = context(recoveryRow, grant: grant, scope: scope)
          if let result = try await handler.recover(request) {
            record["result"] = .object(result)
            ledger[id] = .object(record)
            try persist(ledger, key: ledgerKey)
          }
          continue
        }
        guard status == "pending", authorized(grant, scope: scope, row: row) else { continue }
        if scope == "query" {
          guard let handler = diagnosticHandlers[row.text("capability")] else { continue }
          let accepted = try await assistance(
            action: "accept",
            body: [
              "deviceId": .string(device), "requestId": .string(id),
              "grantId": grant["id"] ?? .null,
            ])
          guard let current = accepted.rows("requests").first(where: { $0.text("id") == id }),
            current.text("status") == "running"
          else { continue }
          let request = context(current, grant: grant, scope: scope)
          let report: FastCatObject
          do {
            try request.checkAuthorization()
            report = try await handler(request)
            try request.checkAuthorization()
          } catch {
            // No raw host error / secret is put into a chat or report.
            if authorized(grant, scope: scope, row: current) {
              assistanceState = try await assistance(
                action: "result",
                body: [
                  "deviceId": .string(device), "requestId": .string(id),
                  "error": .string(
                    text("诊断未完成，请重新请求", "Diagnostics did not complete. Please request again.")),
                ])
            }
            continue
          }
          // Retain only in memory, only while the grant remains valid.
          diagnosticResults[id] = (current, grant, report)
          try await uploadDiagnosticResults()
        } else {
          guard ledger[id] == nil, let handler = repairHandlers[row.text("operation")] else {
            continue
          }
          let executionKey = UUID().uuidString + UUID().uuidString
          var record: FastCatObject = [
            "executionKey": .string(executionKey), "request": .object(row),
            "phase": .string("prepared"),
          ]
          ledger[id] = .object(record)
          try persist(ledger, key: ledgerKey)
          let accepted = try await assistance(
            action: "repair_accept",
            body: [
              "deviceId": .string(device), "requestId": .string(id),
              "executionKey": .string(executionKey), "grantId": grant["id"] ?? .null,
            ])
          guard let current = accepted.rows("repairs").first(where: { $0.text("id") == id }),
            current.text("status") == "running"
          else { continue }
          record["phase"] = .string("executing")
          ledger[id] = .object(record)
          try persist(ledger, key: ledgerKey)
          var executionRow = current
          executionRow["executionKey"] = .string(executionKey)
          let request = context(executionRow, grant: grant, scope: scope)
          // A thrown repair error is an uncertain result. Keep the intent
          // for read-only recovery instead of inventing a failure/retrying.
          try request.checkAuthorization()
          let result = try await handler.execute(request)
          record["result"] = .object(result)
          ledger[id] = .object(record)
          try persist(ledger, key: ledgerKey)
          assistanceState = try await assistance(
            action: "repair_result",
            body: [
              "deviceId": .string(device), "requestId": .string(id),
              "executionKey": .string(executionKey), "result": .object(result),
            ])
          record["uploaded"] = .bool(true)
          ledger[id] = .object(record)
          try persist(ledger, key: ledgerKey)
        }
      }
    }
  }
}
