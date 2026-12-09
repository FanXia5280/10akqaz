# iOS 签名安装与系统分享

GlassDrop 的 IPA 是**未签名的 iPhone/iPad ARM64 包**，需要你用 LCsign 等工具和自己的有效证书、配置描述文件签名安装。CI 不保存 Apple 证书或私钥。

## 两个签名目标

| 目标 | Bundle ID |
| --- | --- |
| 主 App | `com.glassdrop.app` |
| 系统分享扩展 | `com.glassdrop.app.share` |

扩展位于主 App 的 `PlugIns/GlassDropShareExtension.appex`，不能在重签或精简包时移除。主 App 与扩展必须使用同一开发团队。

## App Group 必须获授权

双方的配置描述文件及最终签名权限都需要允许 **`group.com.glassdrop.shared`**。这是扩展把文件安全交给主 App 的共享容器。

公开构建附有[主 App 权限模板](../ios/GlassDrop/GlassDrop.entitlements)和[扩展权限模板](../ios/GlassDropShareExtension/GlassDropShareExtension.entitlements)。模板只说明源码要求，**不是证书或配置描述文件，也不能通过编辑 plist 绕过 Apple 授权**。签名工具的具体界面和你现有描述文件是否包含该权限，尚未在你的设备上验证。

如果使用 Apple Developer 的正式配置，需要为两个 App ID 配置相同 App Group，并生成相应的有效描述文件。若现有签名方案没有该授权，普通 App 内选文件传输仍可使用，但系统分享扩展会明确提示共享空间不可用。

## 更新检查配额

更新检查优先从 GitHub 正式 Release 的 `GlassDrop-update.json` 静态附件读取，不消耗 GitHub REST API 配额。尚未安装该改动的旧版本，或尚未附带清单的旧 Release，仍可能走公开 REST API 备用查询；GitHub 对匿名访问按公网出口 IP 共享限额。遇到真正额度耗尽时，请按应用显示的恢复时间等待，或暂时换一个网络出口；普通 HTTP 403 不再直接误报为额度耗尽。此修复需要先用 LCsign 安装包含它的新 IPA。

## 安装后测试

1. 安装签好的主 App 和内嵌扩展，允许 GlassDrop 的本地网络权限。
2. 先完成与 Windows 的证书指纹核对和配对。
3. 在「照片」或「文件」选择文件 → 系统分享 →「更多」中启用 GlassDrop。
4. 选择 GlassDrop，等待扩展显示文件已安全加入，再点「完成」。打开主 App 后，连接正常时自动发送，无需再次选择文件。尚未连接时原文件留在共享队列。
5. 应用内更新下载完成后会打开系统分享；选择 LCsign 签名安装。取消分享后可点“再次分享”，不会重复下载。

不要同时运行两个 Windows 版本；请先退出旧窗口再运行新的便携包。初次配置 Windows 入站规则可能需要一次管理员授权，规则只允许该 EXE、专用网络、本地子网 TCP 39875。

签名后的真机安装、LCsign 接收、真实 Files/Photos 文件提供器和 iPhone ↔ Windows 端到端传输仍需你复测；Windows 本机与模拟器验证不能代替这些设备测试。
