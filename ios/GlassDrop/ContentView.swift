import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import QuickLook

struct ContentView: View {
    @Bindable var store: TransferStore
    @Bindable var updates: UpdateStore
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        TabView(selection: $store.selectedTab) {
            Tab("传输", systemImage: "arrow.up.arrow.down", value: 0) {
                NavigationStack { TransferView(store: store) }
            }
            Tab("连接", systemImage: "link", value: 1) {
                NavigationStack { ConnectionView(store: store) }
            }
            Tab("设置", systemImage: "gearshape", value: 2) {
                NavigationStack { SettingsView(updates: updates) }
            }
            .badge(updates.hasUpdate ? 1 : 0)
        }
        .tint(.blue)
        .task { await store.start() }
        .task(id: scenePhase == .background) {
            guard scenePhase != .background else { return }
            await updates.runAutomaticChecks()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                store.onSceneChange(active: true)
            } else if phase == .background {
                store.onSceneChange(active: false)
            }
        }
        .onChange(of: store.transfers.contains(where: { $0.canCancel })) { _, active in
            UIApplication.shared.isIdleTimerDisabled = active
        }
        .alert("GlassDrop", isPresented: Binding(get: { store.errorMessage != nil }, set: { if !$0 { store.errorMessage = nil } })) {
            Button("知道了", role: .cancel) { store.errorMessage = nil }
        } message: { Text(store.errorMessage ?? "") }
    }
}

private struct GlassBackground: View {
    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Color(uiColor: .systemGroupedBackground)
                Circle().fill(.blue.opacity(0.20)).frame(width: 360, height: 360).blur(radius: 60)
                    .offset(x: geometry.size.width * 0.3, y: -120)
                Circle().fill(.cyan.opacity(0.18)).frame(width: 300, height: 300).blur(radius: 50)
                    .offset(x: -geometry.size.width * 0.5, y: geometry.size.height * 0.3)
                Circle().fill(.indigo.opacity(0.10)).frame(width: 260, height: 260).blur(radius: 60)
                    .offset(x: geometry.size.width * 0.4, y: geometry.size.height * 0.7)
            }
        }.ignoresSafeArea()
    }
}

private struct GlassCard<Content: View>: View {
    let content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }
    var body: some View {
        content.frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
            .glassEffect(.regular, in: .rect(cornerRadius: 26))
    }
}

private struct TransferView: View {
    @Bindable var store: TransferStore
    @State private var showFileImporter = false
    @State private var photos: [PhotosPickerItem] = []
    @State private var previewURL: URL?

