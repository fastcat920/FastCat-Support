import FastCatSupport
import SwiftUI

/// Create one SDK object per signed-in account. Keep it alive outside the sheet.
@MainActor struct SupportScreen: View {
  @StateObject private var support: FastCatSupport
  init(userID: String, email: String, appVersion: String) {
    let client = FastCatSupport(
      configuration: .init(
        baseURL: URL(string: "https://support.example.com")!,
        appKey: "REPLACE_WITH_SHARED_WEB_AND_SDK_KEY",
        user: .init(
          id: userID, email: email,
          profile: [
            "platform": .string("ios"),
            "os": .string(UIDevice.current.systemVersion),
            "appVersion": .string(appVersion),
            "language": .string(Locale.current.identifier),
          ]),
        apnsEnvironment: .production  // Xcode development builds: .sandbox
      ))
    client.diagnosticHandlers["basic"] = { request in
      try request.checkAuthorization()
      return [
        "platform": .string("ios"), "appVersion": .string(appVersion),
        "osVersion": .string(UIDevice.current.systemVersion),
        "summary": .string("Client version report"),
      ]
    }
    // Set identityProvider to obtain a short-lived identity JWT from YOUR
    // authenticated backend. Never put VISITOR_IDENTITY_SECRET in the app.
    // Register repairHandlers only after implementing durable execution and
    // local verification / rollback in your host. See README.md.
    _support = StateObject(wrappedValue: client)
  }
  var body: some View { FastCatChatView(support: support) }
}
