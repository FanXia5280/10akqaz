# iOS 签名安装与系统分享

GlassDrop 的 IPA 是**未签名的 iPhone/iPad ARM64 包**，需要你用 LCsign 等工具和自己的有效证书、配置描述文件签名安装。CI 不保存 Apple 证书或私钥。

## 两个签名目标

| 目标 | Bundle ID |
| --- | --- |
| 主 App | `com.glassdrop.app` |
| 系统分享扩展 | `com.glassdrop.app.share` |

扩展位于主 App 的 `PlugIns/GlassDropShareExtension.appex`，不能在重签或精简包时移除。主 App 与扩展必须使用同一开发团队。

## App Group 必须获授权

源码默认共享组为 **`group.com.glassdrop.shared`**。App Group 是签名授权，不是 App 内可任意创建的字符串：`containerURL` 只会返回最终签名与配置描述文件共同允许的组。

你提供的 LCsign IPA 保留了 App Groups 能力，主 App 和扩展的最终签名及配置描述文件包含相同的五个组，但没有源码默认组。新构建会让两者按相同顺序尝试默认组及这五个候选组，选择第一个可访问的容器。请保持两者授权的候选组列表一致，确保选中同一容器；仅有部分重合的列表不能保证一致。候选组依赖当前 LCsign 配置；若后续签名更换了组列表，需要将新 IPA 中双方共同授权的组同步到主 App 与扩展的候选列表并重新打包。

公开构建附有[主 App 权限模板](../ios/GlassDrop/GlassDrop.entitlements)和[扩展权限模板](../ios/GlassDropShareExtension/GlassDropShareExtension.entitlements)。模板只说明源码要求，**不是证书或配置描述文件，也不能通过编辑 plist 绕过 Apple 授权**。主 App 与扩展必须保留在 IPA 中、使用同一开发团队签名，并共享至少一个实际获授权的 App Group。

若没有任何共同授权的 App Group，普通 App 内选文件传输仍可使用，但系统分享扩展无法把文件交给主 App。

## 分享窗口的配对凭据

0.1.6 使用共同 App Group 名作为 `kSecAttrAccessGroup`，将一份独立的配对记录保存在共享 Keychain 中。Apple 官方支持 iOS App Group 作为 Keychain 访问组，无需另外添加不同名称的 Keychain entitlement：[Apple 文档](https://developer.apple.com/documentation/security/sharing-access-to-keychain-items-among-a-collection-of-apps)。令牌不写入共享文件或 UserDefaults；共享项为 `AfterFirstUnlockThisDeviceOnly`，不通过 iCloud 同步。

**升级后先打开主 App，成功连接 Windows 一次。** 此步骤发布当前地址、证书指纹和配对令牌，之后分享扩展才可直传。扩展没有共享记录或 Keychain 授权不足时会显示初始化/签名原因，不会取消证书校验或使用空令牌。删除配对会清理主 App 私有项和所有已知候选组中的共享项。普通文件容器可访问不代表当前签名已在真机成功读到 Keychain；LCsign 重签后的该能力仍需设备验证。

## 更新检查配额

更新检查优先从 GitHub 正式 Release 的 `GlassDrop-update.json` 静态附件读取，不消耗 GitHub REST API 配额。尚未安装该改动的旧版本，或尚未附带清单的旧 Release，仍可能走公开 REST API 备用查询；GitHub 对匿名访问按公网出口 IP 共享限额。遇到真正额度耗尽时，请按应用显示的恢复时间等待，或暂时换一个网络出口；普通 HTTP 403 不再直接误报为额度耗尽。此修复需要先用 LCsign 安装包含它的新 IPA。

## 安装后测试

1. 安装签好的主 App 和内嵌扩展，允许 GlassDrop 的本地网络权限。
2. 先完成与 Windows 的证书指纹核对和配对；从旧版升级时也先打开主 App 成功连接一次。
3. 在「照片」或「文件」选择文件 → 系统分享 →「更多」中启用 GlassDrop。
4. 选择 GlassDrop，保持窗口打开，查看每个文件的准备、发送和 Windows 校验状态，直到显示「Windows 已收到」。只看到上传 100% 不代表已校验。可点「暂停」「重试发送」；点「稍后继续」会保留副本，之后打开主 App 可继续。未初始化或断线时按窗口提示处理。
5. 应用内更新下载完成后会打开系统分享；选择 LCsign 签名安装。取消分享后可点“再次分享”，不会重复下载。

不要同时运行两个 Windows 版本；请先退出旧窗口再运行新的便携包。初次配置 Windows 入站规则可能需要一次管理员授权，规则只允许该 EXE、专用网络、本地子网 TCP 39875。

签名后的真机安装、LCsign 接收、真实 Files/Photos 文件提供器和 iPhone ↔ Windows 端到端传输仍需你复测；Windows 本机与模拟器验证不能代替这些设备测试。
