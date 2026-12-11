# Swift SDK 0.1.0 验证记录

验证日期：2026-12-08。SDK 最低 iOS 15；本机 Xcode 27.2、iPhone 18 Pro iOS 27.2 模拟器。未修改宿主客户端项目，也未连接生产数据库。

## 代码与入口

- Swift Package：`sdk/fastcat_support_swift`，product `FastCatSupport`。
- 接入文档及示例：该目录 `README.md`、`Examples/SupportScreen.swift`。
- 后台：接入平台 → SDK → 安装与接入 → 下载原生 iOS Swift SDK 与示例。
- 下载包：`public/fastcat_support_swift_sdk.zip`；更新源码后运行 `node scripts/package-swift-sdk.mjs`。

## 已执行验证

1. `node scripts/test-swift-sdk.mjs`：自动启动独立临时后端和数据库，**11 项测试通过**。
2. 协议层：JSON、账户存储隔离、凭据头、拒绝远程明文 HTTP、本地日期分组、双语错误。
3. 消息：超过 200 条分页补齐、同 clientId 失败重试、回显去重、已读仅在可见时上报、收到回复／AI 思考才触发更新滚动，无变化刷新不跟随。
4. 授权／修复：无授权不执行，过期校验；修复断线只补结果，重建对象后仅调用只读恢复，不再次执行。
5. 真实后端：创建会话、文本、附件上传和鉴权读取、SSE 接收人工回复、诊断授权和报告、推送 token 登记／注销、Keychain 抽象存储恢复及注销接口。
6. 从 package 目录执行 `xcodebuild -scheme FastCatSupport -destination 'generic/platform=iOS Simulator' -derivedDataPath /tmp/FastCatSwiftPackageBuild build CODE_SIGNING_ALLOWED=NO`：**BUILD SUCCEEDED**，含 arm64 和 x86_64 模拟器目标。
7. 独立 SwiftUI 示例在本机 iPhone 模拟器运行，人工检查浅／深色、气泡和时间、超链接、输入区与按钮间距。外层“在线客服”为示例宿主导航标题；SDK 本身只绘制接待状态栏。
8. 后台下载链接和语言映射通过 JavaScript 语法检查；`node --test tests/access-api.test.mjs` 的 8 项现有接入平台回归测试全部通过。

## 界面截图

[浅色](screenshots/swift-sdk-light.png) · [深色](screenshots/swift-sdk-dark.png)

截图使用本机模拟数据，不含真实客户资料。采用 Flutter SDK 相同的配色、气泡、头像和交互规则；系统字体、文件／图片选择器与无障碍布局遵循 iOS，未声称逐像素一致。

## 仍需宿主联调

- Apple 真机 APNs 实际送达、冷启动点击、通知授权和不同签名环境。
- 宿主内核／代理的真实诊断、去重执行记录、断网复查、快照和回滚。SDK 已封装协议及防重复执行流程，不实现宿主系统操作。
- 使用真实业务后端短期身份 JWT 时的设备绑定与重装恢复。
- 全量键盘输入法、VoiceOver、大字体及 iPad 分屏交互验收；本次不将编译或截图视为这些交互均已通过。

## iOS 15 兼容调整

- Package 最低部署版本改为 iOS 15。
- 照片选择改用 `PHPickerViewController`，不依赖 iOS 16 的 `PhotosPickerItem`／Transferable。
- 语言读取使用 iOS 15 可用的 Locale API；滚动收起键盘按系统版本分支。
- Xcode 按 `arm64-apple-ios15.0-simulator` 和 x86_64 iOS 15 部署目标构建成功；内置 11 项测试全部通过。
- 本机没有 iOS 15 运行时；上述结果是最低部署版本的编译验证，不代表已经在 iOS 15 真机完成交互验收。现有截图来自 iOS 27.2。

## Swift 0.1.1 / Flutter 0.30.1 授权交互对齐

- 原生 iOS 改为直接显示待授权操作卡；已授权后仅显示状态摘要和“管理”。管理窗口展示实际授权范围、到期时间和分类撤回；无授权无请求时不显示管理。
- 原生补齐会话内诊断／修复活动卡，支持展开查看结果及复查状态。
- 两端均防止重复授权提交、隐藏过期请求，同时展示两类待授权；Flutter 管理窗口随授权变化更新。
- Swift 12 项测试通过（含范围扩展及过期边界、真实后端联调），Flutter 授权测试 7 项通过，修改文件 analyze 无问题，iOS 15 目标构建成功。原生提示卡已在 iOS 27.2 模拟器检查；未补充 iOS 15 真机验证。

## Swift 0.1.2 / Flutter 0.30.2 诊断记录汇总

- 多份报告对应的 SDK 活动记录聚合为一个稳定时间线条目，状态变更只更新原任务，保留各项报告的展开入口。
- 查询与操作授权仍各一类；进度卡仅展示执行状态和结果，不重复授权信息。网络请求、回传和执行去重未合并；AI 自行发送的聊天文字不由此改动删除或合并。
- Flutter 相关 26 项测试通过、3 个修改文件 analyze 无问题；Swift 13 项协议／临时后端测试通过，iOS 15 最低部署目标构建成功。新增测试覆盖重复快照、任务状态替换、诊断和修复同名 ID 隔离、历史任务保留、失败和未知状态及汇总卡展开。
