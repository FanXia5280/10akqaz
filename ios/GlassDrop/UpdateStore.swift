import Foundation
import Observation

struct GitHubRelease: Codable, Sendable {
    struct Asset: Codable, Identifiable, Sendable {
        let id: Int
        let name: String
        let browser_download_url: String
        let size: UInt64
        let digest: String?
    }
    let tag_name: String
    let name: String?
    let body: String?
    let html_url: String
    let prerelease: Bool
    let draft: Bool
    let published_at: String?
    let assets: [Asset]
    var ipaAssets: [Asset] {
        assets.filter {
            let name = $0.name.lowercased()
            return name.hasPrefix("glassdrop-") && name.hasSuffix(".ipa")
        }
    }
}

private struct StableVersion: Comparable {
    let components: [UInt64]
    init?(_ input: String) {
        let raw = input.hasPrefix("v") || input.hasPrefix("V") ? String(input.dropFirst()) : input
        let piecesBeforeBuild = raw.split(separator: "+", omittingEmptySubsequences: false)
        guard (1...2).contains(piecesBeforeBuild.count), let main = piecesBeforeBuild.first, !main.isEmpty,
              !main.contains("-") else { return nil }
        if piecesBeforeBuild.count == 2 {
            guard !piecesBeforeBuild[1].isEmpty else { return nil }
            let identifiers = piecesBeforeBuild[1].split(separator: ".", omittingEmptySubsequences: false)
            guard identifiers.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") } }) else { return nil }
        }
        let pieces = main.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...3).contains(pieces.count), pieces.allSatisfy({
            !$0.isEmpty && ($0.count == 1 || $0.first != "0") && $0.allSatisfy { $0.isASCII && $0.isNumber }
        }) else { return nil }
        let numbers = pieces.compactMap { UInt64($0) }
        guard numbers.count == pieces.count else { return nil }
        components = numbers + Array(repeating: 0, count: 3 - numbers.count)
    }
    static func < (lhs: Self, rhs: Self) -> Bool {
        for i in 0..<3 {
            if lhs.components[i] != rhs.components[i] { return lhs.components[i] < rhs.components[i] }
        }
        return false
    }
}

@MainActor @Observable
final class UpdateStore {
    var owner: String
    var repository: String
    var automatic: Bool {
        didSet { UserDefaults.standard.set(automatic, forKey: "update.automatic") }
    }
    var checking = false
    var message = "设置 GitHub 仓库后，每次启动会自动检查更新，持续使用时每 12 小时复查。"
    var latest: GitHubRelease?
    var hasUpdate = false
    var lastChecked: Date?
    let currentVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"
    let currentBuild = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"

    private var cacheKey: String { "update.\(owner.lowercased())/\(repository.lowercased())" }
    private var attemptedThisLaunch: Set<String> = []

    init() {
        let defaults = UserDefaults.standard
        func builtIn(_ key: String) -> String {
            let value = Bundle.main.object(forInfoDictionaryKey: key) as? String ?? ""
            return value.contains("$(") ? "" : value
        }
        owner = defaults.string(forKey: "update.owner") ?? builtIn("GLASSDROP_GITHUB_OWNER")
        repository = defaults.string(forKey: "update.repository") ?? builtIn("GLASSDROP_GITHUB_REPO")
        automatic = defaults.object(forKey: "update.automatic") as? Bool ?? true
        loadCache()
    }

    var configured: Bool {
        validComponent(owner.trimmingCharacters(in: .whitespacesAndNewlines), allowDot: false) &&
        validComponent(repository.trimmingCharacters(in: .whitespacesAndNewlines), allowDot: true)
    }

    func saveConfiguration() {
        let previous = (UserDefaults.standard.string(forKey: "update.owner") ?? "") + "/" + (UserDefaults.standard.string(forKey: "update.repository") ?? "")
        owner = owner.trimmingCharacters(in: .whitespacesAndNewlines)
        repository = repository.trimmingCharacters(in: .whitespacesAndNewlines)
        UserDefaults.standard.set(owner, forKey: "update.owner")
        UserDefaults.standard.set(repository, forKey: "update.repository")
        if previous != owner + "/" + repository {
            latest = nil; hasUpdate = false; lastChecked = nil
            message = "设置已保存，可立即检查公开 Release。"
            loadCache()
        }
    }

    func runAutomaticChecks() async {
        while !Task.isCancelled {
            await checkAutomatically()
            do { try await Task.sleep(for: .seconds(60)) } catch { return }
        }
    }

    func checkAutomatically() async {
        guard automatic, configured, !checking, !Task.isCancelled else { return }
        // A new app process always checks, even if the previous launch checked recently.
        if attemptedThisLaunch.contains(cacheKey) {
            let lastAttempt = UserDefaults.standard.object(forKey: cacheKey + ".attempt") as? Date ?? .distantPast
            let elapsed = Date().timeIntervalSince(lastAttempt)
            guard elapsed < 0 || elapsed >= 12 * 60 * 60 else { return }
        }
        await check()
    }

