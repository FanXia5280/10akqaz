# GlassDrop

在同一个局域网内，让 iPhone 和 Windows 直接互传文件。电脑走网线、iPhone 走 Wi‑Fi 也可以，只要路由器允许两台设备互访。

- **Windows**：C++17、Win32、GDI+，玻璃卡片与蓝紫渐变；Windows 11 使用系统圆角和 Acrylic 背景接口。原生 Schannel HTTPS、BCrypt 校验、DPAPI 保存凭据，没有 Qt、WebView 或额外运行库安装要求。
- **iPhone / iPad**：iOS 26+、Swift 6、SwiftUI 官方 `glassEffect`、`GlassEffectContainer` 和玻璃按钮。系统文件/照片选择器、文件预览和分享。
- **传输**：局域网 HTTPS 直连、双向传送、进度与取消、1 MiB 分块上传、同一服务会话内断点续传、完整文件 SHA‑256 校验和同名自动编号。
- **云端更新**：iOS 每次启动从公开 GitHub Releases 检查正式版本，持续使用时每 12 小时在前台复查，也支持手动检查。新版 IPA 由用户重新签名安装。

## Windows 测试版

解压测试包后，运行其中的 `GlassDrop.exe`。绿色便携版，无需安装。首次启动会自动检查连接规则；如需新增规则，Windows 会弹出一次管理员授权。规则仅允许此 EXE 在**专用网络**的本地子网接受 TCP `39875` 连接；普通运行和文件传输不需要管理员权限。若取消了授权，可在「设备连接 → 连接准备」点击「重新配置连接」，不会反复自动弹窗。Windows 网络类别保持原状；公用网络下不会放行。

1. 打开 Windows 的「偏好设置」，找到局域网 IPv4 地址、端口和完整证书 SHA‑256 指纹。
2. iPhone 安装并打开 GlassDrop，允许「本地网络」权限。在「连接」输入 Windows 显示的 IP 与端口（默认 `39875`）。
3. 点击「获取证书指纹」，与 Windows 显示的**完整指纹**逐组核对，再勾选确认。
4. 输入 Windows 顶部当前的六位配对码，请求连接。回到 Windows「设备连接」页点击「允许」。
5. iPhone → Windows：在 iPhone「传输」选择文件、照片或视频。Windows 默认保存到当前用户的 `Downloads/GlassDrop`，可以在设置中更改。
6. Windows → iPhone：选择或拖入文件。在 iPhone「Windows 待接收」列表点击下载。收到的文件可在应用中预览/分享，也可在「文件」App →「我的 iPhone」→ GlassDrop →「收到的文件」中查看。

后续配对凭据会保留。Windows IP 变化时，在 iPhone「连接 / 更新 IP」中修改地址；证书仍必须与保存的指纹匹配。

如果仍连接不上，先在「设备连接 → 连接准备」查看网络类别及规则状态，使用「重新配置连接」「重新检测」或「打开网络设置」。只在可信的家庭/办公网络自行选择「专用」；程序不会自动把公用网络改成专用，也不会关闭防火墙。第三方防火墙、组织策略、访客 Wi-Fi 或路由器 AP 隔离仍可能阻止设备互访，应用规则就绪不等于已经验证 iPhone 端到端连通。

## 从系统分享直接发送

升级到 0.1.6 后，先打开 GlassDrop 主 App，成功连接 Windows 一次，让配对凭据同步到 App Group 的共享 Keychain。之后在「照片」或「文件」中选择文件，点系统分享 → **GlassDrop**，即可在此窗口直接发送，查看每个文件的进度、Windows 校验和接收确认，无需切回主 App。首次可在分享列表的「更多」中启用 GlassDrop。传输期间保持窗口打开；可以暂停、重试，或点「稍后继续」保留队列。未初始化、未获共享权限或断线时会显示具体原因。

每批最多 10 项，单项最大 4 GiB，总计最大 8 GiB。文件保留在 App Group 中，读取不移动/删除；Windows 确认完成或用户明确取消后才写入确认记录并清理。主 App 与分享窗口使用同一把跨进程上传锁和持久确认记录；重试同一分享 ID 时先检查已收到记录。无法访问文件、目录、附件自定义符号链接和超限文件会明确报错。

**签名必须覆盖主 App 和 `PlugIns/GlassDropShareExtension.appex`。** 两者需同一 Team，并按相同顺序选择共同获授权的 App Group（源码默认 `group.com.glassdrop.shared`，也支持当前 LCsign 配置中的候选组）；签名工具不能丢掉扩展或该权限。队列保存在 App Group 文件容器，配对令牌仅保存在该组的 Keychain 中。公开 Release 同时附带两份 entitlement 模板；模板不是证书/描述文件，也不能绕过 Apple 授权。若 LCsign 重签时未保留或未获授权，扩展会提示共享空间不可用。主 App 的普通文件传输不依赖该共享权限。

