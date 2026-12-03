import CryptoKit
import Foundation
import SwiftUI

struct TileToken: Codable, Hashable, Identifiable {
    var id: UUID = UUID()
    var code: Int
}

struct OpenMeld: Codable, Identifiable, Hashable {
    var id: UUID = UUID()
    var type: String
    var code: Int
    var codes: [Int]

    var title: String {
        switch type {
        case "peng": return "碰"
        case "mingKong": return "明杠"
        case "anKong": return "暗杠"
        case "addedKong": return "加杠"
        default: return "副露"
        }
    }
}

private struct SavedTable: Codable {
    var hand: [TileToken] = []
    var draw: TileToken?
    var discards: [TileToken] = []
    var melds: [OpenMeld] = []
    var awaitingSupplement = false
    var callNeedsDiscard = false
    var drawIsSupplement: Bool?
}

struct GitHubRelease: Decodable, Identifiable {
    var tagName: String
    var name: String?
    var body: String?
    var publishedAt: String?
    var htmlUrl: URL?
    var assets: [GitHubAsset]
    var id: String { tagName }

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case name, body, assets
        case publishedAt = "published_at"
        case htmlUrl = "html_url"
    }
}

struct GitHubAsset: Decodable, Identifiable {
    var id: Int
    var name: String
    var size: Int
    var browserDownloadURL: URL
    enum CodingKeys: String, CodingKey {
        case id, name, size
        case browserDownloadURL = "browser_download_url"
    }
}

struct SharedIPA: Identifiable {
    var id = UUID()
    var url: URL
}

@MainActor
final class MahjongStore: ObservableObject {
    @Published private(set) var hand: [TileToken] = []
    @Published private(set) var draw: TileToken?
    @Published private(set) var discards: [TileToken] = []
    @Published private(set) var melds: [OpenMeld] = []
    @Published private(set) var awaitingSupplement = false
    @Published private(set) var drawIsSupplement = false
    @Published private(set) var callNeedsDiscard = false
    @Published private(set) var selectedTileID: UUID?

    @Published private(set) var phase: Phase = .input
    @Published private(set) var waits: [WaitDetail] = []
    @Published private(set) var advice: [DiscardAdvice] = []
    @Published private(set) var winPatterns: [WinPattern] = []
    @Published private(set) var shanten = 0
    @Published private(set) var message = "先录入当前门前手牌"

    @Published var updateMessage = "点击检查 GitHub 上的最新发布。"
    @Published private(set) var latestRelease: GitHubRelease?
    @Published private(set) var updateAvailable = false
    @Published private(set) var isCheckingUpdate = false
    @Published private(set) var isDownloadingIPA = false
    @Published var sharedIPA: SharedIPA?

    private let core: MahjongCore
    private let defaults: UserDefaults
    private let defaultsKey = "koudiandian.ios.table.v1"
    private var undoState: SavedTable?
    private(set) var version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
    private(set) var buildNumber = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"

