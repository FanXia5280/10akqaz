# GlassDrop

在同一个局域网内，让 iPhone 和 Windows 直接互传文件。电脑走网线、iPhone 走 Wi‑Fi 也可以，只要路由器允许两台设备互访。

- **Windows**：C++17、Win32、GDI+，玻璃卡片与蓝紫渐变；Windows 11 使用系统圆角和 Acrylic 背景接口。原生 Schannel HTTPS、BCrypt 校验、DPAPI 保存凭据，没有 Qt、WebView 或额外运行库安装要求。
- **iPhone / iPad**：iOS 26+、Swift 6、SwiftUI 官方 `glassEffect`、`GlassEffectContainer` 和玻璃按钮。系统文件/照片选择器、文件预览和分享。
- **传输**：局域网 HTTPS 直连、双向传送、进度与取消、1 MiB 分块上传、同一服务会话内断点续传、完整文件 SHA‑256 校验和同名自动编号。
- **云端更新**：iOS 每次启动从公开 GitHub Releases 检查正式版本，持续使用时每 12 小时在前台复查，也支持手动检查。新版 IPA 由用户重新签名安装。

## Windows 测试版

解压测试包后，运行其中的 `GlassDrop.exe`（开发目录的输出位置是 `dist/GlassDrop.exe`）。绿色便携版，无需安装；首次运行时如有 Windows 防火墙提示，请勾选**专用网络**。

1. 打开 Windows 的「偏好设置」，找到局域网 IPv4 地址、端口和完整证书 SHA‑256 指纹。
2. iPhone 安装并打开 GlassDrop，允许「本地网络」权限。在「连接」输入 Windows 显示的 IP 与端口（默认 `39875`）。
3. 点击「获取证书指纹」，与 Windows 显示的**完整指纹**逐组核对，再勾选确认。
4. 输入 Windows 顶部当前的六位配对码，请求连接。回到 Windows「设备连接」页点击「允许」。
5. iPhone → Windows：在 iPhone「传输」选择文件、照片或视频。Windows 默认保存到当前用户的 `Downloads/GlassDrop`，可以在设置中更改。
6. Windows → iPhone：选择或拖入文件。在 iPhone「Windows 待接收」列表点击下载。收到的文件可在应用中预览/分享，也可在「文件」App →「我的 iPhone」→ GlassDrop →「收到的文件」中查看。

后续配对凭据会保留。Windows IP 变化时，在 iPhone「连接 / 更新 IP」中修改地址；证书仍必须与保存的指纹匹配。

如果防火墙提示没有出现，系统可能关闭了通知，此时服务在电脑本机正常也不能保证 iPhone 能访问。可在 Windows 设置中允许 GlassDrop 通过专用网络；或在测试包目录打开管理员 PowerShell，运行 `powershell -ExecutionPolicy Bypass -File .\allow-private-network.ps1`。该脚本只允许当前子网通过专用网络访问当前 EXE 的 TCP 39875，重新移动 EXE 后需再次运行以更新路径。应用日常运行不要求管理员权限。

## iOS 通过 GitHub 构建 IPA

Windows 在本地编译。GitHub Actions **只构建 iOS**。

1. 将此项目推送到 GitHub 仓库的 `main` 分支。
2. Actions → **Build iOS IPA** → Run workflow，或向 `main` 推送 iOS 代码。
3. 工作流自动选择已安装的 Xcode 26、运行 XcodeGen、执行 `xcodebuild archive`，并打包 `GlassDrop-unsigned.ipa`。
4. 在构建的 Artifacts 下载 `GlassDrop-iOS-unsigned`，解压后用你自己的签名工具签名并安装 IPA。不需要把 Apple 证书或私钥交给 CI。
5. 发布 `v0.1.0`、`v0.1.1` 这样的正式版本标签，会自动创建 GitHub Release 并附上 IPA 和 SHA‑256 校验清单。

工作流会把当前仓库 owner/repo 写入 iOS 构建设置；第一版就知道以后到哪里检查更新。也可以在应用设置中更改仓库。自动更新查询要求**公开仓库的正式 Release**；没有正式 Release 时会明确提示。应用只提供版本提醒和下载入口，不自动安装 IPA。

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
