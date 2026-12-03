# 扣点点 · 原生 iOS

原生 SwiftUI 麻将助手，沿用现有 mahjong 项目的牌面与永济麻将规则。界面采用翡翠绿、暖金和米白色，并直接使用 iOS 26 SwiftUI 原生 Liquid Glass API 绘制内容卡片、交互按钮、提示和底部导航；不提供旧系统磨砂材质降级版本。

## 原生实现

- SwiftUI 负责页面、手牌录入、摸牌独立槽、听口拆解、出牌建议、碰杠、撤销和本机存档。
- UIKit 的系统分享菜单负责将下载的 IPA 交给 LCSIgn。
- Foundation URLSession 负责检查 GitHub Releases 和下载 IPA；CryptoKit 验证 SHA-256。
- 完整规则引擎保存在应用内，通过系统 JavaScriptCore 执行现有 `utils/mahjong.js`，避免规则迁移造成偏差；不加载远程脚本。
- 没有 WKWebView、Capacitor 或 HTML 页面运行于 App 内。目录中的预览 HTML 和 PNG 仅是先前的设计稿，未加入 App 资源。
- 牌局数据保存在本机 UserDefaults。联网仅用于主动/启动检查更新和用户触发的 IPA 下载。

系统要求：iOS / iPadOS 26.0 或更高。应用标识：`com.fanxia5280.koudiandian`。

## 首次安装

1. 从本仓库 GitHub Releases 下载文件名带 `unsigned.ipa` 的安装包。
2. 使用 iOS 系统分享菜单将 IPA 导入 LCSIgn（或先保存到“文件”，再从 LCSIgn 导入）。
3. 在 LCSIgn 中选择自己的证书和描述文件，签名后安装。
4. 若系统要求，按系统提示信任对应证书或启用开发者模式。

CI 不需要签名证书、Apple ID 或开发者团队资料。产物必须经你的签名工具重新签名才能在真机安装。

## 手机云更新

打开 App 后自动检查一次，也可以点顶部刷新或“更新 → 检查更新”。发现更高版本时：

1. 点“下载并分享到 LCSIgn”。
2. App 下载最新版 Release 中的 IPA，并使用同一 Release 的 `.ipa.sha256` 文件校验。
3. 校验通过才打开系统分享菜单；选择 LCSIgn，再由你确认签名和安装。

若分享菜单未列出 LCSIgn，可先保存到“文件”，再在 LCSIgn 导入。覆盖安装时请保持签名工具中的应用标识等设置一致，以便保留本机存档。App 不静默替换自身。

云端没有 Release、网络不可达、附件缺失或校验失败时会提示；不影响离线牌局功能。检查的是最新正式 Release，版本按 `MAJOR.MINOR.PATCH` 比较，不以同版本 build 号触发更新。

## 本地验证

在仓库根目录执行：

```sh
node tests/mahjong.test.js
python3 mahjongiOS/scripts/validate-native.py
```

第二个检查核对 34 张原生牌面与源图片、规则引擎同步、图标与隐私清单。它不替代 Xcode 编译。

macOS 安装 Xcode（含 iOS 26 SDK）和 XcodeGen 后执行：

```sh
brew install xcodegen
bash mahjongiOS/scripts/test-native.sh
bash mahjongiOS/scripts/build-unsigned-ipa.sh
```

模拟器测试使用独立 UserDefaults 存储，验证规则桥接、手牌流程和碰杠等状态。测试结果与实际原生启动截图保存在 `mahjongiOS/dist/`。打包脚本生成未签名 IPA 与 SHA-256 文件，并验证归档中的规则引擎、34 张牌面、版本和签名状态。

## GitHub CI 与发布

`.github/workflows/ios.yml` 使用 macOS runner：

1. 运行现有算法回归和原生模拟器 XCTest。
2. 上传 XCTest 结果与原生启动截图。
3. 归档 iPhone/iPad App，生成未签名 IPA 与 SHA-256 文件。
4. 普通 `main` 推送上传 Actions artifact；`v*` 标签额外发布 GitHub Release，供手机更新检查读取。

本次 Liquid Glass 重设计标签为 `v1.0.1`。以后更新时，先修改 `ios/project.yml` 中的 `MARKETING_VERSION` 和本目录的发布说明，再提交与推送。例如下一个版本：

```sh
git add mahjongiOS .github/workflows/ios.yml
git commit -m "Release native iOS version 1.0.2"
git push origin main
git tag v1.0.2
git push origin v1.0.2
```

标签必须与 `MARKETING_VERSION` 一致。每个正式版本仅发布一组 IPA 与校验文件；已公开 Release 的安装包保持不变，修改程序应递增版本。CI 重跑可恢复未完成的 draft；已发布版本跳过重复发布。请在 Actions 和 Releases 确认实际成功结果后分享安装包。
