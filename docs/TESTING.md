# GlassDrop 验证记录

## 0.1.6 分享窗口直传

- 根据用户已确认 0.1.5 可以发送、希望直接在分享窗口看到结果的反馈，集成共享 Keychain 凭据、跨进程上传锁和持久完成记录。扩展使用共同源码进行 1 MiB 分块与完整 SHA-256 校验，展示进度、Windows 接收确认、暂停/重试，并保留未完成的文件。
- 升级后先打开主 App 成功连接一次，发布共享凭据；LCsign 的主 App 与扩展仍需同 Team、相同顺序的有效 App Group。签名后的共享 Keychain 读取、Files/Photos 真机分享、局域网传输和宿主生命周期行为待手测。
- [0.1.6 正式版](https://github.com/FanXia5280/10akqaz/releases/tag/v0.1.6) 已发布；[标签 CI #26](https://github.com/FanXia5280/10akqaz/actions/runs/48500278626) 的 Xcode 26 归档、IPA 打包及发布均成功，源码提交为 `502ef5bc6ed980f29b7242b304ade240b098e765`。下载包实际版本 `0.1.6`、build `26`，大小 `960195` 字节，SHA-256 为 `e83d3688aaa4088b2c6c704baa116d6466f0c2cf9d026c8fa2253b828c9cff57`。已核对来源标签/CI、ZIP CRC、主 App 与内嵌扩展 ARM64/版本/更新仓库、局域网权限与 ATS、扩展可执行文件内共享 Keychain 服务及上传器、签名模板、固定版本更新索引；latest Release API 与 `latest/download/GlassDrop-update.json` 均已指向该版，后者字节与固定版本清单一致。本次按用户要求未执行自动功能测试、独立 Swift 回归或模拟器。个人重签后的共享 Keychain、分享窗口真机进度/暂停与 iPhone → Windows 端到端行为仍由用户手测。

## 0.1.5 Files 系统分享路径兼容

- 用户在 iPhone 上从「文件」分享后反馈扩展拒绝读取，错误码为 `EPERM (1)`。已从报错定位到逐级 `openat` 打开来源父目录的分支。文件提供器可能仅授权读取指定文件，而未授权读取其祖先目录；截图不能单独证明文件包含符号链接，也不能确认具体被拒的目录。此为本次修复针对的兼容性问题，仍需用户在真机上验证。
- 0.1.5 在协调读取回调与来源 security scope 生命周期内，只有逐目录访问返回 `EPERM/EACCES` 时才回退到提供器 URL 的绝对路径读取。最终文件仍用 `O_NOFOLLOW` 打开并校验为普通文件；遇到明确的 `ELOOP/ENOTDIR` 或非法路径跳转时拒绝，不触发该回退。绝对路径回退依赖系统对来源 URL 的授权，不能把最终分量 `O_NOFOLLOW` 描述为对所有父目录的符号链接保护。文件仍在提供器回调期间同步复制到原子提交的 App Group 队列。
- [0.1.5 正式版](https://github.com/FanXia5280/10akqaz/releases/tag/v0.1.5) 已发布；[标签 CI #25](https://github.com/FanXia5280/10akqaz/actions/runs/48466492474) 的 Xcode 26 归档、IPA 打包和发布全部成功，源码提交为 `160f5f219c2a6a780dd1fcc851cad98a989266c6`。下载后的版本为 `0.1.5`、build `25`，大小 `768004` 字节，SHA-256 为 `ce1dbcdde648312bf7f91dc1f579029ea3702aef4e6fce75f65cd41930908b60`。已核对标签与 CI 来源、ZIP CRC、主 App/内嵌分享扩展 ARM64 与版本元数据、更新仓库、签名模板及固定版本更新索引；GitHub latest Release API 已指向此版本。本次未检查 `latest/download` 静态跳转端点。按用户要求未执行自动功能测试、独立 Swift 回归或模拟器；签名安装、用户报告的实际 Files 路径与 iPhone ↔ Windows 端到端传输仍待真机复测。

## 0.1.2 新需求集成

- iOS 传输按钮使用各自独立的官方玻璃容器和 capsule，支持窄屏/大字体自动竖排；文件提供器协调读取和显式 movie/image/item 文件表示已集成。
- 已加入 Share Extension 及匹配 App Group。主 App 不再移动分享文件：读取稳定 ID 排队，Windows 确认成功或用户明确取消后，先持久化确认再清理源文件。未连接、读失败、回滚或进程重启不会因读取操作删掉原件。
- iOS 更新检查优先读取正式 Release 附件 `GlassDrop-update.json`，避免每次查询使用 GitHub REST API 配额；清单列出 IPA 尺寸、SHA-256 与下载地址。兼容还没有该附件的旧 Release，但仅每 15 分钟尝试一次 REST API 回退，并依据 `X-RateLimit-Remaining`、`X-RateLimit-Reset` 与 `Retry-After` 区分真限额和普通 403/429。模拟器 UI 使用仓库中的固定元数据夹具，IPA 下载与哈希验证仍访问真实公开 Release 文件。
- 2026-12-09 Windows 新 EXE 完整编译、系统 DLL 依赖检查、实际 GUI 启动/四页切换/正常关闭以及当前源码的全部 HTTPS 回归通过；64 MiB 下载和 2.5 MiB Unicode 续传均核对字节及 SHA-256。已修复可选 SecureFlags getter 返回 S_OK 却不填写输出参数造成的误判，修复后的原生判定对现有 Private / LocalSubnet / TCP 39875 规则返回 ready，错误路径和端口仍拒绝。最终 EXE 已在独立目录重链，未覆盖用户正在运行的旧窗口。之后已直接运行最终便携包，实际首次自动配置、四页 GUI 切换和正常退出均通过，包自身 `--firewall-status` 返回 `rule=ready private=1 public=0 error=0` / 退出 0；仅放行精确程序路径、Private、本地子网 TCP 39875。此次运行在管理员测试环境中，普通用户的 UAC 接受/取消交互仍需用户复测。随后用最终程序验证 `127.0.0.1:39875` 和当前以太网 `192.168.3.9:39875` 的 `/v1/info`，两者均返回 HTTP 200，实际 TLS 叶证书 SHA-256 一致；这仍是 Windows 本机请求，不代替 iPhone 的局域网端到端测试。
- [CI #17](https://github.com/FanXia5280/10akqaz/actions/runs/48245925523) 的 Swift 回归、Xcode 26 Release 归档和主 App/内嵌 Share Extension 元数据核对已通过，模拟器更新分享流程未通过。用户随后明确要求移除测试、直接构建打包并自行手测；当前 CI 已移除所有自动功能测试、模拟器启动和截图步骤，仅保留编译归档、IPA 打包、元数据及校验清单生成和发布。更新弹窗、应用内下载及系统分享仍需用户真机手测。

- [0.1.2 正式版](https://github.com/FanXia5280/10akqaz/releases/tag/v0.1.2) 已发布。[标签 CI #18](https://github.com/FanXia5280/10akqaz/actions/runs/48251198857) 的 Xcode 26 归档、IPA 打包与 Release 发布均成功，同提交的主分支 CI #19 也已成功；源码提交为 `ee75be73281099d2b17535503896a1c688d428de`。本次按用户要求未执行自动功能测试和模拟器。已从公开 Release 下载最终 IPA，核对标签提交、构建号、ZIP CRC、主 App 与内嵌 Share Extension 的 ARM64 可执行文件和版本、SHA-256、签名权限模板与静态更新索引；实际版本为 `0.1.2`、build `18`，最低 iOS `26.0`，大小 `767737` 字节，SHA-256 为 `ed3684d9793803cd4f9479cd46ac55c1c24e04eae1bfc5b5ed549dff87bbfc01`。GitHub latest 及其静态更新清单均已指向 0.1.2。Windows 最终便携包的 ZIP 与内嵌 EXE 哈希也已与上述构建记录核对一致。签名安装、真实文件提供器、更新界面及 iPhone ↔ Windows 互传交由用户手测。

以下为已验证的历史基线，不能替代新版本验证。

## 0.1.1 连接与输入界面修复

2026-12-08 用户真机反馈获取证书失败。现场确认 Windows 服务监听 `0.0.0.0:39875`，当前以太网为专用网络，防火墙开启且 `NotifyOnListen=False`；没有任何 GlassDrop 应用入站允许规则。已为实际运行的 EXE 添加 `GlassDrop-LAN-HTTPS` 规则，限制为 Private、LocalSubnet、TCP 39875 和精确程序路径。

经实际 TLS 请求验证，`127.0.0.1:39875` 与显示的 `192.168.3.9:39875` 均返回 `/v1/info` HTTP 200，TLS 叶证书 SHA-256 与 Windows 显示一致。这是从电脑本机访问的结果，不能代替 iPhone 到电脑的端到端复测。现有 iPhone 安装包可在规则生效后立即重试。

修复版保留探测失败的原始 URL 错误，分别提示超时/防火墙、拒绝连接、局域网权限/Wi-Fi 和 TLS 握手问题，不再统一吞成「未获取到证书」。证书探测仍先读取指纹并取消认证，未核对前不会信任证书或发送配对信息。CI 新增以真实 Foundation 错误值运行的诊断回归。连接页地址、端口、配对码和设备名称采用协调的原生玻璃输入样式。

[0.1.1 正式版](https://github.com/FanXia5280/10akqaz/releases/tag/v0.1.1) 已发布。实际 [CI #9](https://github.com/FanXia5280/10akqaz/actions/runs/48013687111) 的 Foundation 连接诊断回归、iPhoneOS Release 归档、未签名 IPA 打包、iOS 26 iPhone 模拟器编译/启动/截图及 Release 上传均通过。已检查[模拟器连接页截图](https://github.com/FanXia5280/10akqaz/releases/download/v0.1.1/GlassDrop-iPhone-connection.png)，确认地址、端口、说明及按钮正常显示；大字体、深色模式、键盘交互与真机连接仍待用户复测。

已下载公开 IPA 并核验发布资产 digest、SHA-256 清单、ZIP CRC、原生可执行文件及实际归档元数据：版本 `0.1.1`、build `9`、最低 iOS `26.0`、更新仓库 `FanXia5280/10akqaz`；GitHub `/releases/latest` 已指向此版本。IPA SHA-256：`0952ab9e675524cf31e5ab94c38db470e6d329162364f69235fb6d8f0445b997`。当前运行程序的精确路径与防火墙规则路径一致，Private / LocalSubnet / TCP 39875 入站允许规则已启用。

以下为 0.1.0 基线验证记录。

## 当前交付状态

- Windows x64 EXE 已在本机使用 Zig C++17、`-O2` 编译并链接为 GUI 子系统。程序不显示控制台窗口，只依赖 Windows 系统 DLL，无需额外安装 Qt、OpenSSL 或 C++ 运行库。
- Windows 真实窗口启动、发送/接收/设备/设置四页切换、页面渲染和正常关闭均通过检查。截图为 [主窗口](windows-preview.png)、[接收页](windows-receive.png)、[设备页](windows-devices.png)、[设置页](windows-settings.png)。启动脚本等待本进程的 `GlassDrop.Window` 窗口，避免把证书初始化期间的 input-idle 误判为启动完成。
- HTTPS 传输核心已完成本机真实 TLS 回归；完整通过记录见 [windows-transfer-test.log](windows-transfer-test.log)。测试客户端为 Python，**尚未完成 iPhone 与 Windows 的真机联调**。
- iOS 的 8 个 Swift 源文件已在 GitHub macOS CI 使用 Xcode 26 成功完成 Swift 类型检查、Release 编译、iPhoneOS 归档和未签名 IPA 打包。首个成功运行见 [CI #6](https://github.com/FanXia5280/10akqaz/actions/runs/48010462659)；实际归档的版本、可执行文件及 GitHub 更新仓库校验均通过。**尚未完成 iPhone 签名安装及真机互传**。源码静态审查记录见 [iOS 静态审查](../ios/STATIC_REVIEW.md)。
- GitHub Actions 配置已通过 YAML 解析、6 段 Bash 语法检查及 3 段内嵌 Python 语法检查，并已完成实际云构建。工作流仅构建 iOS；Windows EXE 在本机编译。

## 已通过的 HTTPS 回归

测试主机直接编译产品核心源码，使用隔离的证书、DPAPI 凭据和接收目录；只自动批准来源为 `127.0.0.1` 的测试配对，不进入便携测试包。

1. 手动刷新及到期轮换配对码均为六位十进制数字；配对及设备名称正确恢复。
2. 四个未完成上传占满后，撤销配对释放全部上传槽位；新配对能够再次上传。
3. 拒绝 20 种非法 Windows 文件名和超过 4 GiB 的 iPhone 上传声明。
4. 同一 offset 的并发 PUT 返回一次成功、一次 409；四路并发 complete 返回一致结果。
5. 同名文件不覆盖；完成后删除上传记录不删除已保存文件；五轮 complete/取消竞争不挂死。
6. 重启后证书指纹、设备标识、DPAPI token 和设备名称保持；40 次轮询连接正常回收；最多 16 个活动连接。
7. 下载进度递增；取消和撤销设备会中断流并拒绝后续访问；活动下载期间停止服务实测 3.031 秒，重新启动后保留有效凭据。
8. 2.5 MiB 中文/emoji 文件经多个独立 TLS 连接分块续传，实际落盘字节一致；空文件可完成，错误 SHA-256 不发布文件。
9. Range 尾部下载返回正确的 206、Content-Range 和长度；越界返回 416。
10. 实际 TLS 叶证书 SHA-256 与服务端指纹一致；完整 64 MiB 下载的字节数与 SHA-256 一致。
11. 错误 ACK 哈希返回 400；正确 ACK 及幂等重试成功；不存在的 ACK 返回终止 404；无效或撤销 token 返回 401。

## 重现本地检查

在项目根目录运行（PowerShell）：

```powershell
.\scripts\build-windows.ps1
python -B scripts\inspect-windows-pe.py
.\scripts\smoke-windows.ps1
python -B ios\validate_static.py
python -B scripts\validate-config.py
```

配置检查需要安装了 `PyYAML` 的 Python 和 Git Bash；其余 Python 检查只使用标准库。Windows 构建需要 README 中指定的 Zig 编译器。

HTTPS 回归需要先编译独立测试主机。测试会在 `windows/build/core-test-*` 中生成约 64 MiB 的测试数据与隔离凭据，不修改用户的接收文件：

```powershell
.\.tools\zig\package\zig.exe c++ -std=c++17 -O2 -municode -target x86_64-windows-gnu -DUNICODE -D_UNICODE windows\tests\core_reliability_test.cpp windows\src\tls.cpp -lws2_32 -lsecur32 -lcrypt32 -lbcrypt -liphlpapi -lshell32 -lole32 -luuid -ladvapi32 -o windows\build\core-reliability-test.exe
python -B windows\tests\core_reliability_test.py
.\scripts\package-windows.ps1 -SkipBuild
```

## iOS 构建与更新检查

CI 自动从当前仓库注入 `GLASSDROP_GITHUB_OWNER/REPO`，并从版本标签设置版本号。打包前读取**实际归档 app** 的 plist，核对 bundle ID、可执行文件、版本、build 号和更新仓库；不符合预期则停止，避免第一版 IPA 缺少更新源。

推送 `main` 或手动运行工作流会上传未签名 IPA artifact；推送 `v0.1.0` 等正式标签会附加发布到 GitHub Release。IPA 需由用户自行签名安装。更新查询使用公开仓库的正式 Release，每次冷启动检查，持续使用时每 12 小时在应用前台复查，也支持手动检查；只提供新版提醒和下载入口。

实际 CI 已通过 Swift 6 类型检查、PhotosPicker/FileRepresentation、URLSession 委托、Liquid Glass、资产编译及归档。用户签名后，仍需在同一局域网真机验证配对指纹、文件/照片/视频双向传输、断网续传、后台暂停、取消、Files 保存和真实 Release 更新检测。

## 首版边界

- iOS 26+；手动输入 Windows 私网 IPv4 或 `IPv4:端口`。电脑有线、iPhone Wi-Fi 可以互传，但路由器必须允许设备互访。
- iOS 在前台传输，后台或锁屏可能暂停。同会话可重试/续传，不承诺跨 App 进程或 Windows 程序重启恢复任务队列。
- iPhone 上传单文件最多 4 GiB，最多四个远端上传会话；本地 iOS 同时调度两路上传。
- 如果创建上传成功但返回 ID 的响应丢失，客户端无法立即清理未知 ID。可在 Windows 接收列表取消该任务，或在 Windows 忘记设备后重新配对，释放遗留槽位。
- Windows EXE 未作商业代码签名；iOS 使用用户自己的签名。未验证所有 Windows 版本、各类文件提供器、磁盘满和局域网隔离场景。
