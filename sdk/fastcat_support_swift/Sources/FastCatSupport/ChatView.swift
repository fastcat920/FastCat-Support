#if canImport(UIKit)
  import SwiftUI
  import UIKit
  import UniformTypeIdentifiers
  import AudioToolbox

  @MainActor public struct FastCatChatView: View {
    @ObservedObject private var support: FastCatSupport
    @Environment(\.colorScheme) private var hostScheme
    @Environment(\.locale) private var locale
    @Environment(\.scenePhase) private var scenePhase
    @State private var input = ""
    @State private var email = ""
    @State private var emoji = false
    @State private var files = false
    @State private var photos = false
    @State private var focused = false
    @State private var composerHeight: CGFloat = 32
    @State private var selection = NSRange(location: 0, length: 0)
    @State private var consentScope = "query"
    @State private var showConsent = false
    @State private var picture: UIImage?
    @State private var shareURL: URL?
    public init(support: FastCatSupport) { self.support = support }
    private var dark: Bool {
      support.appearance.text("theme") == "dark"
        || support.appearance.text("theme") != "light" && hostScheme == .dark
    }
    private var primary: Color {
      Color(hex: support.appearance.text(dark ? "themeColorDark" : "themeColorLight")) ?? Color(
        hex: support.appearance.text("themeColor")) ?? Color(hex: "#5b4ee8")!
    }
    private var surface: Color { dark ? Color(hex: "#191a20")! : .white }
    private var background: Color { Color(hex: dark ? "#111216" : "#f8f9fc")! }
    private var line: Color { Color(hex: dark ? "#2b2d37" : "#e9ecf2")! }
    private var onPrimary: Color { UIColor(primary).lightText ? .white : .black }
    private var canSend: Bool { !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private let emojis = [
      "😀", "😊", "😂", "🥰", "😉", "🤔", "😅", "🥲", "😎", "🙏", "👍", "👏", "🙌", "🤝", "❤️", "💛", "💚", "💙", "🎉",
      "🎁", "✨", "🌟", "✅", "💬",
    ]
    public var body: some View {
      content
        .background(background).preferredColorScheme(
          support.appearance.text("theme") == "auto" || support.appearance.text("theme").isEmpty
            ? nil : dark ? .dark : .light
        )
        .task {
          support.hostLanguage = locale.languageCode ?? "en"
          await support.setVisible(true)
          await support.connect()
          if email.isEmpty { email = support.configuration.user.email ?? "" }
          focused = false
        }
        .onDisappear {
          Task {
            await support.setVisible(false)
            await support.stop()
          }
        }
        .onChange(of: scenePhase) { phase in
          Task {
            await support.setVisible(phase == .active)
            if phase == .active { await support.connect() }
          }
        }
        .onChange(of: locale.identifier) { _ in
          support.hostLanguage = locale.languageCode ?? "en"
        }
        .sheet(isPresented: $photos) {
          FastCatPhotoPicker { result in
            photos = false
            Task {
              do {
                if let data = try result.get() {
                  guard let image = UIImage(data: data),
                    let jpeg = image.jpegData(compressionQuality: 0.85)
                  else { throw FastCatError.invalidResponse }
                  await support.send(.init(data: jpeg, filename: "photo.jpg"))
                  focused = false
                }
              } catch { support.show(error) }
            }
          }
        }
        .fileImporter(isPresented: $files, allowedContentTypes: [.item]) { result in
          Task {
            do {
              let url = try result.get()
              let access = url.startAccessingSecurityScopedResource()
              defer { if access { url.stopAccessingSecurityScopedResource() } }
              let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
              guard size <= 8 * 1024 * 1024 else { throw FastCatError.attachmentTooLarge }
              let data = try await Task.detached { try Data(contentsOf: url) }.value
              await support.send(.init(data: data, filename: url.lastPathComponent))
              focused = false
            } catch { support.show(error) }
          }
        }
        .fullScreenCover(
          isPresented: Binding(get: { picture != nil }, set: { if !$0 { picture = nil } })
        ) { if let picture { ImageViewer(image: picture) } }
        .sheet(
          isPresented: Binding(
            get: { shareURL != nil },
            set: {
              if !$0 {
                if let url = shareURL { try? FileManager.default.removeItem(at: url) }
                shareURL = nil
              }
            })
        ) { if let shareURL { ShareFile(url: shareURL) } }
        .alert(support.text("客服协助授权", "Support assistance"), isPresented: $showConsent) {
          Button(support.text("同意", "Allow")) {
            let scope = consentScope
            Task { await support.setConsent(scope: scope, grant: true) }
          }
          Button(support.text("不同意", "Decline"), role: .cancel) {
            let scope = consentScope
            Task { await support.setConsent(scope: scope, grant: false, decline: true) }
          }
        } message: {
          Text(support.consentDescription(scope: consentScope))
        }
        .environment(
          \.openURL,
          OpenURLAction { url in
            ["https", "http"].contains(url.scheme?.lowercased() ?? "") ? .systemAction : .discarded
          })
    }
    @ViewBuilder private var content: some View {
      if !support.loaded {
        VStack {
          Spacer()
          ProgressView()
          Spacer()
        }
      } else if support.conversationID.isEmpty {
        VStack(spacing: 16) {
          Spacer()
          Text(support.text("开始咨询", "Start chat")).font(.headline)
          TextField(support.text("邮箱", "Email"), text: $email).textInputAutocapitalization(.never)
            .keyboardType(.emailAddress).textFieldStyle(.roundedBorder)
          if let error = support.errorText { Text(error).font(.footnote).foregroundColor(.red) }
          Button(support.text("开始", "Start")) { Task { await support.connect(email: email) } }
            .buttonStyle(.borderedProminent).tint(primary)
          Spacer()
        }.padding(24)
      } else {
        VStack(spacing: 0) {
          header
          consentBar
          ScrollViewReader { proxy in
            ScrollView {
              LazyVStack(spacing: 20) {
                ForEach(Array(support.messages.enumerated()), id: \.element.id) { index, message in
                  VStack(spacing: 18) {
                    if index == 0 || !message.sameLocalDay(as: support.messages[index - 1]) {
                      if let date = message.date {
                        Text(dateLabel(date)).font(.caption).foregroundColor(.secondary)
                      }
                    }
                    messageRow(message)
                  }
                }
                if support.automation["typing"] == .bool(true) {
                  messageRow(
                    .init(raw: [
                      "id": .string("thinking"), "role": .string("agent"), "source": .string("ai"),
                      "senderAvatar": .string(support.automation.text("aiAvatar")),
                      "body": .string(
                        support.automation.text("draft").isEmpty
                          ? support.text("正在思考…", "Thinking…") : support.automation.text("draft")),
                    ]))
                }
                ForEach(support.pending) { item in pendingRow(item) }
                Color.clear.frame(height: 0).id("latest")
              }.padding(.horizontal, 16).padding(.top, 18).padding(.bottom, 8)
            }
            .fastCatKeyboardDismissal()
            .onAppear { proxy.scrollTo("latest", anchor: .bottom) }
            .onChange(of: support.scrollGeneration) { _ in
              DispatchQueue.main.async { proxy.scrollTo("latest", anchor: .bottom) }
            }
            .overlay(alignment: .bottomLeading) {
              if emoji { emojiPanel.padding(.horizontal, 16).padding(.bottom, 8) }
            }
          }
          if let error = support.errorText {
            HStack {
              Text(error).font(.footnote)
              Button(support.text("重试", "Retry")) {
                Task {
                  do {
                    if support.connected {
                      try await support.refresh()
                      support.errorText = nil
                    } else {
                      await support.reconnect()
                    }
                  } catch { support.show(error) }
                }
              }
            }.foregroundColor(.red).padding(8)
          }
          composer
        }
      }
    }
    private var header: some View {
      HStack {
        Text(
          support.automation.text("mode") == "ai"
            ? support.text("AI 助手接待中", "AI assistant is helping")
            : support.text("人工客服接待中", "Human support is helping")
        ).font(.system(size: 14, weight: .medium))
        Spacer()
        if support.appearance["showHandoffButton"] != .bool(false),
          support.automation["handoffRequested"] != .bool(true)
        {
          Button(support.text("联系人工", "Human support")) { Task { await support.requestHuman() } }
            .font(.caption)
        }
        Button {
          support.soundEnabled.toggle()
          if support.soundEnabled { AudioServicesPlaySystemSound(1057) }
        } label: {
          Image(systemName: support.soundEnabled ? "bell" : "bell.slash").frame(
            width: 30, height: 30)
        }.accessibilityLabel(support.text("声音通知", "Notification sound"))
      }.foregroundColor(onPrimary).padding(.horizontal, 16).padding(.vertical, 5).background(
        primary, ignoresSafeAreaEdges: [])
    }
    @ViewBuilder private var consentBar: some View {
      let grants = support.assistanceState.object("consents")
      let scopes = ["query", "operation"].filter { scope in
        (!grants.object(scope).isEmpty
          && grants.object(scope).integer("expires") > Int(Date().timeIntervalSince1970 * 1000))
          || support.assistanceState.rows(scope == "query" ? "requests" : "repairs").contains {
            $0.text("status") == "pending"
              && $0.integer("expires") > Int(Date().timeIntervalSince1970 * 1000)
          }
      }
      if !scopes.isEmpty {
        DisclosureGroup(support.text("客服协助授权", "Support permissions")) {
          ForEach(scopes, id: \.self) { scope in
            let grant = grants.object(scope)
            HStack {
              VStack(alignment: .leading) {
                Text(
                  scope == "query"
                    ? support.text("信息查询", "Diagnostics") : support.text("修复操作", "Repairs"))
                if !grant.isEmpty {
                  Text(
                    Date(timeIntervalSince1970: Double(grant.integer("expires")) / 1000),
                    style: .time
                  ).font(.caption).foregroundColor(.secondary)
                }
              }
              Spacer()
              if grant.isEmpty {
                Button(support.text("查看并授权", "Review and allow")) {
                  consentScope = scope
                  showConsent = true
                }
              } else {
                Button(support.text("撤回", "Revoke")) {
                  Task { await support.setConsent(scope: scope, grant: false) }
                }
              }
            }.font(.caption)
          }
        }.font(.caption).tint(primary).padding(10).background(surface)
      }
    }
    private var composer: some View {
      VStack(spacing: 8) {
        ComposerInput(
          text: $input, focused: $focused, height: $composerHeight, selection: $selection,
          placeholder: support.text("输入消息…", "Type a message…"), onSubmit: send
        )
        .frame(height: composerHeight)
        .overlay(alignment: .topLeading) {
          if input.isEmpty {
            Text(support.text("输入消息…", "Type a message…")).font(.subheadline).foregroundStyle(
              .tertiary
            ).allowsHitTesting(false)
          }
        }
        HStack(spacing: 8) {
          Menu {
            Button(support.text("选择图片", "Choose image")) { photos = true }
            Button(support.text("选择文件", "Choose file")) { files = true }
          } label: {
            Image(systemName: "paperclip").font(.system(size: 21)).frame(width: 44, height: 44)
          }.accessibilityLabel(support.text("附件", "Attachment"))
          Button {
            emoji.toggle()
            if emoji { focused = false }
          } label: {
            Image(systemName: "face.smiling").font(.system(size: 20)).frame(width: 44, height: 44)
          }.accessibilityLabel(support.text("表情", "Emoji"))
          Spacer()
          Button(action: send) {
            Image(systemName: "paperplane").font(.system(size: 23)).foregroundColor(
              canSend ? onPrimary : .secondary
            ).frame(width: 44, height: 44).background(canSend ? primary : background, in: Circle())
          }.disabled(!canSend).accessibilityLabel(support.text("发送", "Send"))
        }.foregroundColor(.secondary)
      }.padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 8).background(
        surface, in: RoundedRectangle(cornerRadius: 28)
      ).overlay(RoundedRectangle(cornerRadius: 28).stroke(focused ? primary : line, lineWidth: 1))
        .padding(.horizontal, 12).padding(.top, 6).padding(.bottom, 12).background(surface)
    }
    private var emojiPanel: some View {
      LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 6), spacing: 6)
      {
        ForEach(emojis, id: \.self) { value in
          Button {
            insertEmoji(value)
            emoji = false
            focused = true
          } label: {
            Text(value).font(.system(size: 22)).frame(height: 34)
          }
        }
      }.padding(10).frame(maxWidth: 310).background(surface, in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(line)).shadow(
          color: .black.opacity(0.1), radius: 14)
    }
    private func insertEmoji(_ value: String) {
      let source = input as NSString
      let start = min(selection.location, source.length)
      let length = min(selection.length, source.length - start)
      input = source.replacingCharacters(in: NSRange(location: start, length: length), with: value)
      selection = NSRange(location: start + (value as NSString).length, length: 0)
    }
    private func send() {
      guard canSend else { return }
      let value = input
      input = ""
      emoji = false
      focused = false
      Task { await support.send(value) }
    }
    private func dateLabel(_ date: Date) -> String {
      let f = DateFormatter()
      f.locale = Locale(identifier: support.english ? "en_US" : "zh_CN")
      f.dateFormat = support.english ? "MMMM d, yyyy" : "yyyy年M月d日"
      return f.string(from: date)
    }
    private func timeLabel(_ date: Date?) -> String {
      guard let date else { return "" }
      let f = DateFormatter()
      f.dateFormat = "HH:mm"
      return f.string(from: date)
    }
    private func messageRow(_ message: FastCatMessage) -> some View {
      HStack(alignment: .top, spacing: 8) {
        if message.own {
          Spacer(minLength: 30)
        } else {
          avatar(message.raw.text("senderAvatar")).padding(.top, 8)
        }
        VStack(alignment: message.own ? .trailing : .leading, spacing: 5) {
          if !message.own {
            Text(
              message.raw.text("senderName").isEmpty
                ? message.raw.text("source") == "ai"
                  ? support.text("AI 助手", "AI assistant") : support.text("客服", "Support")
                : message.raw.text("senderName")
            ).font(.caption).foregroundColor(.secondary)
          }
          VStack(alignment: .trailing, spacing: 6) {
            if !message.attachment.isEmpty {
              attachmentView(message)
            } else {
              Text(markdown(message.body)).font(.subheadline).textSelection(.enabled).fixedSize(
                horizontal: false, vertical: true)
            }
            HStack(spacing: 4) {
              Text(timeLabel(message.date)).font(.caption2)
              if message.own {
                ReadTicks(double: message.sequence <= support.peerRead).frame(width: 17, height: 11)
              }
            }.foregroundColor(message.own ? onPrimary.opacity(0.8) : Color.secondary)
          }.fixedSize(horizontal: false, vertical: true).padding(.horizontal, 14).padding(
            .vertical, 10
          ).foregroundColor(message.own ? onPrimary : .primary).background(
            message.own ? primary : surface, in: BubbleTail(own: message.own)
          ).overlay(BubbleTail(own: message.own).stroke(message.own ? .clear : line, lineWidth: 1))
        }.frame(maxWidth: 360, alignment: message.own ? .trailing : .leading)
        if !message.own { Spacer(minLength: 16) }
      }
    }
    private func pendingRow(_ item: FastCatPendingMessage) -> some View {
      HStack {
        Spacer(minLength: 44)
        HStack(alignment: .bottom, spacing: 8) {
          if let attachment = item.attachment, let image = UIImage(data: attachment.data) {
            Image(uiImage: image).resizable().scaledToFit().frame(maxWidth: 240, maxHeight: 280)
          } else {
            Text(item.attachment?.filename ?? item.text).font(.subheadline)
          }
          if item.status == .sending {
            ProgressView().controlSize(.mini).tint(onPrimary)
          } else if item.status == .failed {
            Button {
              Task { await support.retry(item.id) }
            } label: {
              Image(systemName: "exclamationmark.circle.fill").foregroundColor(.red)
            }.accessibilityLabel(support.text("发送失败，点击重试", "Send failed. Tap to retry."))
          } else {
            Image(systemName: "checkmark").font(.system(size: 11))
          }
        }.padding(12).foregroundColor(onPrimary).background(primary, in: BubbleTail(own: true))
      }
    }
    private func avatar(_ path: String) -> some View {
      AsyncImage(
        url: path.isEmpty ? nil : URL(string: path, relativeTo: support.configuration.baseURL)
      ) { image in
        image.resizable().scaledToFill()
      } placeholder: {
        Image(systemName: "person.fill").foregroundColor(primary).frame(
          maxWidth: .infinity, maxHeight: .infinity
        ).background(primary.opacity(0.12))
      }.frame(width: 28, height: 28).clipShape(Circle())
    }
    private func markdown(_ text: String) -> AttributedString {
      var value =
        (try? AttributedString(
          markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
        ?? AttributedString(text)
      if let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
      {
        let ns = text as NSString
        if value.characters.count == text.count {
          for match in detector.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            if let range = Range(match.range, in: text),
              let a = AttributedString.Index(range.lowerBound, within: value),
              let b = AttributedString.Index(range.upperBound, within: value), let url = match.url,
              ["https", "http"].contains(url.scheme ?? "")
            {
              value[a..<b].link = url
            }
          }
        }
      }
      return value
    }
    private func attachmentView(_ message: FastCatMessage) -> some View {
      ProtectedAttachment(support: support, attachment: message.attachment) { image in
        picture = image
      } onFile: { data, filename in
        do {
          let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            UUID().uuidString)
          try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
          let file = directory.appendingPathComponent((filename as NSString).lastPathComponent)
          try data.write(to: file, options: .completeFileProtection)
          shareURL = file
        } catch { support.show(error) }
      }
    }
  }
  private struct BubbleTail: Shape {
    let own: Bool
    func path(in r: CGRect) -> Path {
      var p = Path()
      let w = r.width
      let h = r.height
      let radius = min(14, h / 2)
      p.move(to: CGPoint(x: radius, y: 0))
      p.addLine(to: CGPoint(x: w - radius, y: 0))
      p.addQuadCurve(to: CGPoint(x: w, y: radius), control: CGPoint(x: w, y: 0))
      p.addLine(to: CGPoint(x: w, y: h - radius))
      if own {
        p.addQuadCurve(to: CGPoint(x: w + 4, y: h - 2), control: CGPoint(x: w, y: h - 5))
        p.addQuadCurve(to: CGPoint(x: w - radius, y: h), control: CGPoint(x: w + 5, y: h + 1))
      } else {
        p.addQuadCurve(to: CGPoint(x: w - radius, y: h), control: CGPoint(x: w, y: h))
      }
      p.addLine(to: CGPoint(x: radius, y: h))
      p.addQuadCurve(to: CGPoint(x: 0, y: h - radius), control: CGPoint(x: 0, y: h))
      p.addLine(to: CGPoint(x: 0, y: radius))
      if own {
        p.addQuadCurve(to: CGPoint(x: radius, y: 0), control: .zero)
      } else {
        p.addQuadCurve(to: CGPoint(x: -4, y: 2), control: CGPoint(x: 0, y: 6))
        p.addQuadCurve(to: CGPoint(x: radius, y: 0), control: CGPoint(x: -5, y: -1))
      }
      p.closeSubpath()
      return p
    }
  }
  private struct ReadTicks: Shape {
    let double: Bool
    func path(in rect: CGRect) -> Path {
      var p = Path()
      p.move(to: CGPoint(x: 1, y: 6))
      p.addLine(to: CGPoint(x: 5, y: 10))
      p.addLine(to: CGPoint(x: 12, y: 1))
      if double {
        p.move(to: CGPoint(x: 8, y: 7))
        p.addLine(to: CGPoint(x: 11, y: 10))
        p.addLine(to: CGPoint(x: 17, y: 1))
      }
      return p.strokedPath(.init(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
    }
  }
  private struct ProtectedAttachment: View {
    @ObservedObject var support: FastCatSupport
    let attachment: FastCatObject
    let onImage: (UIImage) -> Void
    let onFile: (Data, String) -> Void
    @State private var data: Data?
    @State private var failed = false
    var body: some View {
      Group {
        if let data, attachment.text("mime").hasPrefix("image/"), let image = UIImage(data: data) {
          Button {
            onImage(image)
          } label: {
            Image(uiImage: image).resizable().scaledToFit().frame(maxWidth: 240, maxHeight: 280)
              .clipShape(RoundedRectangle(cornerRadius: 10))
          }.buttonStyle(.plain)
        } else if let data {
          Button {
            onFile(data, attachment.text("filename"))
          } label: {
            Label(attachment.text("filename"), systemImage: "doc")
          }.buttonStyle(.plain)
        } else if failed {
          Button(support.text("重试加载", "Retry loading")) { Task { await load() } }
        } else {
          ProgressView().frame(width: 120, height: 80)
        }
      }.task(id: attachment.text("id")) { await load() }
    }
    private func load() async {
      do {
        data = try await support.attachment(attachment.text("id"))
        failed = false
      } catch { failed = true }
    }
  }
  private struct ImageViewer: View {
    let image: UIImage
    @Environment(\.dismiss) var dismiss
    @State private var scale = 1.0
    var body: some View {
      ZStack(alignment: .topTrailing) {
        Color.black.ignoresSafeArea()
        Image(uiImage: image).resizable().scaledToFit().frame(
          maxWidth: .infinity, maxHeight: .infinity
        ).scaleEffect(scale).gesture(
          MagnificationGesture().onChanged { scale = min(5, max(1, $0)) })
        Button {
          dismiss()
        } label: {
          Image(systemName: "xmark.circle.fill").font(.title).foregroundColor(.white).padding(20)
        }.accessibilityLabel("Close image / 关闭图片")
      }
    }
  }
  private struct ShareFile: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
      UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
  }
  private struct ComposerInput: UIViewRepresentable {
    @Binding var text: String
    @Binding var focused: Bool
    @Binding var height: CGFloat
    @Binding var selection: NSRange
    let placeholder: String
    let onSubmit: () -> Void
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> UITextView {
      let view = UITextView()
      view.delegate = context.coordinator
      view.font = .preferredFont(forTextStyle: .subheadline)
      view.adjustsFontForContentSizeCategory = true
      view.backgroundColor = .clear
      view.returnKeyType = .send
      view.textContainerInset = .zero
      view.textContainer.lineFragmentPadding = 0
      view.accessibilityLabel = placeholder
      return view
    }
    func updateUIView(_ view: UITextView, context: Context) {
      context.coordinator.parent = self
      context.coordinator.updating = true
      defer { context.coordinator.updating = false }
      if view.text != text {
        let target = NSRange(
          location: min(selection.location, (text as NSString).length), length: 0)
        view.text = text
        view.selectedRange = target
      }
      view.textColor = .label
      view.accessibilityLabel = text.isEmpty ? placeholder : text
      let fit = min(
        120,
        max(
          32,
          view.sizeThatFits(
            CGSize(width: max(1, view.bounds.width), height: .greatestFiniteMagnitude)
          ).height))
      if view.bounds.width > 0, abs(height - fit) > 1 {
        DispatchQueue.main.async { self.height = fit }
      }
      if focused && !view.isFirstResponder { view.becomeFirstResponder() }
      if !focused && view.isFirstResponder { view.resignFirstResponder() }
    }
    final class Coordinator: NSObject, UITextViewDelegate {
      var parent: ComposerInput
      var updating = false
      init(_ parent: ComposerInput) { self.parent = parent }
      func textViewDidChange(_ textView: UITextView) {
        parent.text = textView.text
        parent.selection = textView.selectedRange
      }
      func textViewDidChangeSelection(_ textView: UITextView) {
        guard !updating else { return }
        parent.selection = textView.selectedRange
      }
      func textViewDidBeginEditing(_ textView: UITextView) { parent.focused = true }
      func textViewDidEndEditing(_ textView: UITextView) { parent.focused = false }
      func textView(
        _ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String
      ) -> Bool {
        if text == "\n" && textView.markedTextRange == nil {
          parent.onSubmit()
          return false
        }
        return true
      }
    }
  }
  extension View {
    @ViewBuilder fileprivate func fastCatKeyboardDismissal() -> some View {
      if #available(iOS 16, *) {
        self.scrollDismissesKeyboard(.interactively)
      } else {
        self.simultaneousGesture(
          DragGesture().onChanged { _ in
            UIApplication.shared.sendAction(
              #selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
          })
      }
    }
  }
  extension Color {
    fileprivate init?(hex: String) {
      guard hex.count == 7, hex.first == "#", let value = UInt32(hex.dropFirst(), radix: 16) else {
        return nil
      }
      self.init(
        red: Double(value >> 16 & 255) / 255, green: Double(value >> 8 & 255) / 255,
        blue: Double(value & 255) / 255)
    }
  }
  extension UIColor {
    fileprivate var lightText: Bool {
      var r: CGFloat = 0
      var g: CGFloat = 0
      var b: CGFloat = 0
      getRed(&r, green: &g, blue: &b, alpha: nil)
      func linear(_ v: CGFloat) -> CGFloat {
        v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
      }
      return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b) <= 0.179
    }
  }
#endif
