import SwiftUI

struct MahjongHomeView: View {
    @EnvironmentObject private var store: MahjongStore
    @State private var waitSelection: WaitDetail?
    @State private var sharing: SharedIPA?
    @State private var activeTab = 0
    @State private var showClearConfirmation = false
    @State private var toastText: String?
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 4), count: 7)

    var body: some View {
        ZStack {
            background
            ScrollViewReader { proxy in
                ScrollView(showsIndicators: false) {
                    VStack(spacing: 14) {
                        header.padding(.top, 7)
                        summaryCard.id(0)
                        handCard
                        analysisCard
                        pickerCard.id(1)
                        updateCard.id(2)
                        footer
                    }
                    .padding(.horizontal, 17)
                    .padding(.top, 8)
                    .padding(.bottom, 18)
                }
                .safeAreaInset(edge: .bottom, spacing: 0) { tabBar }
                .onChange(of: activeTab) { _, tab in withAnimation(.easeInOut(duration: 0.35)) { proxy.scrollTo(tab, anchor: .top) } }
            }
            if let toastText {
                VStack { Spacer(); Text(toastText).font(.system(size: 13, weight: .medium)).foregroundStyle(.white).padding(.horizontal, 18).padding(.vertical, 11).glassEffect(.regular.tint(Design.jade.opacity(0.26)), in: .capsule).padding(.bottom, 98) }
                    .transition(.move(edge: .bottom).combined(with: .opacity)).allowsHitTesting(false)
            }
        }
        .preferredColorScheme(.dark)
        .task { await store.checkForUpdates() }
        .sheet(item: $waitSelection) { wait in WaitDetailSheet(wait: wait) }
        .sheet(item: $sharing) { item in IPAActivitySheet(url: item.url).presentationDetents([.medium, .large]) }
        .onChange(of: store.sharedIPA?.id) { _, _ in sharing = store.sharedIPA }
        .confirmationDialog("清空本局牌面？", isPresented: $showClearConfirmation, titleVisibility: .visible) {
            Button("清空手牌、弃牌和碰杠记录", role: .destructive) { store.clearTable() }
            Button("取消", role: .cancel) {}
        } message: { Text("牌局数据仅保存在此设备。") }
    }

    private var background: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.055, green: 0.22, blue: 0.145), Design.forest, Color(red: 0.022, green: 0.105, blue: 0.071)], startPoint: .topLeading, endPoint: .bottomTrailing)
            RadialGradient(colors: [Design.gold.opacity(0.14), .clear], center: .topTrailing, startRadius: 8, endRadius: 420)
            RadialGradient(colors: [Design.jade.opacity(0.14), .clear], center: .center, startRadius: 5, endRadius: 350)
        }.ignoresSafeArea()
    }

    private var header: some View {
        HStack(spacing: 11) {
            ZStack {
                RoundedRectangle(cornerRadius: 13, style: .continuous).fill(LinearGradient(colors: [Design.gold, Color(red: 0.7, green: 0.55, blue: 0.29)], startPoint: .topLeading, endPoint: .bottomTrailing))
                Text("扣").font(.system(size: 20, weight: .heavy, design: .rounded)).foregroundStyle(Design.forest)
            }.frame(width: 39, height: 39).shadow(color: Design.gold.opacity(0.16), radius: 8, y: 4)
            VStack(alignment: .leading, spacing: 2) {
                Text("扣点点").font(.system(size: 16, weight: .bold, design: .rounded)).tracking(1).foregroundStyle(.white)
                Text("YONGJI · 麻将助手").font(.system(size: 8, weight: .medium)).tracking(1.3).foregroundStyle(Design.textDim)
            }
            Spacer()
            Button { Task { await store.checkForUpdates() } } label: {
                Image(systemName: "arrow.triangle.2.circlepath").font(.system(size: 15, weight: .semibold)).foregroundStyle(Design.gold)
                    .frame(width: 38, height: 38)
                    .glassEffect(.regular.tint(Design.jade.opacity(0.25)).interactive(), in: .circle)
            }.buttonStyle(.plain).accessibilityLabel("检查云端更新")
        }
    }

    private var summaryCard: some View {
        GlassPanel(radius: 23) {
            VStack(alignment: .leading, spacing: 13) {
                HStack {
                    Label("本机牌局 · 不上传数据", systemImage: "circle.inset.filled")
                        .font(.system(size: 10, weight: .medium)).foregroundStyle(Design.textDim)
                    Spacer()
                    Text(statusLabel).font(.system(size: 9, weight: .bold)).foregroundStyle(Design.gold)
                        .padding(.horizontal, 10).padding(.vertical, 5).background(Design.gold.opacity(0.12), in: Capsule()).overlay(Capsule().stroke(Design.gold.opacity(0.25)))
                }
                HStack(alignment: .bottom) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(statusTitle).font(.system(size: 25, weight: .bold, design: .rounded)).foregroundStyle(.white)
                        Text(statusSubtitle).font(.system(size: 10)).foregroundStyle(Design.textDim)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 3) {
                        Text(summaryValue).font(.system(size: 17, weight: .bold, design: .rounded)).foregroundStyle(Design.gold)
                        Text(summaryCaption).font(.system(size: 8)).foregroundStyle(Design.textDim)
                    }
                }
            }.padding(16)
        }
    }

    private var handCard: some View {
        GlassPanel {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    SectionHeading(title: "我的手牌", subtitle: store.melds.isEmpty ? "门前手牌" : "门前手牌 · \(store.melds.count) 副碰杠")
                    Spacer()
                    Text("\(store.hand.count) / \(store.baseCount)").font(.system(size: 10, weight: .semibold, design: .rounded)).foregroundStyle(Design.gold)
                    Button { showClearConfirmation = true } label: {
                        Image(systemName: "arrow.counterclockwise").font(.system(size: 11, weight: .semibold)).foregroundStyle(.white.opacity(0.75)).padding(7).glassEffect(.regular.interactive(), in: .circle)
                    }.accessibilityLabel("清空重选")
                }
                if store.hand.isEmpty {
                    VStack(spacing: 5) {
                        Image(systemName: "rectangle.grid.3x2.fill").font(.system(size: 23)).foregroundStyle(Design.gold.opacity(0.85))
                        Text("点选下方牌面").font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.86))
                        Text("先录入当前\(store.baseCount)张门前手牌").font(.system(size: 9)).foregroundStyle(Design.textDim)
                    }.frame(maxWidth: .infinity).padding(.vertical, 12)
                } else {
                    LazyVGrid(columns: columns, spacing: 8) {
                        ForEach(store.hand) { tile in
                            Button { store.selectTile(tile) } label: { TileFace(code: tile.code, width: 39, selected: store.selectedTileID == tile.id) }
                                .buttonStyle(.plain).accessibilityLabel(store.tileName(tile.code))
                        }
                    }
                }
                if let draw = store.draw {
                    HStack(spacing: 10) {
                        Rectangle().fill(Design.gold.opacity(0.32)).frame(width: 1, height: 48)
                        VStack(alignment: .leading, spacing: 3) { Text(store.drawIsSupplement ? "杠后补牌" : "本次摸牌").font(.system(size: 9, weight: .semibold)).foregroundStyle(Design.gold); Text("点牌选择打出").font(.system(size: 8)).foregroundStyle(Design.textDim) }
                        Button { store.selectTile(draw) } label: { HStack(spacing: 6) { TileFace(code: draw.code, width: 32, selected: store.selectedTileID == draw.id); Text(store.tileName(draw.code)).font(.system(size: 10, weight: .semibold)).foregroundStyle(.white) } }.buttonStyle(.plain)
                        Spacer()
                        Button { store.clearDraw() } label: {
                            Image(systemName: "xmark.circle.fill").font(.system(size: 17)).foregroundStyle(Design.textDim)
                        }.accessibilityLabel("清除本次摸牌")
                    }
                    .padding(.top, 9).overlay(alignment: .top) { Rectangle().fill(.white.opacity(0.1)).frame(height: 0.5) }
                }
                if !store.melds.isEmpty { meldStrip }
                if !store.discards.isEmpty { discardStrip }
            }.padding(14)
        }
    }

    private var meldStrip: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("碰杠记录").font(.system(size: 9, weight: .semibold)).foregroundStyle(Design.textDim)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(store.melds) { meld in
                        HStack(spacing: 3) { Text(meld.title).font(.system(size: 8, weight: .bold)).foregroundStyle(Design.gold); ForEach(Array(meld.codes.enumerated()), id: \.offset) { _, code in TileFace(code: code, width: 24) } }
                            .padding(6).glassEffect(.regular.tint(Design.jade.opacity(0.12)), in: .rect(cornerRadius: 10))
                    }
                }
            }
        }.padding(.top, 4)
    }

    private var discardStrip: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack { Text("本局弃牌").font(.system(size: 9, weight: .semibold)).foregroundStyle(Design.textDim); Spacer(); Text("\(store.discards.count) 张 · 已计入已见牌").font(.system(size: 8)).foregroundStyle(Design.textDim) }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 3), count: 8), spacing: 4) {
                ForEach(store.discards.suffix(32)) { tile in TileFace(code: tile.code, width: 25) }
            }
        }.padding(.top, 5)
    }

    private var analysisCard: some View {
        GlassPanel {
            VStack(alignment: .leading, spacing: 11) {
                HStack { SectionHeading(title: analysisTitle, subtitle: store.message); Spacer(); if store.phase == .ting { Text("\(store.waits.count) 种").font(.system(size: 10, weight: .semibold)).foregroundStyle(Design.gold) } }
                switch store.phase {
                case .ting:
                    VStack(spacing: 6) {
                        ForEach(store.waits) { wait in
                            Button { waitSelection = wait } label: {
                                HStack(spacing: 9) {
                                    TileFace(code: wait.code, width: 29)
                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack(spacing: 5) { Text(wait.name).font(.system(size: 11, weight: .bold)).foregroundStyle(.white); Text(wait.remaining <= 0 ? "已见完" : wait.canDianpao ? "可接炮 · 可自摸" : "只能自摸").font(.system(size: 7, weight: .bold)).foregroundStyle(wait.remaining <= 0 ? Design.textDim : wait.canDianpao ? Design.gold : .white.opacity(0.72)).padding(.horizontal, 6).padding(.vertical, 3).background((wait.canDianpao ? Design.gold : .white).opacity(0.12), in: Capsule()) }
                                        Text(wait.methodReason).font(.system(size: 8)).foregroundStyle(Design.textDim).lineLimit(1)
                                    }
                                    Spacer(minLength: 2)
                                    VStack(alignment: .trailing, spacing: 2) { Text("\(max(0, wait.remaining)) 张").font(.system(size: 9, weight: .semibold)).foregroundStyle(.white); Text("活张").font(.system(size: 7)).foregroundStyle(Design.textDim) }
                                    Image(systemName: "chevron.right").font(.system(size: 8, weight: .semibold)).foregroundStyle(.white.opacity(0.4))
                                }
                                .padding(7).glassEffect(.regular.interactive(), in: .rect(cornerRadius: 12))
                            }.buttonStyle(.plain)
                        }
                    }
                case .win:
                    resultPatternList
                case .advice, .discardAfterPeng:
                    adviceList
                case .waiting:
                    HStack { Text("距听").font(.system(size: 12)).foregroundStyle(Design.textDim); Text("\(store.shanten)").font(.system(size: 26, weight: .bold, design: .rounded)).foregroundStyle(Design.gold); Spacer(); Image(systemName: "hand.tap").foregroundStyle(Design.gold.opacity(0.8)) }
                case .supplement:
                    Label("选一张补牌后继续分析", systemImage: "plus.circle.fill").font(.system(size: 11, weight: .medium)).foregroundStyle(Design.gold)
                case .error:
                    Text(store.message).font(.system(size: 11)).foregroundStyle(.orange)
                case .input:
                    Text(store.message).font(.system(size: 11)).foregroundStyle(Design.textDim)
                }
                if store.draw != nil || store.callNeedsDiscard {
                    HStack {
                        Text(store.selectedTileID == nil ? "请选择要打出的牌" : "已选择一张牌").font(.system(size: 9)).foregroundStyle(Design.textDim)
                        Spacer()
                        Button { store.confirmDiscard() } label: { Label("确认打出", systemImage: "arrow.up.right").font(.system(size: 10, weight: .bold)).foregroundStyle(Design.forest).padding(.horizontal, 13).padding(.vertical, 9).glassEffect(.regular.tint(Design.gold.opacity(0.34)).interactive(), in: .capsule) }
                            .buttonStyle(.plain).disabled(store.selectedTileID == nil).opacity(store.selectedTileID == nil ? 0.48 : 1)
                    }.padding(.top, 2)
                }
                if store.canUndo {
                    Button { store.undoDiscard() } label: { Label("撤销上次出牌", systemImage: "arrow.uturn.backward").font(.system(size: 9, weight: .medium)).foregroundStyle(Design.gold) }
                }
            }.padding(14)
        }
    }

    @ViewBuilder private var resultPatternList: some View {
        ForEach(store.winPatterns) { pattern in
            VStack(alignment: .leading, spacing: 5) {
                Text(pattern.label).font(.system(size: 11, weight: .bold)).foregroundStyle(Design.gold)
                Text(pattern.detail).font(.system(size: 10)).foregroundStyle(.white.opacity(0.88)).fixedSize(horizontal: false, vertical: true)
                if let use = pattern.winUseText { Text(use).font(.system(size: 8)).foregroundStyle(Design.textDim) }
            }.padding(9).frame(maxWidth: .infinity, alignment: .leading).glassEffect(.regular.tint(Design.jade.opacity(0.12)), in: .rect(cornerRadius: 12))
        }
    }

    private var adviceList: some View {
        VStack(spacing: 6) {
            ForEach(Array(store.advice.prefix(7))) { item in
                let index = store.advice.firstIndex(where: { $0.id == item.id }) ?? 0
                let selectedHandCode = store.hand.first(where: { $0.id == store.selectedTileID })?.code
                let isSelected = selectedHandCode == item.tile || (store.draw?.id == store.selectedTileID && store.draw?.code == item.tile)
                Button { store.selectSuggestedDiscard(item.tile) } label: {
                    HStack(spacing: 9) {
                        TileFace(code: item.tile, width: 28, selected: isSelected)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 5) { Text("打 \(store.tileName(item.tile))").font(.system(size: 10, weight: .bold)).foregroundStyle(.white); if index == 0 { Text("推荐").font(.system(size: 7, weight: .bold)).foregroundStyle(Design.forest).padding(.horizontal, 5).padding(.vertical, 3).background(Design.gold, in: Capsule()) } }
                            Text("距听 \(item.shanten) 步 · 进张 \(item.waits.count) 种 · \(item.remainingCount) 张").font(.system(size: 8)).foregroundStyle(Design.textDim)
                        }
                        Spacer()
                        Text("\(item.pointPotential)\n点值").multilineTextAlignment(.trailing).font(.system(size: 8, weight: .semibold)).foregroundStyle(Design.gold)
                    }.padding(7).background(index == 0 ? Design.gold.opacity(0.075) : .white.opacity(0.04), in: RoundedRectangle(cornerRadius: 11))
                }.buttonStyle(.plain)
            }
        }
    }

    private var pickerCard: some View {
        GlassPanel {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeading(title: pickerTitle, subtitle: pickerSubtitle, trailing: "点牌即可")
                ForEach(TileGroup.all) { group in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(group.name).font(.system(size: 9, weight: .bold)).foregroundStyle(Design.gold.opacity(0.9))
                        LazyVGrid(columns: columns, spacing: 7) {
                            ForEach(group.codes, id: \.self) { code in
                                Button { store.pick(code) } label: { TileFace(code: code, width: 36) }
                                    .buttonStyle(.plain).disabled(!store.canPick(code)).opacity(store.canPick(code) ? 1 : 0.29)
                                    .accessibilityLabel("选择\(store.tileName(code))")
                            }
                        }
                    }
                }
                if !store.meldOptions.isEmpty {
                    VStack(alignment: .leading, spacing: 7) {
                        Text("碰杠识别").font(.system(size: 10, weight: .semibold)).foregroundStyle(.white.opacity(0.9))
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 7) {
                                ForEach(store.meldOptions, id: \.self) { option in
                                    Button { store.applyMeld(option) } label: { Text(meldLabel(option)).font(.system(size: 9, weight: .semibold)).foregroundStyle(Design.gold).padding(.horizontal, 10).padding(.vertical, 7).background(Design.gold.opacity(0.1), in: Capsule()).overlay(Capsule().stroke(Design.gold.opacity(0.22))) }
                                }
                            }
                        }
                    }.padding(.top, 4)
                }
            }.padding(14)
        }
    }

    private var updateCard: some View {
        GlassPanel {
            VStack(alignment: .leading, spacing: 11) {
                HStack(alignment: .top) {
                    SectionHeading(title: "云端更新", subtitle: "GitHub Releases · \(store.appVersion)")
                    Spacer(minLength: 5)
                    Image(systemName: "icloud.and.arrow.down").font(.system(size: 18)).foregroundStyle(Design.gold)
                }
                Text(store.updateMessage).font(.system(size: 10)).foregroundStyle(Design.textDim).fixedSize(horizontal: false, vertical: true)
                if let release = store.latestRelease, let notes = release.body, !notes.isEmpty {
                    Text(String(notes.prefix(240))).font(.system(size: 9)).foregroundStyle(.white.opacity(0.68)).lineLimit(4).padding(9).frame(maxWidth: .infinity, alignment: .leading).background(.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 10))
                }
                HStack(spacing: 9) {
                    Button { Task { await store.checkForUpdates() } } label: {
                        Label(store.isCheckingUpdate ? "检查中…" : "检查更新", systemImage: "arrow.triangle.2.circlepath").font(.system(size: 10, weight: .semibold)).foregroundStyle(.white).padding(.horizontal, 13).padding(.vertical, 9).glassEffect(.regular.interactive(), in: .capsule)
                    }.buttonStyle(.plain).disabled(store.isCheckingUpdate || store.isDownloadingIPA)
                    if store.updateAvailable, store.latestRelease?.assets.contains(where: { $0.name.lowercased().hasSuffix(".ipa") }) == true {
                        Button { Task { await store.downloadLatestIPA() } } label: {
                            Label(store.isDownloadingIPA ? "正在下载…" : "下载并分享到 LCSIgn", systemImage: "square.and.arrow.up").font(.system(size: 10, weight: .bold)).foregroundStyle(Design.forest).padding(.horizontal, 13).padding(.vertical, 9).glassEffect(.regular.tint(Design.gold.opacity(0.34)).interactive(), in: .capsule)
                        }.buttonStyle(.plain).disabled(store.isDownloadingIPA)
                    }
                    Spacer(minLength: 0)
                    if let url = store.latestRelease?.htmlUrl { Link(destination: url) { Image(systemName: "arrow.up.right.square").font(.system(size: 13)).foregroundStyle(Design.textDim) } }
                }
                Text("下载的 IPA 通过 iOS 系统分享菜单交给 LCSIgn；签名与安装由你确认。应用不会静默替换自身。")
                    .font(.system(size: 8)).foregroundStyle(Design.textDim.opacity(0.82)).fixedSize(horizontal: false, vertical: true)
            }.padding(14)
        }
    }

    private var tabBar: some View {
        GlassEffectContainer(spacing: 9) {
            HStack(spacing: 8) {
                tabButton(title: "牌局", icon: "suit.spade.fill", index: 0)
                tabButton(title: "选牌", icon: "square.grid.3x3.fill", index: 1)
                tabButton(title: "更新", icon: "arrow.down.circle.fill", index: 2)
            }
            .padding(7)
            .glassEffect(.regular.tint(Design.jade.opacity(0.24)), in: .capsule)
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .padding(.bottom, 5)
    }

    private func tabButton(title: String, icon: String, index: Int) -> some View {
        Button { activeTab = index } label: {
            VStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 15, weight: .semibold))
                Text(title).font(.system(size: 8, weight: .medium))
            }
            .foregroundStyle(activeTab == index ? Design.gold : Design.textDim)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 7)
            .contentShape(Capsule())
            .glassEffect(
                .regular.tint(activeTab == index ? Design.gold.opacity(0.22) : Design.jade.opacity(0.08)).interactive(),
                in: .capsule
            )
        }
        .buttonStyle(.plain)
    }

    private var footer: some View {
        HStack { Text("本地计算 · 牌局仅存于此设备"); Spacer(); Text("v\(store.version)") }
            .font(.system(size: 8)).foregroundStyle(Design.textDim.opacity(0.75)).padding(.horizontal, 2)
    }

    private var statusTitle: String {
        switch store.phase { case .input: return "录入手牌"; case .waiting: return "等待摸牌"; case .ting: return "手牌已听"; case .win: return "本次自摸"; case .advice: return "出牌建议"; case .discardAfterPeng: return "碰后出牌"; case .supplement: return "杠后补牌"; case .error: return "请检查牌面" }
    }
    private var statusLabel: String {
        switch store.phase { case .ting: return "听牌中"; case .win: return "成牌结构"; case .advice, .discardAfterPeng: return "回合分析"; case .waiting: return "未听"; case .supplement: return "补牌阶段"; case .error: return "需检查"; case .input: return "进行中" }
    }
    private var statusSubtitle: String {
        switch store.phase { case .ting: return "听口与来牌用途已分别核对"; case .win: return "自摸牌型已完成拆解"; case .advice, .discardAfterPeng: return "比较有效进张与推荐出牌"; default: return store.message }
    }
    private var summaryValue: String { store.phase == .ting ? "\(store.waits.count) 种" : store.phase == .waiting ? "\(store.shanten) 步" : "\(store.hand.count) 张" }
    private var summaryCaption: String { store.phase == .ting ? "\(store.activeWaitCount) 张活牌" : "门前手牌" }
    private var analysisTitle: String {
        switch store.phase { case .ting: return "听口与胡法"; case .win: return "自摸牌型"; case .advice: return "摸牌后打哪张"; case .discardAfterPeng: return "碰后选择出牌"; case .waiting: return "等待摸牌"; case .supplement: return "杠后补牌"; case .error: return "请检查手牌"; case .input: return "当前牌局" }
    }
    private var pickerTitle: String { store.awaitingSupplement ? "杠后补牌" : store.hand.count < store.baseCount ? "补齐门前手牌" : store.draw == nil ? "选择本次摸牌" : "选择出牌或调整摸牌" }
    private var pickerSubtitle: String { store.awaitingSupplement ? "点选一张补牌" : "万 · 条 · 筒 · 风 · 字" }
    private func meldLabel(_ option: String) -> String {
        let parts = option.split(separator: ":")
        guard parts.count == 2, let code = Int(parts[1]) else { return option }
        let label = parts[0] == "peng" ? "碰" : parts[0] == "mingKong" ? "明杠" : parts[0] == "anKong" ? "暗杠" : "加杠"
        return "\(label) \(store.tileName(code))"
    }
}