    var body: some View {
        ScrollView {
            GlassEffectContainer(spacing: 20) {
                VStack(alignment: .leading, spacing: 22) {
                    hero
                    actions
                    if !store.remoteFiles.isEmpty {
                        sectionHeading("Windows 待接收", detail: "仅列出电脑上主动选择的文件")
                        ForEach(store.remoteFiles.filter { !["cancelled", "error"].contains($0.state) }) { file in
                            GlassCard {
                                HStack(spacing: 14) {
                                    fileIcon(file.name)
                                    VStack(alignment: .leading, spacing: 5) {
                                        Text(file.name).font(.headline).lineLimit(2)
                                        Text(sizeText(file.size)).font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer(minLength: 4)
                                    Button { store.receive(file) } label: { Image(systemName: "arrow.down") }
                                        .buttonStyle(.glassProminent)
                                        .disabled(!store.connected || file.state == "preparing" || file.state == "error" || receiving(file))
                                        .accessibilityLabel("接收 \(file.name)")
                                }
                            }
                        }
                    }
                    if !store.transfers.isEmpty {
                        sectionHeading("传输记录", detail: "断线后点击重试，可在当前会话继续")
                        ForEach(store.transfers) { item in
                            TransferCard(item: item, pause: { store.pause(item.id) }, cancel: { store.cancel(item.id) },
                                         retry: { store.retry(item.id) }, preview: { previewURL = item.localURL })
                        }
                    }
                    if !store.receivedFiles.isEmpty {
                        sectionHeading("收到的文件", detail: "保存在「文件」App → 我的 iPhone → GlassDrop")
                        GlassCard {
                            VStack(spacing: 16) {
                                ForEach(store.receivedFiles, id: \.self) { url in
                                    HStack {
                                        Button { previewURL = url } label: {
                                            HStack(spacing: 12) {
                                                Image(systemName: "doc.fill").foregroundStyle(.blue)
                                                Text(url.lastPathComponent).lineLimit(1).foregroundStyle(.primary)
                                            }
                                        }.buttonStyle(.plain)
                                        Spacer(minLength: 8)
                                        ShareLink(item: url) { Image(systemName: "square.and.arrow.up") }
                                            .buttonStyle(.glass).accessibilityLabel("分享 \(url.lastPathComponent)")
                                    }
                                }
                            }
                        }
                    }
                    if store.transfers.isEmpty && store.remoteFiles.isEmpty && store.receivedFiles.isEmpty {
                        ContentUnavailableView("让文件轻盈流动", systemImage: "arrow.triangle.2.circlepath",
                            description: Text("配对后，选择文件或照片即可发送。\nWindows 选中的文件会出现在这里。"))
                    }
                    Text("传输时请保持 GlassDrop 在前台。文件直接走局域网 HTTPS，不经过云端。")
                        .font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 4)
                }.padding(20)
            }
        }
        .background { GlassBackground() }
        .navigationTitle("传输")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { Task { await store.refreshRemoteFiles() } } label: {
                    if store.refreshing { ProgressView() } else { Image(systemName: "arrow.clockwise") }
                }.disabled(store.computer == nil || store.refreshing).accessibilityLabel("刷新 Windows 文件")
            }
        }
        .refreshable { await store.refreshRemoteFiles(); store.refreshLocalFiles() }
        .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): Task { await store.importFiles(urls) }
            case .failure(let error): store.errorMessage = friendlyError(error)
            }
        }
        .onChange(of: photos) { _, selection in
            guard !selection.isEmpty else { return }
            Task { await store.importPhotos(selection); photos = [] }
        }
        .quickLookPreview($previewURL)
    }

    private var hero: some View {
        GlassCard {
            HStack(alignment: .top, spacing: 16) {
                Image(systemName: "drop.fill").font(.system(size: 38)).foregroundStyle(.blue.gradient)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 8) {
                    Text("GlassDrop").font(.title2.bold())
                    Label(store.connected ? (store.computer?.name ?? "Windows") : "尚未连接",
                          systemImage: store.connected ? "lock.shield.fill" : "wifi.slash")
                        .font(.subheadline).foregroundStyle(store.connected ? Color.green : Color.secondary)
                    if !store.connected {
                        Button("前往连接") { store.selectedTab = 1 }.font(.subheadline.weight(.semibold))
                    }
                }
                Spacer(minLength: 0)
            }
        }
    }

    private var actions: some View {
        HStack(spacing: 12) {
            Button { showFileImporter = true } label: {
                Label("选择文件", systemImage: "folder").frame(maxWidth: .infinity).padding(.vertical, 8)
            }.buttonStyle(.glassProminent)
            PhotosPicker(selection: $photos, maxSelectionCount: 10, matching: .any(of: [.images, .videos])) {
                Label("照片与视频", systemImage: "photo.on.rectangle").frame(maxWidth: .infinity).padding(.vertical, 8)
            }.buttonStyle(.glass)
        }
        .disabled(!store.connected || store.connectionBusy || store.isImporting)
        .overlay(alignment: .bottom) {
            if store.isImporting { ProgressView("正在导入…").font(.caption).offset(y: 24) }
        }
        .padding(.bottom, store.isImporting ? 24 : 0)
    }

    private func receiving(_ file: RemoteFile) -> Bool {
        store.transfers.contains { $0.remoteID == file.id && $0.computerID == store.computer?.id && $0.direction == .receiving && $0.phase != .failed && $0.phase != .cancelled }
    }
}

