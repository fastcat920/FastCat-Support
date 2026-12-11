import Foundation

/// Display-only aggregation. Request IDs and authorization scopes remain separate.
public struct FastCatAssistanceProgress {
  private var items: [String: FastCatObject] = [:]
  public private(set) var created: Int?
  public init() {}
  public var rows: [FastCatObject] {
    items.values.sorted {
      let a = $0.integer("created")
      let b = $1.integer("created")
      return a == b ? $0.text("progressKey") < $1.text("progressKey") : a < b
    }
  }
  public static func ended(_ status: String) -> Bool {
    ["succeeded", "failed", "rolled_back", "not_started", "expired", "revoked", "declined"]
      .contains(status)
  }
  mutating func merge(_ state: FastCatObject) {
    for kind in ["requests", "repairs"] {
      for var row in state.rows(kind) {
        guard !row.text("id").isEmpty else { continue }
        let key = kind + ":" + row.text("id")
        row["progressKey"] = .string(key)
        if created == nil {
          created =
            (state.rows("requests") + state.rows("repairs")).map { $0.integer("created") }.filter {
              $0 > 0
            }.min() ?? Int(Date().timeIntervalSince1970 * 1000)
        }
        items[key] = row
      }
    }
  }
}