    enum Phase: Equatable { case input, waiting, ting, win, advice, discardAfterPeng, supplement, error }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        do { core = try MahjongCore() }
        catch { fatalError("Unable to load the bundled Mahjong rules: \(error)") }
        if let data = defaults.data(forKey: defaultsKey), let saved = try? JSONDecoder().decode(SavedTable.self, from: data) {
            hand = saved.hand; draw = saved.draw; discards = saved.discards; melds = saved.melds
            awaitingSupplement = saved.awaitingSupplement; callNeedsDiscard = saved.callNeedsDiscard
            drawIsSupplement = saved.drawIsSupplement ?? false
        }
        refresh()
    }

    var baseCount: Int { 13 - 3 * melds.count }
    var appVersion: String { "\(version) (\(buildNumber))" }
    var activeWaitCount: Int { waits.reduce(0) { $0 + max(0, $1.remaining) } }
    var canUndo: Bool { undoState != nil }

    func tileName(_ code: Int) -> String { core.name(of: code) }

    func canPick(_ code: Int) -> Bool {
        guard (0..<34).contains(code), !callNeedsDiscard else { return false }
        if hand.count > baseCount + (callNeedsDiscard ? 1 : 0) { return false }
        if awaitingSupplement && draw != nil { return false }
        let visible = knownCounts(includeDraw: false)[code]
        return visible < 4
    }

    func pick(_ code: Int) {
        guard canPick(code) else { return }
        let token = TileToken(code: code)
        selectedTileID = nil
        if awaitingSupplement {
            draw = token
            drawIsSupplement = true
            awaitingSupplement = false
        } else if hand.count < baseCount {
            hand.append(token)
        } else if hand.count == baseCount {
            draw = token
        } else {
            return
        }
        persistAndRefresh()
    }

    func clearDraw() {
        guard draw != nil else { return }
        draw = nil
        awaitingSupplement = drawIsSupplement
        drawIsSupplement = false
        selectedTileID = nil
        persistAndRefresh()
    }

    func removeHandTile(_ tile: TileToken) {
        guard draw == nil, !callNeedsDiscard, let index = hand.firstIndex(where: { $0.id == tile.id }) else { return }
        hand.remove(at: index)
        persistAndRefresh()
    }

    func selectTile(_ tile: TileToken) {
        guard draw != nil || callNeedsDiscard else { removeHandTile(tile); return }
        selectedTileID = selectedTileID == tile.id ? nil : tile.id
    }

    func selectSuggestedDiscard(_ code: Int) {
        if let tile = hand.first(where: { $0.code == code }) { selectedTileID = tile.id }
        else if draw?.code == code { selectedTileID = draw?.id }
    }

    func confirmDiscard() {
        guard let selected = selectedToken else { return }
        guard hand.count >= baseCount, (draw != nil || callNeedsDiscard) else { return }
        undoState = currentSavedTable()
        if draw?.id == selected.id {
            discards.append(selected)
            draw = nil
        } else if let index = hand.firstIndex(where: { $0.id == selected.id }) {
            let discarded = hand.remove(at: index)
            discards.append(discarded)
            if let draw { hand.append(draw); self.draw = nil }
        } else { return }
        selectedTileID = nil
        drawIsSupplement = false
        callNeedsDiscard = false
        persistAndRefresh(invalidateUndo: false)
    }

    func undoDiscard() {
        guard let undoState else { return }
        apply(undoState)
        self.undoState = nil
        persistAndRefresh()
    }

    func clearTable() {
        hand = []; draw = nil; discards = []; melds = []
        awaitingSupplement = false; drawIsSupplement = false; callNeedsDiscard = false; selectedTileID = nil; undoState = nil
        persistAndRefresh()
    }

    var meldOptions: [String] {
        guard !awaitingSupplement, !callNeedsDiscard, hand.count == baseCount else { return [] }
        let counts = countCodes(hand.map(\.code))
        let visible = visibleCounts()
        var result: [String] = []
        if let draw {
            if melds.contains(where: { $0.type == "peng" && $0.code == draw.code }) {
                result.append("addedKong:\(draw.code)")
            }
            if melds.count < 4 {
                for code in 0..<34 {
                    let held = counts[code] + (draw.code == code ? 1 : 0)
                    if held == 4 && held + visible[code] <= 4 { result.append("anKong:\(code)") }
                }
            }
            return result
        }
        guard melds.count < 4 else { return [] }
        for code in 0..<34 {
            if counts[code] >= 2 && counts[code] + visible[code] + 1 <= 4 { result.append("peng:\(code)") }
            if counts[code] >= 3 && counts[code] + visible[code] + 1 <= 4 { result.append("mingKong:\(code)") }
        }
        return result
    }

    func applyMeld(_ action: String) {
        let resolved = action == "addedKong" ? draw.map { "addedKong:\($0.code)" } ?? action : action
        guard meldOptions.contains(resolved) else { return }
        let parts = resolved.split(separator: ":")
        guard parts.count == 2, let code = Int(parts[1]) else { return }
        let type = String(parts[0])
        if type == "addedKong" {
            guard let draw, let index = melds.firstIndex(where: { $0.type == "peng" && $0.code == code }) else { return }
            melds[index].type = "addedKong"; melds[index].codes.append(draw.code)
            self.draw = nil; drawIsSupplement = false; awaitingSupplement = true; selectedTileID = nil
            persistAndRefresh(); return
        }
        let usesDraw = type == "anKong" && draw?.code == code
        let needed = type == "peng" ? 2 : type == "mingKong" ? 3 : usesDraw ? 3 : 4
        for _ in 0..<needed { if let index = hand.firstIndex(where: { $0.code == code }) { hand.remove(at: index) } }
        if type == "anKong", let draw {
            if !usesDraw { hand.append(draw) }
            self.draw = nil
        }
        let exposedCount = type == "peng" ? 3 : 4
        melds.append(OpenMeld(type: type, code: code, codes: Array(repeating: code, count: exposedCount)))
        callNeedsDiscard = type == "peng"
        awaitingSupplement = type != "peng"
        drawIsSupplement = false
        selectedTileID = nil
        persistAndRefresh()
    }

    func checkForUpdates() async {
        guard !isCheckingUpdate, !isDownloadingIPA else { return }
        isCheckingUpdate = true; updateMessage = "正在连接 GitHub Releases…"
        defer { isCheckingUpdate = false }
        guard let url = URL(string: "https://api.github.com/repos/FanXia5280/10akqaz/releases/latest") else {
            updateMessage = "更新地址无效。"; return
        }
        var request = URLRequest(url: url)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("KouDianDian-iOS", forHTTPHeaderField: "User-Agent")
        request.cachePolicy = .reloadIgnoringLocalCacheData
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw UpdateError.invalidResponse }
            if http.statusCode == 404 {
                latestRelease = nil; updateAvailable = false
                updateMessage = "云端还没有 iOS 发布包。首次 CI 发布后，这里会显示更新。"
                return
            }
            guard (200..<300).contains(http.statusCode) else { throw UpdateError.http(http.statusCode) }
            let release = try JSONDecoder().decode(GitHubRelease.self, from: data)
            latestRelease = release
            updateAvailable = Self.isNewerVersion(release.tagName, than: version)
            if updateAvailable {
                let ipa = release.assets.first { $0.name.lowercased().hasSuffix(".ipa") }
                updateMessage = "发现新版本 \(release.name ?? release.tagName)" + (ipa.map { " · \(Self.fileSize($0.size)) IPA" } ?? " · 暂无 IPA 附件")
            } else {
                updateMessage = "当前 v\(version)（\(buildNumber)）已是最新版本。"
            }
        } catch {
            updateMessage = "检查更新失败，请检查网络后重试。"
            NSLog("Update check error: %@", String(describing: error))
        }
    }

    func downloadLatestIPA() async {
        guard !isDownloadingIPA, let release = latestRelease,
              let asset = release.assets.first(where: { $0.name.lowercased().hasSuffix(".ipa") }) else {
            updateMessage = "最新发布没有 IPA 附件。"; return
        }
        sharedIPA = nil
        isDownloadingIPA = true; updateMessage = "正在下载 \(asset.name)…"
        defer { isDownloadingIPA = false }
        do {
            var request = URLRequest(url: asset.browserDownloadURL)
            request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
            request.cachePolicy = .reloadIgnoringLocalCacheData
            let (temporary, response) = try await URLSession.shared.download(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                throw UpdateError.downloadFailed
            }
            let cache = try FileManager.default.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            let folder = cache.appendingPathComponent("MahjongUpdates", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let safeName = asset.name.replacingOccurrences(of: "[^A-Za-z0-9._-]", with: "_", options: .regularExpression)
            let destination = folder.appendingPathComponent(safeName)
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: temporary, to: destination)
            guard let checksumAsset = release.assets.first(where: { $0.name == asset.name + ".sha256" }) else {
                try? FileManager.default.removeItem(at: destination)
                throw UpdateError.missingChecksum
            }
            let (checksumData, checksumResponse) = try await URLSession.shared.data(from: checksumAsset.browserDownloadURL)
            guard let checksumHTTP = checksumResponse as? HTTPURLResponse, (200..<300).contains(checksumHTTP.statusCode),
                  let expected = String(data: checksumData, encoding: .utf8)?.split(whereSeparator: \.isWhitespace).first?.lowercased() else {
                try? FileManager.default.removeItem(at: destination)
                throw UpdateError.missingChecksum
            }
            let actual = SHA256.hash(data: try Data(contentsOf: destination, options: .mappedIfSafe)).map { String(format: "%02x", $0) }.joined()
            guard expected == actual else {
                try? FileManager.default.removeItem(at: destination)
                throw UpdateError.checksumMismatch
            }
            sharedIPA = SharedIPA(url: destination)
            updateMessage = "下载与 SHA-256 校验完成。请在系统分享菜单选择 LCSIgn，确认签名并安装。"
        } catch {
            switch error {
            case UpdateError.missingChecksum:
                updateMessage = "发布包缺少有效的 SHA-256 校验文件，请稍后重试。"
            case UpdateError.checksumMismatch:
                updateMessage = "IPA 校验未通过，文件已删除，请重新下载。"
            default:
                updateMessage = "下载失败，请重试或从 GitHub Releases 手动下载。"
            }
            NSLog("IPA download error: %@", String(describing: error))
        }
    }

    private var selectedToken: TileToken? {
        guard let selectedTileID else { return nil }
        if draw?.id == selectedTileID { return draw }
        return hand.first { $0.id == selectedTileID }
    }

    private func visibleCounts() -> [Int] { countCodes(discards.map(\.code) + melds.flatMap(\.codes)) }
    private func knownCounts(includeDraw: Bool) -> [Int] {
        countCodes(hand.map(\.code) + (includeDraw ? draw.map { [$0.code] } ?? [] : []) + discards.map(\.code) + melds.flatMap(\.codes))
    }
    private func countCodes(_ codes: [Int]) -> [Int] {
        var result = Array(repeating: 0, count: 34)
        for code in codes where (0..<34).contains(code) { result[code] += 1 }
        return result
    }
    private func refresh() {
        waits = []; advice = []; winPatterns = []
        let base = baseCount
        let codes = hand.map(\.code)
        if awaitingSupplement { phase = .supplement; message = "杠后请选择补牌。"; return }
        if callNeedsDiscard {
            phase = .discardAfterPeng
            let visible = visibleCounts()
            advice = core.discardAdvice(codes, visibleCounts: visible, meldCount: melds.count)
            message = "碰牌后多一张，请选择一张打出。"
            return
        }
        guard hand.count == base else {
            phase = .input; message = "还需录入 \(max(0, base - hand.count)) 张门前手牌。"; return
        }
        let visible = visibleCounts()
        waits = core.waits(codes, meldCount: melds.count).map { wait in
            var adjusted = wait; adjusted.remaining -= visible[wait.code]; return adjusted
        }
        if let draw {
            if let win = waits.first(where: { $0.code == draw.code }) {
                phase = .win; winPatterns = win.patterns
                message = "摸到\(core.name(of: draw.code))，符合自摸牌型。"
            } else {
                phase = .advice
                advice = core.discardAdvice(codes + [draw.code], visibleCounts: visible, meldCount: melds.count)
                message = "摸牌后选择建议，再确认打出。"
            }
            return
        }
        if !waits.isEmpty {
            phase = .ting
            let active = waits.filter { $0.remaining > 0 }
            message = active.isEmpty ? "结构听牌，但听口均已见完。" : "听\(waits.count)种 · \(active.reduce(0) { $0 + $1.remaining })张活牌" + (active.contains(where: \.baoTingEligible) ? " · 可报听" : "")
        } else {
            phase = .waiting
            shanten = core.shanten(codes, meldCount: melds.count)
            message = "距听 \(shanten) 步 · 选择本次摸牌继续分析。"
        }
    }

    private func currentSavedTable() -> SavedTable {
        SavedTable(hand: hand, draw: draw, discards: discards, melds: melds, awaitingSupplement: awaitingSupplement, callNeedsDiscard: callNeedsDiscard, drawIsSupplement: drawIsSupplement)
    }
    private func apply(_ saved: SavedTable) {
        hand = saved.hand; draw = saved.draw; discards = saved.discards; melds = saved.melds
        awaitingSupplement = saved.awaitingSupplement; callNeedsDiscard = saved.callNeedsDiscard
        drawIsSupplement = saved.drawIsSupplement ?? false
        selectedTileID = nil
    }
    private func persistAndRefresh(invalidateUndo: Bool = true) {
        if invalidateUndo { undoState = nil }
        refresh()
        if let data = try? JSONEncoder().encode(currentSavedTable()) { defaults.set(data, forKey: defaultsKey) }
    }

    static func isNewerVersion(_ candidate: String, than current: String) -> Bool {
        let newParts = versionNumbers(candidate)
        let oldParts = versionNumbers(current)
        let count = max(newParts.count, oldParts.count)
        for index in 0..<count {
            let newer = index < newParts.count ? newParts[index] : 0
            let installed = index < oldParts.count ? oldParts[index] : 0
            if newer != installed { return newer > installed }
        }
        return false
    }
    private static func versionNumbers(_ value: String) -> [Int] {
        value.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
    }
    private static func fileSize(_ bytes: Int) -> String {
        let mb = Double(bytes) / 1_048_576
        return String(format: "%.1f MB", mb)
    }
    enum UpdateError: Error { case invalidResponse, http(Int), downloadFailed, missingChecksum, checksumMismatch }
}