private struct TransferCard: View {
    let item: TransferItem
    let pause: () -> Void
    let cancel: () -> Void
    let retry: () -> Void
    let preview: () -> Void
    var body: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    Image(systemName: item.direction == .sending ? "arrow.up.circle.fill" : "arrow.down.circle.fill")
                        .font(.title2).foregroundStyle(item.direction == .sending ? .blue : .teal)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.name).font(.headline).lineLimit(2)
                        Text("\(item.direction == .sending ? "发送" : "接收") · \(item.phase.title)")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 2)
                    if item.phase == .completed { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
                }
                if item.phase != .cancelled {
                    ProgressView(value: item.progress)
                        .accessibilityLabel("文件传输进度")
                    HStack {
                        Text("\(sizeText(item.transferred)) / \(sizeText(item.size))")
                        Spacer()
                        if item.speedBytesPerSecond > 0 && item.phase == .transferring {
                            Text("\(sizeText(UInt64(min(item.speedBytesPerSecond, Double(UInt64.max / 2))))) / 秒")
                        }
                    }.font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                if !item.message.isEmpty { Text(item.message).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
                HStack {
                    if item.canCancel {
                        Button("暂停", action: pause).buttonStyle(.glass)
                        Button("取消", role: .destructive, action: cancel).buttonStyle(.glass)
                    }
                    if item.canRetry { Button("重试 / 继续", action: retry).buttonStyle(.glassProminent) }
                    if item.acknowledgementPending { Button("重发收到确认", action: retry).buttonStyle(.glass) }
                    if item.phase == .paused || item.phase == .failed {
                        Button("取消", role: .destructive, action: cancel).buttonStyle(.glass)
                    }
                    if item.phase == .completed, item.direction == .receiving, let url = item.localURL {
                        Button("预览", action: preview).buttonStyle(.glass)
                        ShareLink(item: url) { Label("分享", systemImage: "square.and.arrow.up") }.buttonStyle(.glass)
                    }
                }.font(.subheadline)
            }
        }
    }
}

private struct ConnectionView: View {
    @Bindable var store: TransferStore
    @State private var showForget = false
    @FocusState private var focusedField: InputField?

    private enum InputField: Hashable {
        case host, port, pairingCode, deviceName
    }