## iOS 通过 GitHub 构建 IPA

Windows 在本地编译。GitHub Actions **只构建 iOS**。按用户要求，当前工作流直接生成工程、编译归档、打包和发布，不运行自动功能测试或 iOS 模拟器；安装后的功能由用户手测。

1. 将此项目推送到 GitHub 仓库的 `main` 分支。
2. Actions → **Build iOS IPA** → Run workflow，或向 `main` 推送 iOS 代码。
3. 工作流自动选择已安装的 Xcode 26、运行 XcodeGen、执行 `xcodebuild archive`，并打包 `GlassDrop-unsigned.ipa`。
4. 在构建的 Artifacts 下载 `GlassDrop-iOS-unsigned`，解压后用你自己的签名工具签名并安装 IPA。不需要把 Apple 证书或私钥交给 CI。
5. 发布 `v0.1.0`、`v0.1.1` 这样的正式版本标签，会自动创建 GitHub Release 并附上 IPA、SHA‑256 校验清单、更新索引 JSON 和签名权限模板。

工作流会把当前仓库 owner/repo 写入 iOS 构建设置；第一版就知道以后到哪里检查更新。也可以在应用设置中更改仓库。自动更新查询要求**公开仓库的正式 Release**；没有正式 Release 时会明确提示。每次启动检查新版，也支持手动检查；发现新版会弹出底部窗口，在应用内下载 IPA，显示字节和百分比进度，完成 SHA-256 校验后自动弹出系统分享窗，可选择 LCsign。取消分享后可再次分享同一个已下载文件，不会重新下载。应用不自动安装或绕过 iOS 签名要求。

新版工作流会同时附加 `GlassDrop-update.json`，应用从 GitHub Releases 的稳定下载地址读取 IPA 版本和哈希，避免常规检查消耗 REST API 配额。旧安装包遇到真实匿名配额耗尽时，先按提示等待额度恢复，或临时切换公网网络出口；切换到此免配额路径需要先安装包含该改动的新 IPA。应用每次启动都会检查；保持前台运行时最多每 12 小时复查一次，设置中的手动检查仍可立即使用。

## 本地构建 Windows

本机已准备的编译器位于 `.tools/zig/package/zig.exe`，已验证版本为 `0.14.0-dev.2456+a68119f8f`。该工具目录和编译缓存不会提交到 Git。

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\build-windows.ps1
```

在其他电脑上准备兼容的 Zig 编译器后：

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\build-windows.ps1 -ZigPath C:\Tools\zig\zig.exe
```

输出：`dist/GlassDrop.exe`，目标架构 Windows x64。使用 Windows 系统 DLL，编译时静态链接 C++ 运行库。Windows 10 1903+ 可运行玻璃风格界面；系统 Acrylic 效果取决于 Windows 版本及透明效果设置。

## 项目结构

```text
windows/src/             C++ 界面、Schannel TLS 与传输核心
windows/assets/          图标、清单和版本资源
windows/tests/           独立的本地 HTTPS 回归测试
windows/third_party/     项目自带的最小 JSON 编解码器
ios/GlassDrop/           SwiftUI 客户端、网络/文件/安全存储和更新检查
ios/project.yml         XcodeGen 工程定义
.github/workflows/      iOS IPA 构建与 Release 发布
scripts/                Windows 本地构建、启动检查、防火墙辅助脚本
docs/PROTOCOL.md         实际跨端协议
docs/TESTING.md          验证记录、运行方法和首版限制
```

## 使用边界

- 首版在 iPhone 手动输入 Windows IPv4，避免个人自签应用依赖额外组播 entitlement。Windows 有 UDP 发现响应，但自动发现不是连接的前置条件。
- iOS 传输时保持应用前台与屏幕解锁。进入后台会暂停；回到前台可继续或重试。断点只承诺同一个 Windows 服务进程会话；重启 Windows 程序会清除未完成的会话。
- iPhone 上传单个文件上限 4 GiB，最多四个上传会话。接收目录同名文件会编号保存。
- 如果上传刚创建时断网，远端可能保留尚未拿到 ID 的临时任务。可以在 Windows 接收列表取消，或忘记设备后重新配对释放槽位；详见 `docs/TESTING.md`。
- 文件只在本地局域网传输。更新检查是唯一必要的外网请求；没有中继服务器或账号登录。
- Windows 测试程序未做商业代码签名；iOS IPA 需要你自己的有效签名。iOS 已通过 GitHub Xcode 26 编译、归档和 IPA 打包；签名安装后的 iPhone 真机互传仍需验证。
