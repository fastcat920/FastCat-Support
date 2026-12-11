# FastCat Support Swift SDK 0.1.2

原生 SwiftUI 聊天界面和访客 API 封装。最低 iOS 15、Swift 5.9；不需要 Flutter 引擎、WebView 或第三方库。macOS 可编译和测试协议层，聊天 UI 仅用于 iOS。

## 安装与显示

Xcode → File → Add Package Dependencies → Add Local，选择本目录，添加 `FastCatSupport` product。当前服务仓库是 Node 项目，不应直接把仓库根地址作为 Swift Package URL；Git URL 安装需另行发布独立 package 仓库。

```swift
import SwiftUI
import FastCatSupport

@MainActor struct CustomerSupport: View {
    @StateObject private var support = FastCatSupport(configuration: .init(
        baseURL: URL(string: "https://support.example.com")!,
        appKey: "后台网页与 SDK 通用的 Key",
        user: .init(id: "当前登录业务用户的稳定 ID", email: "user@example.com", profile: [
            "platform": .string("ios"), "appVersion": .string("1.0.0")
        ])
    ))
    var body: some View { FastCatChatView(support: support) }
}
```

UIKit 页面可用 `UIHostingController(rootView: FastCatChatView(support: support))`。SDK 不额外创建导航标题栏；宿主自行保留返回和关闭入口。完整示例见 `Examples/SupportScreen.swift`。

## 与 Flutter 统一的行为

- 复用现有后端及同一 appKey；后台语言、深浅主题色、人工转接设置直接生效。配置加载完成再显示聊天 UI，避免先闪默认主题。
- AI／人工头像、带尾巴的消息气泡、气泡内时间和单／双勾、中文和英文错误提示、当地日期分隔。
- SSE 实时更新，断线指数退避重连；不固定两秒轮询。
- 自己发送、对方新回复、重新打开会话和 AI 思考／草稿变化时显示最新消息。无变化刷新、已读更新和普通手动滚动不触发跟随。
- 附件选完直接发送；失败保留同一 clientId 重试。图片直接显示、点击居中缩放预览，图片预览不提供下载按钮。普通附件可用系统分享菜单打开。
- 六列表情面板；选中表情后输入框恢复光标并弹出键盘。回车发送并处理中文输入法选词。系统照片和文件选择器。
- 查询／操作分开授权，30 分钟有效，可撤回；待授权时直接显示“查看范围／暂不授权／允许”按钮。授权后顶部仅显示状态摘要和“管理”，详情及撤回位于独立管理窗口。未请求且未授权时隐藏管理；扩展范围需要再次同意，已授权详情使用实际授予的范围。
- 诊断／修复任务合并为时间线中的一张进度卡，按任务 ID 原地更新；摘要显示已结束、处理中、等待和需关注，展开查看各任务结果与复查状态。任务完成数包含失败等终态，不能当成成功数。活动卡不重复展示授权；任务上传和授权校验仍独立，AI 文字回复由后端控制。

原生系统字体、系统选择器和无障碍排版会遵循 iOS；采用相同的布局及交互规则，不承诺与 Flutter 跨渲染引擎逐像素相同。

## 用户身份和生命周期

每个登录用户创建单独的 `FastCatSupport` 实例；切换账户前 `try await support.logout()`，再创建新实例。不要复用旧用户对象。Keychain 按服务器、Key、业务用户 ID 隔离会话，安装 ID 为本机生成，token 不放入 URL 或 UserDefaults。

同账户同设备本地凭据存在时延续会话；不同账户、不同设备使用各自凭据。**需要清理缓存／重装后仍能服务端安全复用时**，设置 `identityProvider`，从宿主已认证后端获取短期签名证明：

```swift
support.identityProvider = {
    // 调用你的业务后端；这里不签名，也不在客户端保存签名私钥。
    let proof = try await businessAPI.supportIdentity()
    return FastCatIdentityProof(deviceID: proof.deviceID, token: proof.token)
}
```

签名字段与配置见服务项目 `docs/OPERATIONS.md` 的“安全的用户与设备会话复用”。只传 userID／邮箱并不是身份认证。设备 ID 和短期证明必须由宿主正确绑定。

UI 自动管理可见状态、连接和协助结束。只使用 API 或 UIKit 自管生命周期时：`await support.connect()`、`await support.setVisible(true/false)`、离开时 `await support.stop()`。关闭聊天保留会话历史并结束本次协助授权；重连使用 `await support.reconnect()`。`stop` 后不持续保持 SSE，后台通知依靠 APNs。新资料可通过 `try await support.updateProfile(...)` 同步；顶层允许字段与 Flutter 一致，自定义字段放在 `custom` 对象。

## 诊断与修复接入

**实际读取设备状态、改代理、重启内核由宿主实现**。SDK 负责请求、授权卡片、校验、去重和结果上传；不会生成或执行任意系统命令。没有注册处理器的能力不会上报给客服平台。