    func check() async {
        guard !checking else { return }
        saveConfiguration()
        guard configured else { message = "请输入有效的公开 GitHub 仓库，例如 owner / GlassDrop。"; return }
        let key = cacheKey
        attemptedThisLaunch.insert(key)
        checking = true
        defer {
            checking = false
            if Task.isCancelled { attemptedThisLaunch.remove(key) }
        }
        UserDefaults.standard.set(Date(), forKey: key + ".attempt")
        do {
            var components = URLComponents()
            components.scheme = "https"; components.host = "api.github.com"
            components.path = "/repos/\(owner)/\(repository)/releases/latest"
            guard let url = components.url else { throw GlassError.badResponse }
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
            request.setValue("GlassDrop-iOS/\(currentVersion)", forHTTPHeaderField: "User-Agent")
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
            if let etag = UserDefaults.standard.string(forKey: key + ".etag") { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
            let (data, response) = try await URLSession.shared.data(for: request)
            try Task.checkCancellation()
            guard let http = response as? HTTPURLResponse, http.url?.scheme == "https",
                  http.url?.host?.lowercased() == "api.github.com" else { throw GlassError.badResponse }
            // Do not let a configuration edit while this request is in flight contaminate a new repo's state.
            guard key == cacheKey else { return }
            if http.statusCode == 304 {
                loadCache()
                guard latest != nil else {
                    UserDefaults.standard.removeObject(forKey: key + ".etag")
                    message = "更新缓存已失效，请再次检查。"
                    return
                }
                lastChecked = Date()
                UserDefaults.standard.set(lastChecked, forKey: key + ".checked")
                message = hasUpdate ? "发现新版本 \(latest?.tag_name ?? "")" : "已是最新正式版。"
                return
            }
            guard http.statusCode == 200 else {
                switch http.statusCode {
                case 404: message = "找不到公开 Release。仓库可能尚未发布正式版，或是私有仓库。"
                case 403, 429: message = "GitHub 请求限额已用完，请稍后再试。"
                default: message = "更新检查失败（HTTP \(http.statusCode)）。"
                }
                return
            }
            guard data.count <= 4 * 1024 * 1024 else { throw GlassError.badResponse }
            let release = try JSONDecoder().decode(GitHubRelease.self, from: data)
            guard !release.prerelease, !release.draft, releaseURL(release) != nil,
                  release.ipaAssets.contains(where: { assetURL($0) != nil }),
                  StableVersion(release.tag_name) != nil else {
                message = "尚未找到带有 GlassDrop IPA 的正式 Release。"; return
            }
            latest = release
            hasUpdate = isNewer(release)
            lastChecked = Date()
            UserDefaults.standard.set(data, forKey: key + ".release")
            UserDefaults.standard.set(lastChecked, forKey: key + ".checked")
            if let etag = http.value(forHTTPHeaderField: "ETag") { UserDefaults.standard.set(etag, forKey: key + ".etag") }
            else { UserDefaults.standard.removeObject(forKey: key + ".etag") }
            message = hasUpdate ? "发现新版本 \(release.tag_name)" : "已是最新正式版。"
        } catch {
            guard !Task.isCancelled, key == cacheKey else { return }
            message = "无法检查更新：\(error.localizedDescription)"
        }
    }

    func releaseURL(_ release: GitHubRelease) -> URL? {
        guard let url = URL(string: release.html_url), url.scheme == "https", url.host?.lowercased() == "github.com",
              url.user == nil, url.password == nil, url.port == nil,
              url.path.lowercased().hasPrefix("/\(owner.lowercased())/\(repository.lowercased())/releases/") else { return nil }
        return url
    }

    func assetURL(_ asset: GitHubRelease.Asset) -> URL? {
        guard let url = URL(string: asset.browser_download_url), url.scheme == "https", url.host?.lowercased() == "github.com",
              url.user == nil, url.password == nil, url.port == nil,
              url.path.lowercased().hasPrefix("/\(owner.lowercased())/\(repository.lowercased())/releases/download/") else { return nil }
        return url
    }

    private func loadCache() {
        let key = cacheKey
        lastChecked = UserDefaults.standard.object(forKey: key + ".checked") as? Date
        if let data = UserDefaults.standard.data(forKey: key + ".release"),
            let release = try? JSONDecoder().decode(GitHubRelease.self, from: data),
            !release.prerelease, !release.draft, StableVersion(release.tag_name) != nil, releaseURL(release) != nil,
            release.ipaAssets.contains(where: { assetURL($0) != nil }) {
            latest = release; hasUpdate = isNewer(release)
            message = hasUpdate ? "发现新版本 \(release.tag_name)" : "已缓存正式版 \(release.tag_name)。"
        }
    }

    private func isNewer(_ release: GitHubRelease) -> Bool {
        guard let remote = StableVersion(release.tag_name), let local = StableVersion(currentVersion) else { return false }
        return remote > local
    }
    private func validComponent(_ value: String, allowDot: Bool) -> Bool {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_" + (allowDot ? "." : ""))
        return !value.isEmpty && value.count <= 100 && value != "." && value != ".." && value.unicodeScalars.allSatisfy { allowed.contains($0) }
    }
}
