#if canImport(UIKit)
  import SwiftUI

  @MainActor struct FastCatConsentPanel: View {
    @ObservedObject var support: FastCatSupport
    @State private var managing = false
    @State private var pendingHeight: CGFloat = 136
    @State private var detailsScope = "query"
    @State private var showingDetails = false
    private let scopes = ["query", "operation"]
    var body: some View {
      VStack(spacing: 0) {
        if scopes.contains(where: support.activeConsent) {
          HStack(spacing: 6) {
            Image(systemName: "checkmark.shield")
            Text(
              support.text(
                support.activeConsent("query") ? "查询已授权" : "查询未授权",
                support.activeConsent("query") ? "Queries allowed" : "Queries off") + " · "
                + support.text(
                  support.activeConsent("operation") ? "操作已授权" : "操作未授权",
                  support.activeConsent("operation") ? "Repairs allowed" : "Repairs off")
            )
            .font(.caption).lineLimit(2)
            Spacer(minLength: 0)
            Button(support.text("管理", "Manage")) { managing = true }.frame(minHeight: 36)
          }.padding(.horizontal, 12)
        }
        if scopes.contains(where: support.needsConsent) {
          ScrollView {
            VStack(alignment: .leading, spacing: 12) {
              ForEach(scopes.filter(support.needsConsent), id: \.self) { scope in
                VStack(alignment: .leading, spacing: 4) {
                  Text(
                    scope == "query"
                      ? support.text("允许查询设备信息？", "Allow device information access?")
                      : support.text("允许协助修复？", "Allow troubleshooting repairs?")
                  ).font(.subheadline.weight(.semibold))
                  Text(
                    scope == "query"
                      ? support.text(
                        "设备、连接状态及脱敏日志，30分钟有效。",
                        "Device, connection and redacted logs. Valid for 30 minutes.")
                      : support.text(
                        "可重连、重启及调整代理，可能短暂断网。30分钟有效。",
                        "May reconnect, restart or adjust proxy settings. Connectivity may pause. Valid for 30 minutes."
                      )
                  ).font(.caption)
                  ConsentActions {
                    Button(support.text("查看范围", "View scope")) {
                      detailsScope = scope
                      showingDetails = true
                    }
                    Button(support.text("暂不授权", "Not now")) {
                      Task { await support.setConsent(scope: scope, grant: false, decline: true) }
                    }
                    Button(
                      support.activeConsent(scope)
                        ? support.text("确认新增范围", "Allow expanded scope")
                        : scope == "query"
                          ? support.text("允许查询", "Allow queries")
                          : support.text("允许操作", "Allow repairs")
                    ) { Task { await support.setConsent(scope: scope, grant: true) } }.buttonStyle(
                      .borderedProminent)
                  }.font(.caption).disabled(support.consentBusy)
                }
              }
            }.padding(12)
              .background(
                GeometryReader { geometry in
                  Color.clear.preference(key: ConsentHeightKey.self, value: geometry.size.height)
                })
          }.frame(height: max(44, min(160, pendingHeight)))
            .onPreferenceChange(ConsentHeightKey.self) { pendingHeight = $0 }
        }
      }
      .sheet(isPresented: $managing) {
        NavigationView {
          ScrollView {
            VStack(alignment: .leading, spacing: 20) {
              ForEach(scopes, id: \.self) { scope in
                VStack(alignment: .leading, spacing: 8) {
                  Text(
                    scope == "query"
                      ? support.text("信息查询", "Information queries")
                      : support.text("协助修复", "Repair operations")
                  ).font(.headline)
                  if support.activeConsent(scope) {
                    Text(support.consentDescription(scope: scope, granted: true)).font(.subheadline)
                    let expires = support.assistanceState.object("consents").object(scope).integer(
                      "expires")
                    HStack {
                      Text(support.text("有效至", "Valid until"))
                      Text(Date(timeIntervalSince1970: Double(expires) / 1000), style: .time)
                    }.font(.caption)
                    Button(
                      scope == "query"
                        ? support.text("撤回查询授权", "Revoke query access")
                        : support.text("撤回操作授权", "Revoke repair access"), role: .destructive
                    ) { Task { await support.setConsent(scope: scope, grant: false) } }.disabled(
                      support.consentBusy)
                  } else {
                    Text(support.text("未授权", "Not authorized")).foregroundColor(.secondary)
                  }
                }
              }
              if let error = support.errorText { Text(error).foregroundColor(.red).font(.caption) }
            }.padding()
          }.navigationTitle(support.text("授权管理", "Manage permissions"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
              ToolbarItem(placement: .confirmationAction) {
                Button(support.text("关闭", "Close")) { managing = false }
              }
            }
        }.navigationViewStyle(.stack)
      }
      .sheet(isPresented: $showingDetails) {
        NavigationView {
          ScrollView {
            Text(support.consentDescription(scope: detailsScope)).frame(
              maxWidth: .infinity, alignment: .leading
            ).padding()
          }
          .navigationTitle(support.text("授权范围", "Permission scope")).navigationBarTitleDisplayMode(
            .inline
          )
          .toolbar {
            ToolbarItem(placement: .confirmationAction) {
              Button(support.text("关闭", "Close")) { showingDetails = false }
            }
          }
        }.navigationViewStyle(.stack)
      }
    }
  }

  /// Wrapping controls without requiring iOS 16 ViewThatFits.
  private struct ConsentActions<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View {
      LazyVGrid(
        columns: [GridItem(.adaptive(minimum: 90))], alignment: .leading, spacing: 6,
        content: content)
    }
  }

  private struct ConsentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 136
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
  }
  @MainActor struct FastCatAssistanceSummary: View {
    @ObservedObject var support: FastCatSupport
    var body: some View {
      let rows = support.assistanceProgress.rows
      let ended = rows.filter { FastCatAssistanceProgress.ended($0.text("status")) }.count
      let running = rows.filter { $0.text("status") == "running" }.count
      let waiting = rows.filter { $0.text("status") == "pending" }.count
      let attention = rows.filter { ["failed", "unknown"].contains($0.text("status")) }.count
      DisclosureGroup {
        ForEach(rows, id: \.progressKey) { row in
          FastCatAssistanceActivity(support: support, row: row)
        }
      } label: {
        VStack(alignment: .leading, spacing: 4) {
          HStack {
            if running > 0 {
              ProgressView().scaleEffect(0.7)
            } else {
              Image(systemName: "list.bullet.rectangle")
            }
            Text(
              support.text("诊断与修复", "Diagnostics and repairs") + " · "
                + support.text("已结束", "Finished") + " \(ended)/\(rows.count)")
          }
          Text(
            ([
              running > 0 ? support.text("处理中", "Running") + " \(running)" : nil,
              waiting > 0 ? support.text("等待处理", "Queued") + " \(waiting)" : nil,
              attention > 0 ? support.text("需关注", "Needs attention") + " \(attention)" : nil,
              support.text("展开查看各项结果", "Expand to view individual results"),
            ].compactMap { $0 }).joined(separator: " · ")
          ).foregroundColor(.secondary)
        }
      }.font(.caption).padding(10)
    }
  }
  @MainActor struct FastCatAssistanceActivity: View {
    @ObservedObject var support: FastCatSupport
    let row: FastCatObject
    private var label: String {
      let labels = [
        "basic": support.text("基础信息", "App information"),
        "status": support.text("状态诊断", "Status diagnostics"),
        "network": support.text("网络诊断", "Network diagnostics"),
        "logs": support.text("诊断日志", "Diagnostic logs"),
        "routes": support.text("线路对比", "Route comparison"),
        "reconnect": support.text("重新连接", "Reconnect"),
        "restart_core": support.text("重启内核", "Restart core"),
        "reapply_proxy": support.text("重新应用代理", "Reapply proxy"),
        "restore_settings": support.text("恢复原设置", "Restore settings"),
        "switch_route": support.text("线路切换验证", "Route test"),
      ]
      return labels[row.text("operation").isEmpty ? row.text("capability") : row.text("operation")]
        ?? support.text("协助任务", "Assistance")
    }
    private var status: String {
      let labels = [
        "pending": support.text("等待处理", "Queued"), "running": support.text("处理中…", "In progress…"),
        "unknown": support.text("结果待确认，请勿重复操作", "Outcome pending. Do not repeat."),
        "succeeded": support.text("已完成", "Completed"), "failed": support.text("未完成", "Failed"),
        "rolled_back": support.text("已恢复设置", "Settings restored"),
        "not_started": support.text("未执行", "Not started"),
        "expired": support.text("已过期", "Expired"), "revoked": support.text("已撤回", "Revoked"),
        "declined": support.text("已拒绝", "Declined"),
      ]
      return labels[row.text("status")] ?? support.text("状态待确认", "Status unconfirmed")
    }
    var body: some View {
      DisclosureGroup {
        VStack(alignment: .leading, spacing: 6) {
          if !row.text("reason").isEmpty { Text(row.text("reason")) }
          if !row.text("target_route_label").isEmpty {
            Text(support.text("目标线路：", "Target: ") + row.text("target_route_label"))
          }
          let result = row.object("result")
          let report = row.object("report")
          if !result.text("summary").isEmpty { Text(result.text("summary")) }
          if !report.text("summary").isEmpty { Text(report.text("summary")) }
          if !row.text("error").isEmpty {
            Text(
              support.text(
                "任务未完成，请联系客户服务核对详情。", "Task did not complete. Contact support for details.")
            ).foregroundColor(.red)
          }
          if !result.isEmpty {
            Text(
              support.text("复查：", "Verification: ")
                + (result["verified"] == .bool(true)
                  ? support.text("通过", "Passed") : support.text("未通过或待确认", "Not confirmed")))
            if row.text("operation") == "switch_route" {
              Text(
                support.text("原线路：", "Original route: ")
                  + (result["originalRouteRestored"] == .bool(true)
                    ? support.text("已恢复", "Restored") : support.text("待确认", "Unconfirmed")))
            }
          }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, 6)
      } label: {
        HStack(spacing: 6) {
          if row.text("status") == "running" {
            ProgressView().scaleEffect(0.7)
          } else {
            Image(
              systemName: row.text("status") == "succeeded" ? "checkmark.circle" : "info.circle")
          }
          Text(label + " · " + status)
        }
      }.font(.caption).padding(10)
    }
  }
  extension Dictionary where Key == String, Value == FastCatJSON {
    fileprivate var progressKey: String { text("progressKey") }
  }
#endif