```swift
support.diagnosticHandlers["status"] = { request in
    try request.checkAuthorization()
    let report = try await diagnostics.redactedStatus()
    try request.checkAuthorization()
    return report // FastCatObject，必须在宿主先脱敏
}
```

查询能力：`basic`、`status`、`network`、`logs`、`routes`。报告使用 `summary`、`appVersion`、`osVersion`、`platform`、`connection`、`kernel`、`proxy`、`tun`、`checks`、`logs`。不上传密码、订阅 URL、节点密钥、任意文件。网络失败时仅在有效授权期间于内存重试报告，退出协助即清除。

修复能力：`reconnect`、`restart_core`、`reapply_proxy`、`restore_settings`、`switch_route`。

```swift
support.repairHandlers["reconnect"] = FastCatRepairHandler(
    supportsRollback: true,
    execute: { request in
        try request.checkAuthorization()
        // 先持久化 request.id / executionKey，禁止重复执行。
        // 保存原状态，执行动作，本地复查；断网或撤回时也须安全收尾。
        return try await repairs.executeOnceAndVerify(request)
    },
    recover: { request in
        // 只读查询宿主持久化执行结果；绝不可在 recover 中重新执行。
        return try await repairs.savedResult(requestID: request.id)
    }
)
```

`execute` 只能返回完成本地复查后的结果：

```swift
let result: FastCatObject = [
    "outcome": .string("succeeded"), // failed / rolled_back / not_started
    "summary": .string("连接已恢复"),
    "verified": .bool(true),
    "snapshotAvailable": .bool(true),
    "rollback": .string("not_needed") // succeeded / failed / not_attempted
]
```

重新应用代理、恢复设置和切换线路须声明 `supportsRollback: true`。切换线路另提供 `routeOptions`，最多三个 `{id, label}`，不可含订阅或连接凭据；临时验证后恢复原线路，结果还须 `originalRouteRestored: .bool(true/false)`。`restore_settings` 请求中的 `restore_request_id` 由宿主用于查找相应快照。

SDK 在执行前把意图和 executionKey 存入 Keychain；结果上传失败只补传结果。进程中断、接受请求返回丢失或回调抛错后只进入只读恢复，不猜测成功或自动重新执行。宿主仍必须用自己的持久化执行记录和本地回滚确保系统操作安全。不要在 UI 消失时取消已启动操作的安全收尾。

## 用户 APNs 推送

宿主负责 Apple Push Notifications capability、通知授权、`registerForRemoteNotifications()`、系统 delegate 和自身其他通知路由。SDK 不抢占 AppDelegate 或 UNUserNotificationCenter delegate，不上传 `.p8` 私钥。

1. 后台配置“用户 APNs”，Topic 为该原生 APP 的 Bundle Identifier。
2. 初始化配置 `apnsEnvironment: .sandbox`（Xcode 开发包）或 `.production`（TestFlight／正式版），以签名 entitlement 为准。
3. 系统返回 token 后 `try await support.registerAPNsToken(deviceToken)`。可在连接前调用，SDK 会在连接后注册；调用方须捕获上传错误，并按宿主策略重试。
4. 点击通知，在 SDK 已连接／恢复会话后调用 `support.handleNotification(response.notification.request.content.userInfo)`；返回 true 表示属于当前客服会话，触发 `onOpenRequested`，由宿主打开聊天。冷启动先保留通知，完成用户登录及 `connect` 再转交。
5. `support.onUnreadCount` 更新入口角标；`onIncomingMessage` 可用于宿主其他呈现。SDK 默认仅聊天可见时播放新消息音，可用 `soundEnabled` 关闭。
6. `willPresent` 中，只有该客服会话正在屏幕可见时才抑制前台系统横幅；其他会话照常显示。不要因 APP 前台而屏蔽所有通知。
7. 注销时调用 `logout`（后端撤销会话凭据并失效推送）；单独停用推送可 `unregisterPushDevice()`。

前台可见状态每 25 秒续期；离开／后台置为不可见。APNs 仍可能投递重复，点击处理按 messageId 去重；真实送达需真机及有效 Apple 凭据验证。

## 验证

```sh
swift test
# 在本 package 目录执行：
xcodebuild -scheme FastCatSupport -destination 'generic/platform=iOS Simulator' -derivedDataPath /tmp/FastCatSwiftBuild build CODE_SIGNING_ALLOWED=NO
```

从服务仓库根目录运行 `node scripts/test-swift-sdk.mjs` 可自动创建临时数据库、初始化后端并运行全部 13 项测试；不会访问生产数据库。重新打包下载文件使用 `node scripts/package-swift-sdk.mjs`。

协议测试覆盖分页补齐、重试幂等、接收／思考滚动、可见已读、无授权不执行、修复结果断线补传和只读恢复、账户隔离、本地日期、双语错误。iOS 编译及模拟器浅／深色检查不替代真机 APNs、宿主内核／代理适配及网络故障下的端到端验收。