private struct TileGroup: Identifiable {
    var name: String
    var codes: [Int]
    var id: String { name }
    static let all = [TileGroup(name: "万", codes: Array(0..<9)), TileGroup(name: "条", codes: Array(9..<18)), TileGroup(name: "筒", codes: Array(18..<27)), TileGroup(name: "风", codes: Array(27..<31)), TileGroup(name: "字", codes: Array(31..<34))]
}

private struct WaitDetailSheet: View {
    let wait: WaitDetail
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 13) {
                    HStack(spacing: 12) {
                        TileFace(code: wait.code, width: 43)
                        VStack(alignment: .leading, spacing: 5) {
                            Text("胡 \(wait.name)").font(.system(size: 18, weight: .bold)).foregroundStyle(.white)
                            Text(wait.remaining <= 0 ? "听口已见完" : "已知最多 \(wait.remaining) 张活牌").font(.system(size: 11)).foregroundStyle(Design.gold)
                            Text(wait.canDianpao ? "可接炮 · 可自摸" : "只能自摸").font(.system(size: 10, weight: .semibold)).foregroundStyle(Design.textDim)
                        }
                        Spacer()
                    }.padding(13).background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 16))
                    Text(wait.methodReason).font(.system(size: 11)).foregroundStyle(Design.textDim)
                    ForEach(wait.patterns) { pattern in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(pattern.label).font(.system(size: 13, weight: .bold)).foregroundStyle(Design.gold)
                            Text(pattern.detail).font(.system(size: 12)).foregroundStyle(.white.opacity(0.9)).fixedSize(horizontal: false, vertical: true)
                            if let use = pattern.winUseText { Text(use).font(.system(size: 10)).foregroundStyle(Design.textDim) }
                            ScrollView(.horizontal, showsIndicators: true) {
                                HStack(spacing: 7) {
                                    ForEach(pattern.groups.indices, id: \.self) { groupIndex in
                                        HStack(spacing: 2) {
                                            ForEach(pattern.groups[groupIndex].indices, id: \.self) { tileIndex in
                                                TileFace(code: pattern.groups[groupIndex][tileIndex], width: 27)
                                            }
                                        }
                                    }
                                    if let pair = pattern.pair {
                                        HStack(spacing: 2) {
                                            ForEach(pair.indices, id: \.self) { tileIndex in TileFace(code: pair[tileIndex], width: 27) }
                                        }
                                    }
                                }.padding(.vertical, 4)
                            }
                        }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 16))
                    }
                }.padding()
            }
            .background(Design.forest.ignoresSafeArea())
            .navigationTitle("听口拆解").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("完成") { dismiss() }.foregroundStyle(Design.gold) } }
        }.presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
    }
}
