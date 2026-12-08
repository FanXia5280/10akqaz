# iOS 静态交付记录

后续集成验证：2026-12-08，[GitHub CI #6](https://github.com/FanXia5280/10akqaz/actions/runs/48010462659) 已使用 Xcode 26 成功完成 Release 编译、类型检查、iPhoneOS 归档、IPA 打包及归档 plist 更新仓库校验。该版本也已改为每次冷启动检查更新，持续前台时每 12 小时复查，并只识别 GlassDrop IPA。以下是实施分支冻结时的原始静态审查记录；其中尚待编译的事项已由这次 CI 验证，签名安装与真机运行项目仍待验证。

本分支已完成 `task-1` 的 iOS 源码恢复与静态修补，写入范围仅为 `ios/`。环境为 Windows，没有 Swift 编译器、Xcode、iOS SDK 或 XcodeGen；**没有运行 xcodebuild，没有完成 Swift 类型检查、模拟器启动或 iPhone 实机联调**。源码与配置可以交给 macOS CI 实编译。

现有目录恢复时实际包含 7 个 Swift 文件，而交接记录写了 8 个；已复用全部原有文件并增加 [FileIO.swift](GlassDrop/FileIO.swift)，现在共 8 个 Swift 文件。修复了交接中断留下的 `activeUploadCount` / `launchQueuedUploads()` 缺失声明。

- [LANClient.swift](GlassDrop/LANClient.swift)：首次连接读取真实叶证书 DER SHA-256 后取消认证；用户核对前不会接受该证书。固定后仅完整指纹、精确 host 和 port 匹配时使用信任凭证。控制请求和流下载各自实现会话级与任务级证书挑战回调；全部拒绝 LAN 重定向。支持严格的私网 IPv4 或 IPv4:端口输入；不接受 URL、路径、userinfo 或公网地址。
- [SecureStore.swift](GlassDrop/SecureStore.swift)：令牌及证书指纹保存在本机 Keychain，载入时校验指纹、令牌格式及地址；配对响应要求 64 位十六进制的 256-bit token。UserDefaults 仅存普通偏好和客户端标识。
- [TransferStore.swift](GlassDrop/TransferStore.swift)：两路并发上传加等待队列，1 MiB 分块，续传状态核对 id、总长、状态和偏移，完成前由 Windows 重新校验全文件哈希。异步恢复点检查取消，避免晚到响应恢复取消状态；清理前等待写入者停止。换 IP、撤销信任或进入后台会暂停网络传输；旧连接轮询按连接标识失效。接收任务在 SHA-256 成功后才移入 Documents，收到确认失败保留 completed 并重发，404/410 视为远端队列终止。
- [FileIO.swift](GlassDrop/FileIO.swift)：安全作用域、NSFileCoordinator 文件提供器读取、复制、哈希和 1 MiB 文件读取都在 detached worker 内执行，并传递取消。照片/视频使用系统 PhotosPicker 与文件式 Transferable，不把整段视频载入 Data。
- [LANClient.swift](GlassDrop/LANClient.swift) 的流下载：串行 URLSession delegate 直接写缓存 .part；验证 200/206、Content-Length、精确 Content-Range、累计字节边界；同步和关闭文件后才恢复等待者。部分文件可在当前会话用 Range 继续。
- [ContentView.swift](GlassDrop/ContentView.swift)：中文「传输 / 连接 / 设置」三个 Tab，使用系统 Liquid Glass、Files 分享、Quick Look、进度和暂停/取消/重试；输入修改同步使待核对指纹失效。
- [UpdateStore.swift](GlassDrop/UpdateStore.swift)：前台监控，每次应用冷启动检查公开正式 Release，持续使用时每 12 小时复查，也可手动检查；数字版本比较（例如 0.10.0 大于 0.9.0）、排除预发布和畸形标签、忽略合法 build metadata 的优先级，支持 ETag 缓存校验与 owner/repo 设置。只打开可信 GitHub 发布页/IPA 链接，用户自行重签安装。

[project.yml](project.yml) 的 target / build scheme 保持 `GlassDrop`，Swift 6.0、iOS 26.0、complete strict concurrency。明确 `SWIFT_DEFAULT_ACTOR_ISOLATION: nonisolated`；两个 Observable Store 与 App 使用 MainActor，锁保护的网络委托和协调结果保留带说明的 `@unchecked Sendable`。真实并发安全仍待 SDK 类型检查和运行验证。

原始 [Info.plist](GlassDrop/Info.plist) 通过 `INFOPLIST_FILE` 指定，`GENERATE_INFOPLIST_FILE: NO`、`INFOPLIST_EXPAND_BUILD_SETTINGS: YES`。`CFBundleShortVersionString`、`CFBundleVersion`、bundle ID、可执行名及 `GLASSDROP_GITHUB_OWNER` / `GLASSDROP_GITHUB_REPO` 保留 `$(...)` 构建变量，供 lead 的 CI 从 github.repository 注入。Files 共享和本地网络用途声明已设置；不使用全局 NSAllowsArbitraryLoads。

可重复执行的本地证据：

```text
python -B ios/validate_static.py
RESULT: static checks passed. Swift syntax/typechecking, XcodeGen generation, actool,
code signing, simulator and device behavior remain unverified.
```

[validate_static.py](validate_static.py) 已在最终源文件上通过：8 Swift 文件存在；无冲突标记；字符串、插值、注释和括号结构闭合；TransferStore 显式 self 方法引用可找到声明；断队列声明已补；TLS 唯一凭证接受点、精确 pin/host/port 保护、控制/下载回调与拒绝重定向存在；Range 和流写验证位点存在；XML plist 可解析且变量完整；Assets JSON 可解析；AppIcon 为 1024×1024 RGB PNG，无 alpha。脚本是结构与配置检查，**不是 Swift 语法分析器或编译器**。lead 另行报告完成了 project.yml / workflow YAML 解析；这项不计入本分支脚本。

已亲读 [PROTOCOL.md](../docs/PROTOCOL.md)、[core.hpp](../windows/src/core.hpp) 与当时的 [core.cpp](../windows/src/core.cpp)，并与新树 protocol 代理交叉只读核对。配对码刷新非数字问题已报 lead，当前核心已改为统一十进制刷新函数；ACK 不存在/取消返回 404 的当前实现与 iOS 终止重试处理一致。没有修改 Windows。

仍需 macOS CI / 实机验证：

1. Xcode 26.x 执行 `xcodegen generate` 后，`xcodebuild archive -scheme GlassDrop -sdk iphoneos -configuration Release -destination generic/platform=iOS CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO`。重点验证 Swift 6 的 Sendable/actor 隔离、PhotosPicker / FileRepresentation、URLSession delegate 的 SDK 签名、系统 `.glassEffect`、资产编译与归档。
2. 检查归档 app 的最终 Info.plist：版本、bundle 标识、GLASSDROP_GITHUB_OWNER/REPO 应被构建设置展开，不能残留字面 `$(...)`。CI 由 lead 负责。
3. 真机首次 HTTPS 必须先取消握手并显示与 Windows 一致的完整 SHA-256；取消/不确认不发送配对码。指纹更换、IP 变化、拒绝配对、超时、撤销后访问必须验证。
4. 文件/照片/视频、iCloud Drive / 第三方文件提供器、本地网络权限、空文件、超过 1 MiB 的二进制、超大文件、重名长文件名、SHA-256 不匹配、磁盘满、连接断开、Range 续传、后台暂停、取消中途与完成响应丢失、ACK 响应丢失逐项联调。
5. 更新设置保存、12 小时节流、0.9→0.10、相同/更旧版本、预发布排除、ETag 304、仓库切换、404/403/429 和 IPA 发布链接在真实 GitHub 仓库验证。

协议边界：`POST /v1/uploads` 若创建成功但响应在返回 id 前丢失，iOS 无法知道该临时上传 id；现有协议没有创建请求幂等键或列出自己上传的接口，无法保证立即清理这个未知暂存。需在 Windows 清理或撤销该客户端。当前会话续传与 ACK 待确认状态不承诺跨 App 进程重启恢复。自动更新监控仅前台运行，iOS 不在后台自行安装更新。

Apple 官方 API 依据：[glassEffect(_:in:)](https://developer.apple.com/documentation/swiftui/view/glasseffect(_:in:))、[会话级认证回调及 @Sendable 完成闭包](https://developer.apple.com/documentation/foundation/urlsessiondelegate/urlsession(_:didreceive:completionhandler:))、[NSAllowsLocalNetworking](https://developer.apple.com/documentation/bundleresources/information-property-list/nsapptransportsecurity/nsallowslocalnetworking)。