    var body: some View {
        ScrollView {
            GlassEffectContainer(spacing: 20) {
                VStack(alignment: .leading, spacing: 22) {
                    GlassCard {
                        VStack(alignment: .leading, spacing: 14) {
                            Label("同一网络，直接连接", systemImage: "network").font(.title3.bold())
                            Text("Windows 用网线、iPhone 用 Wi-Fi 可以互传，只需处于互通的局域网。访客 Wi-Fi 和 AP 隔离可能阻止连接。")
                                .font(.subheadline).foregroundStyle(.secondary)
                            Label(store.connectionMessage, systemImage: store.connected ? "checkmark.shield" : "info.circle")
                                .font(.footnote).foregroundStyle(store.connected ? Color.green : Color.secondary)
                        }
                    }
                    if let computer = store.computer {
                        GlassCard {
                            VStack(alignment: .leading, spacing: 14) {
                                Label(computer.name, systemImage: "desktopcomputer").font(.title3.bold())
                                Text("已保存在 Keychain 中的可信设备").font(.caption).foregroundStyle(.secondary)
                                addressInputs
                                Button {
                                    focusedField = nil
                                    Task { await store.updateAddressAndReconnect() }
                                } label: {
                                    Label(store.connectionBusy ? "正在连接…" : "连接 / 更新 IP", systemImage: "link")
                                        .frame(maxWidth: .infinity)
                                }.buttonStyle(.glassProminent).disabled(store.connectionBusy)
                                Text("路由器更换 IP 后可以在这里修改地址；证书指纹仍须完全匹配。")
                                    .font(.caption).foregroundStyle(.secondary)
                                DisclosureGroup("已固定的证书 SHA-256") {
                                    Text(groupFingerprint(computer.certificateSHA256)).font(.system(.caption, design: .monospaced))
                                        .textSelection(.enabled).padding(.top, 8)
                                }.font(.subheadline)
                                Button("撤销配对并删除信任", role: .destructive) { showForget = true }
                                    .font(.subheadline).disabled(store.connectionBusy)
                            }
                        }
                    } else {
                        GlassCard {
                            VStack(alignment: .leading, spacing: 16) {
                                Text("1. 输入 Windows 地址").font(.headline)
                                addressInputs
                                Button {
                                    focusedField = nil
                                    Task { await store.inspectCertificate() }
                                } label: {
                                    HStack {
                                        if store.connectionBusy { ProgressView() }
                                        Text(store.connectionBusy ? "正在连接…" : "获取证书指纹")
                                    }.frame(maxWidth: .infinity)
                                }.buttonStyle(.glassProminent).disabled(store.connectionBusy)
                            }
                        }
                        if let candidate = store.candidate {
                            GlassCard {
                                VStack(alignment: .leading, spacing: 16) {
                                    Label("2. 核对 Windows 指纹", systemImage: "lock.shield").font(.headline)
                                    Text(candidate.groupedFingerprint)
                                        .font(.system(.body, design: .monospaced)).textSelection(.enabled)
                                        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                                        .background(.primary.opacity(0.05), in: .rect(cornerRadius: 14))
                                    Text("请与 Windows 界面显示的完整 SHA-256 逐组比较。指纹不同请停止连接。此时尚未信任证书，也没有发送配对码。")
                                        .font(.caption).foregroundStyle(.secondary)
                                    Toggle("我已在 Windows 上核对，完整指纹一致", isOn: $store.certificateConfirmed)
                                        .font(.subheadline)
                                }
                            }
                            GlassCard {
                                VStack(alignment: .leading, spacing: 16) {
                                    Text("3. 输入配对码").font(.headline)
                                    connectionInput("配对码", systemImage: "key", field: .pairingCode) {
                                        TextField("6 位数字", text: $store.pairingCode)
                                            .keyboardType(.numberPad).textContentType(.oneTimeCode)
                                            .font(.title2.monospacedDigit()).textFieldStyle(.plain)
                                            .focused($focusedField, equals: .pairingCode)
                                            .accessibilityLabel("配对码")
                                    }
                                    .disabled(store.connectionBusy)
                                    connectionInput("本机名称", systemImage: "iphone", field: .deviceName) {
                                        TextField("例如 我的 iPhone", text: $store.deviceName)
                                            .font(.body).textFieldStyle(.plain)
                                            .submitLabel(.done)
                                            .focused($focusedField, equals: .deviceName)
                                            .onSubmit { focusedField = nil }
                                            .accessibilityLabel("本机名称")
                                    }
                                    .disabled(store.connectionBusy)
                                    Button {
                                        focusedField = nil
                                        Task { await store.pair() }
                                    } label: {
                                        Label(store.connectionBusy ? "等待 Windows 确认…" : "请求安全配对", systemImage: "checkmark.shield")
                                            .frame(maxWidth: .infinity)
                                    }.buttonStyle(.glassProminent)
                                        .disabled(!store.certificateConfirmed || store.pairingCode.count != 6 || store.connectionBusy)
                                    Text("随后请在 Windows 上点击允许。配对请求最长等待约一分钟。")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    GlassCard {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("连接提示").font(.headline)
                            Text("• 在 Windows 防火墙中允许 GlassDrop 访问专用网络；通知关闭时可能不会弹窗。\n• 在 iPhone「设置 → 隐私与安全性 → 本地网络」中允许 GlassDrop。\n• 使用 Windows 当前显示的 IPv4 地址和端口。")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }.padding(20)
            }
        }
        .background { GlassBackground() }
        .navigationTitle("连接")
        .scrollDismissesKeyboard(.interactively)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("完成") { focusedField = nil }
                    .fontWeight(.semibold)
            }
        }
        .onChange(of: store.connectionBusy) { _, busy in
            if busy { focusedField = nil }
        }
        .onDisappear { focusedField = nil }
        .confirmationDialog("撤销与 Windows 的配对？", isPresented: $showForget, titleVisibility: .visible) {
            Button("撤销并删除", role: .destructive) { Task { await store.forgetComputer(revoke: true) } }
            Button("仅删除本机记录", role: .destructive) { Task { await store.forgetComputer(revoke: false) } }
            Button("取消", role: .cancel) {}
        } message: { Text("撤销会通知 Windows。Windows 离线时，请之后在电脑上也删除此设备。正在进行的传输将暂停。") }
    }

    private var addressInputs: some View {
        VStack(alignment: .leading, spacing: 12) {
            connectionInput("Windows 地址", systemImage: "desktopcomputer", field: .host) {
                TextField("例如 192.168.1.8", text: $store.hostInput)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .font(.body.monospaced()).textFieldStyle(.plain)
                    .submitLabel(.next)
                    .focused($focusedField, equals: .host)
                    .onSubmit { focusedField = .port }
                    .accessibilityLabel("Windows 地址")
                    .accessibilityHint("可输入 IPv4 地址，或粘贴包含端口的地址")
            }
            connectionInput("端口", systemImage: "number", field: .port) {
                TextField("39875", text: $store.portInput)
                    .keyboardType(.numberPad)
                    .font(.body.monospacedDigit()).textFieldStyle(.plain)
                    .focused($focusedField, equals: .port)
                    .accessibilityLabel("端口")
                    .accessibilityHint("默认 39875，可按 Windows 显示的端口修改")
            }
            Text("可直接粘贴 IP:端口。端口默认 39875，也可修改。")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 4)
        }.disabled(store.connectionBusy)
    }

    private func connectionInput<Content: View>(
        _ title: String,
        systemImage: String,
        field: InputField,
        @ViewBuilder content: () -> Content
    ) -> some View {
        let isFocused = focusedField == field
        return VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: systemImage)
                .font(.caption.weight(.semibold))
                .foregroundStyle(isFocused ? Color.accentColor : Color.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityHidden(true)
            content()
                .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.background.opacity(isFocused ? 0.8 : 0.55), in: .rect(cornerRadius: 18))
        .overlay {
            RoundedRectangle(cornerRadius: 18)
                .strokeBorder(isFocused ? Color.accentColor.opacity(0.8) : Color.primary.opacity(0.07),
                              lineWidth: isFocused ? 1.5 : 1)
                .allowsHitTesting(false)
        }
        .contentShape(.rect(cornerRadius: 18))
        .simultaneousGesture(TapGesture().onEnded { focusedField = field })
        .animation(.easeInOut(duration: 0.15), value: isFocused)
    }
}

private struct SettingsView: View {
    @Bindable var updates: UpdateStore
    var body: some View {
        ScrollView {
            GlassEffectContainer(spacing: 20) {
                VStack(alignment: .leading, spacing: 22) {
                    GlassCard {
                        VStack(alignment: .leading, spacing: 14) {
                            Label("GlassDrop", systemImage: "drop.fill").font(.title2.bold()).foregroundStyle(.blue)
                            Text("版本 \(updates.currentVersion)（\(updates.currentBuild)）").font(.subheadline)
                            Text("原生 Liquid Glass · 局域网 HTTPS · 双向传输")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    GlassCard {
                        VStack(alignment: .leading, spacing: 16) {
                            Label("云端更新", systemImage: "arrow.down.circle").font(.headline)
                            TextField("GitHub 账户 / 组织", text: $updates.owner)
                                .textInputAutocapitalization(.never).autocorrectionDisabled().textFieldStyle(.roundedBorder)
                            TextField("仓库名，例如 GlassDrop", text: $updates.repository)
                                .textInputAutocapitalization(.never).autocorrectionDisabled().textFieldStyle(.roundedBorder)
                            Toggle("启动时自动检查更新", isOn: $updates.automatic)
                            Text("每次启动检查正式版；持续使用时，每 12 小时在前台复查。")
                                .font(.caption).foregroundStyle(.secondary)
                            HStack {
                                Button("保存设置") { updates.saveConfiguration() }.buttonStyle(.glass)
                                Button { Task { await updates.check() } } label: {
                                    if updates.checking { ProgressView() } else { Text("立即检查") }
                                }.buttonStyle(.glassProminent)
                            }
                            Text(updates.message).font(.footnote).foregroundStyle(updates.hasUpdate ? Color.blue : Color.secondary)
                            if let date = updates.lastChecked {
                                Text("上次检查：\(date.formatted(date: .abbreviated, time: .shortened))")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Text("仅访问公开 GitHub Releases，不上传文件、配对信息或设备信息。构建时可预置仓库，也可在此修改。")
                                .font(.caption).foregroundStyle(.secondary)
                        }.disabled(updates.checking)
                    }
                    if let release = updates.latest {
                        GlassCard {
                            VStack(alignment: .leading, spacing: 14) {
                                Label(release.name ?? release.tag_name, systemImage: updates.hasUpdate ? "sparkles" : "checkmark.seal")
                                    .font(.headline)
                                if let body = release.body, !body.isEmpty {
                                    Text(body).font(.subheadline).textSelection(.enabled)
                                }
                                if let url = updates.releaseURL(release) {
                                    Link(destination: url) { Label("打开 GitHub 发布页", systemImage: "safari") }.buttonStyle(.glassProminent)
                                }
                                ForEach(release.ipaAssets) { asset in
                                    if let url = updates.assetURL(asset) {
                                        Link(destination: url) {
                                            Label("\(asset.name) · \(sizeText(asset.size))", systemImage: "arrow.down.doc")
                                                .lineLimit(2)
                                        }.buttonStyle(.glass)
                                    }
                                }
                                Text("下载新版 IPA 后，使用你自己的签名工具重新签名并安装。iOS 不支持由本应用直接自更新或自动安装 IPA。")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    GlassCard {
                        VStack(alignment: .leading, spacing: 12) {
                            Label("文件与隐私", systemImage: "hand.raised").font(.headline)
                            Text("收到的文件保存在「文件」App → 我的 iPhone → GlassDrop → 收到的文件。可预览、分享或使用「文件」App 管理。")
                            Text("证书指纹和访问令牌保存在本机 Keychain。传输内容只在 iPhone 与 Windows 间流动。应用不会申请照片库的完整访问权限，照片由系统选择器授权。")
                            Text("请在传输时保持前台和屏幕解锁。应用进入后台会暂停当前传输；回来后可在同一会话内继续。")
                        }.font(.footnote).foregroundStyle(.secondary)
                    }
                }.padding(20)
            }
        }
        .background { GlassBackground() }
        .navigationTitle("设置")
    }
}

@MainActor
private func sectionHeading(_ title: String, detail: String) -> some View {
    VStack(alignment: .leading, spacing: 5) {
        Text(title).font(.title3.bold())
        Text(detail).font(.caption).foregroundStyle(.secondary)
    }.padding(.horizontal, 4)
}

@MainActor
private func fileIcon(_ name: String) -> some View {
    let suffix = (name as NSString).pathExtension.lowercased()
    let image: String = switch suffix {
    case "jpg", "jpeg", "png", "heic", "gif", "webp": "photo.fill"
    case "mov", "mp4", "mkv": "video.fill"
    case "zip", "7z", "rar": "archivebox.fill"
    case "pdf": "doc.richtext.fill"
    default: "doc.fill"
    }
    return Image(systemName: image).font(.title2).foregroundStyle(.blue)
        .frame(width: 44, height: 48).background(.blue.opacity(0.08), in: .rect(cornerRadius: 12))
        .accessibilityHidden(true)
}

private func groupFingerprint(_ input: String) -> String {
    stride(from: 0, to: input.count, by: 4).map { start in
        let a = input.index(input.startIndex, offsetBy: start)
        return String(input[a..<input.index(a, offsetBy: min(4, input.count - start))]).uppercased()
    }.joined(separator: " ")
}
