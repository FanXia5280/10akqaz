import Foundation
import Observation

struct UpdateShareItem: Identifiable {
    let id = UUID()
    let url: URL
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
    var message = "每次启动自动检查更新，发现新版后可直接在应用内下载并分享给 LCsign。"
    var latest: GitHubRelease?
    var hasUpdate = false
    var lastChecked: Date?
    let currentVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.2"
    let currentBuild = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"

    var showUpdateSheet = false
    var downloadInProgress = false
    var isVerifyingDownload = false
    var downloadedBytes: Int64 = 0
    var downloadTotalBytes: Int64 = 0
    var downloadStatus = ""
    var downloadError: String?
    var downloadedIPA: URL?
    var shareItem: UpdateShareItem?
    var downloadProgress: Double {
        guard downloadTotalBytes > 0 else { return 0 }
        return min(1, max(0, Double(downloadedBytes) / Double(downloadTotalBytes)))
    }
    var updateAsset: GitHubRelease.Asset? {
        guard let release = latest else { return nil }
        return release.ipaAssets.first(where: { $0.name == "GlassDrop-unsigned.ipa" && assetURL($0) != nil }) ??
            release.ipaAssets.first(where: { assetURL($0) != nil })
    }

    private var cacheKey: String { "update.\(owner.lowercased())/\(repository.lowercased())" }
    private var attemptedThisLaunch: Set<String> = []
    private var presentedReleases: Set<String> = []
    @ObservationIgnored private var downloadTask: Task<Void, Never>?
    @ObservationIgnored private var downloadWorkID: UUID?
    @ObservationIgnored private var downloadedReleaseKey: String?

    init() {
        let defaults = UserDefaults.standard
        func builtIn(_ key: String) -> String {
            let value = Bundle.main.object(forInfoDictionaryKey: key) as? String ?? ""
            return value.contains("$(") ? "" : value
        }
        owner = defaults.string(forKey: "update.owner") ?? builtIn("GLASSDROP_GITHUB_OWNER")
        repository = defaults.string(forKey: "update.repository") ?? builtIn("GLASSDROP_GITHUB_REPO")
        automatic = defaults.object(forKey: "update.automatic") == nil ? true : defaults.bool(forKey: "update.automatic")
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
            cancelDownload()
            latest = nil; hasUpdate = false; lastChecked = nil
            downloadedIPA = nil; downloadedReleaseKey = nil
            downloadError = nil; downloadStatus = ""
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
        guard automatic, configured, !checking, !downloadInProgress, !Task.isCancelled else { return }
        // A new app process always checks, even if the previous launch checked recently.
        if attemptedThisLaunch.contains(cacheKey) {
            let lastAttempt = UserDefaults.standard.object(forKey: cacheKey + ".attempt") as? Date ?? .distantPast
            let elapsed = Date().timeIntervalSince(lastAttempt)
            guard elapsed < 0 || elapsed >= 12 * 60 * 60 else { return }
        }
        await check(manual: false)
    }

    func check(manual: Bool = true) async {
        guard !checking, !downloadInProgress else { return }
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
            #if DEBUG
            let arguments = ProcessInfo.processInfo.arguments
            let fixtureOverride: URL? = {
                guard let position = arguments.firstIndex(of: "-update.metadata-url"),
                      arguments.indices.contains(position + 1),
                      let requested = URL(string: arguments[position + 1]),
                      requested == ReleaseMetadata.simulatorFixtureURL(owner: owner, repository: repository) else { return nil }
                return requested
            }()
            #else
            let fixtureOverride: URL? = nil
            #endif
            guard let indexURL = fixtureOverride ?? ReleaseMetadata.latestURL(owner: owner, repository: repository) else {
                throw GlassError.badResponse
            }
            let usingFixture = fixtureOverride != nil
            let indexETagSuffix = usingFixture ? ".fixture.etag" : ".index.etag"
            var indexRequest = URLRequest(url: indexURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
            indexRequest.setValue("GlassDrop-iOS/\(currentVersion)", forHTTPHeaderField: "User-Agent")
            indexRequest.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            if let etag = UserDefaults.standard.string(forKey: key + indexETagSuffix) {
                indexRequest.setValue(etag, forHTTPHeaderField: "If-None-Match")
            }
            var (data, response) = try await URLSession.shared.data(for: indexRequest)
            guard var http = response as? HTTPURLResponse,
                  let responseURL = http.url,
                  ReleaseMetadata.isAllowedResponse(responseURL, owner: owner, repository: repository,
                                                    simulatorFixture: usingFixture) else { throw GlassError.badResponse }
            var usingLegacyAPI = false
            if http.statusCode == 404, !usingFixture {
                // Existing releases published before the static index can still bootstrap through
                // the old endpoint. Limit this fallback so manual button presses cannot consume a
                // shared anonymous REST quota in a loop.
                let fallbackKey = key + ".legacy.attempt"
                if let retryAt = UserDefaults.standard.object(forKey: key + ".legacy.retry") as? Date,
                   retryAt > Date() {
                    message = ReleaseMetadata.retryWaitMessage(until: retryAt)
                    presentUpdateIfNeeded(manual: manual)
                    return
                }
                let lastFallback = UserDefaults.standard.object(forKey: fallbackKey) as? Date ?? .distantPast
                if Date().timeIntervalSince(lastFallback) < 15 * 60 {
                    message = latest == nil
                        ? "此旧版 Release 尚无免配额索引，备用检查刚刚尝试过；请稍后再试。"
                        : "暂时使用已缓存的 Release 信息；备用检查刚刚尝试过，请稍后再试。"
                    presentUpdateIfNeeded(manual: manual)
                    return
                }
                guard let apiURL = ReleaseMetadata.legacyAPIURL(owner: owner, repository: repository) else {
                    throw GlassError.badResponse
                }
                UserDefaults.standard.set(Date(), forKey: fallbackKey)
                var apiRequest = URLRequest(url: apiURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
                apiRequest.setValue("GlassDrop-iOS/\(currentVersion)", forHTTPHeaderField: "User-Agent")
                apiRequest.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
                apiRequest.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
                if let etag = UserDefaults.standard.string(forKey: key + ".legacy.etag") {
                    apiRequest.setValue(etag, forHTTPHeaderField: "If-None-Match")
                }
                (data, response) = try await URLSession.shared.data(for: apiRequest)
                guard let apiHTTP = response as? HTTPURLResponse,
                      let apiResponseURL = apiHTTP.url,
                      ReleaseMetadata.isAllowedResponse(apiResponseURL, owner: owner, repository: repository,
                                                        legacyAPI: true) else { throw GlassError.badResponse }
                http = apiHTTP
                usingLegacyAPI = true
            }
            try Task.checkCancellation()
            guard key == cacheKey else { return }
            if http.statusCode == 304 {
                loadCache()
                guard latest != nil else {
                    UserDefaults.standard.removeObject(forKey: key + (usingLegacyAPI ? ".legacy.etag" : indexETagSuffix))
                    message = "更新缓存已失效，请再次检查。"
                    return
                }
                lastChecked = Date()
                UserDefaults.standard.set(lastChecked, forKey: key + ".checked")
                message = hasUpdate ? "发现新版本 \(latest?.tag_name ?? "")" : "已是最新正式版。"
                presentUpdateIfNeeded(manual: manual)
                return
            }
            guard http.statusCode == 200 else {
                let headers = Dictionary(http.allHeaderFields.map {
                    (String(describing: $0.key), String(describing: $0.value))
                }, uniquingKeysWith: { first, _ in first })
                switch http.statusCode {
                case 404: message = "找不到公开 Release 索引。请确认仓库已发布正式 IPA。"
                case 403, 429:
                    let minimumRetryDate: Date?
                    if usingLegacyAPI, let attempt = UserDefaults.standard.object(forKey: key + ".legacy.attempt") as? Date {
                        minimumRetryDate = attempt.addingTimeInterval(15 * 60)
                    } else {
                        minimumRetryDate = nil
                    }
                    message = ReleaseMetadata.rateLimitMessage(statusCode: http.statusCode, headers: headers,
                                                              minimumRetryDate: minimumRetryDate)
                    if usingLegacyAPI {
                        let serverRetry = ReleaseMetadata.retryDate(statusCode: http.statusCode, headers: headers)
                        if let attempt = UserDefaults.standard.object(forKey: key + ".legacy.attempt") as? Date {
                            let localRetry = attempt.addingTimeInterval(15 * 60)
                            let effectiveRetry = max(serverRetry ?? localRetry, localRetry)
                            UserDefaults.standard.set(effectiveRetry, forKey: key + ".legacy.retry")
                        } else if let serverRetry {
                            UserDefaults.standard.set(serverRetry, forKey: key + ".legacy.retry")
                        }
                    }
                default: message = "更新检查失败（HTTP \(http.statusCode)）。"
                }
                presentUpdateIfNeeded(manual: manual)
                return
            }
            guard data.count <= ReleaseMetadata.maximumBytes else { throw GlassError.badResponse }
            let release = try JSONDecoder().decode(GitHubRelease.self, from: data)
            guard !release.prerelease, !release.draft, releaseURL(release) != nil,
                  release.ipaAssets.contains(where: { assetURL($0) != nil }), StableVersion(release.tag_name) != nil else {
                message = "尚未找到带有 GlassDrop IPA 的正式 Release。"; return
            }
            accept(release)
            lastChecked = Date()
            UserDefaults.standard.set(data, forKey: key + ".release")
            UserDefaults.standard.set(lastChecked, forKey: key + ".checked")
            let etagName = usingLegacyAPI ? ".legacy.etag" : indexETagSuffix
            if let etag = http.value(forHTTPHeaderField: "ETag") { UserDefaults.standard.set(etag, forKey: key + etagName) }
            else { UserDefaults.standard.removeObject(forKey: key + etagName) }
            message = hasUpdate ? "发现新版本 \(release.tag_name)" : "已是最新正式版。"
            presentUpdateIfNeeded(manual: manual)
        } catch {
            guard !Task.isCancelled, key == cacheKey else { return }
            message = "无法检查更新：\(error.localizedDescription)"
            presentUpdateIfNeeded(manual: manual)
        }
    }

    func downloadUpdate() async {
        guard !downloadInProgress else { return }
        if let file = downloadedIPA, FileManager.default.fileExists(atPath: file.path) {
            shareDownloadedUpdate()
            return
        }
        guard let release = latest, hasUpdate, let asset = updateAsset, let source = assetURL(asset) else { return }
        guard asset.size > 0, asset.size <= UpdateDownloader.maximumSize else {
            downloadError = UpdateDownloadError.invalidSize.localizedDescription
            return
        }
        let id = UUID()
        downloadWorkID = id
        downloadInProgress = true
        isVerifyingDownload = false
        downloadError = nil
        downloadedIPA = nil
        downloadedBytes = 0
        downloadTotalBytes = Int64(asset.size)
        downloadStatus = "正在准备下载…"
        let key = cacheKey
        let work = Task { [weak self] in
            guard let self else { return }
            await self.performDownload(release: release, asset: asset, source: source, sourceKey: key, id: id)
        }
        downloadTask = work
        await work.value
        if downloadWorkID == id { downloadTask = nil }
    }

    func cancelDownload() {
        guard downloadInProgress else { return }
        downloadStatus = "正在取消…"
        downloadTask?.cancel()
    }

    func shareDownloadedUpdate() {
        guard !downloadInProgress, let file = downloadedIPA,
              FileManager.default.fileExists(atPath: file.path) else { return }
        shareItem = UpdateShareItem(url: file)
    }

    private func performDownload(release: GitHubRelease, asset: GitHubRelease.Asset, source: URL, sourceKey: String, id: UUID) async {
        let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("GlassDropUpdates", isDirectory: true)
            .appendingPathComponent(id.uuidString, isDirectory: true)
        let destination = folder.appendingPathComponent("GlassDrop-\(release.tag_name).ipa")
        defer {
            if downloadWorkID == id {
                downloadInProgress = false
                isVerifyingDownload = false
            }
        }
        do {
            try Task.checkCancellation()
            var checksum = try UpdateDownloader.digest(asset.digest)
            if checksum == nil {
                guard let sums = release.assets.first(where: { $0.name == "SHA256SUMS.txt" }),
                      sums.size > 0, sums.size <= 128 * 1024, let url = assetURL(sums) else {
                    throw UpdateDownloadError.invalidChecksum
                }
                downloadStatus = "正在获取更新校验信息…"
                let checksumFile = folder.appendingPathComponent("SHA256SUMS.txt")
                _ = try await UpdateDownloader.download(from: url, to: checksumFile, expectedSize: sums.size) { _, _ in }
                checksum = try UpdateDownloader.checksum(for: asset.name, in: String(contentsOf: checksumFile, encoding: .utf8))
                try? FileManager.default.removeItem(at: checksumFile)
            }
            try Task.checkCancellation()
            downloadStatus = "正在下载更新…"
            let file = try await UpdateDownloader.download(from: source, to: destination, expectedSize: asset.size) { [weak self] bytes, total in
                Task { @MainActor [weak self] in
                    guard let self, self.downloadWorkID == id, self.downloadInProgress,
                          !self.isVerifyingDownload, self.downloadTask?.isCancelled != true else { return }
                    self.downloadedBytes = bytes
                    self.downloadTotalBytes = total
                }
            }
            try Task.checkCancellation()
            isVerifyingDownload = true
            downloadedBytes = Int64(asset.size)
            downloadStatus = "正在校验下载文件…"
            try await UpdateDownloader.verifyIPA(at: file, expectedSize: asset.size, checksum: checksum)
            try Task.checkCancellation()
            guard cacheKey == sourceKey else { throw CancellationError() }
            downloadedIPA = file
            downloadedReleaseKey = sourceKey + "@" + release.tag_name
            downloadStatus = "下载完成，请从系统分享中选择 LCsign。"
            // Keep the update sheet in place and present the activity sheet above it.
            // This also leaves an explicit share-again action after the system sheet is dismissed.
            shareItem = UpdateShareItem(url: file)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            if Task.isCancelled || error is CancellationError || (error as NSError).code == NSURLErrorCancelled {
                downloadStatus = "下载已取消，可重新下载。"
                downloadError = nil
            } else {
                downloadStatus = "下载未完成。"
                downloadError = error.localizedDescription
            }
        }
    }

    private func presentUpdateIfNeeded(manual: Bool) {
        guard hasUpdate, let release = latest else { return }
        let key = cacheKey + "@" + release.tag_name
        if manual || !presentedReleases.contains(key) {
            presentedReleases.insert(key)
            showUpdateSheet = true
        }
    }

    private func accept(_ release: GitHubRelease) {
        latest = release
        hasUpdate = isNewer(release)
        if downloadedReleaseKey != cacheKey + "@" + release.tag_name {
            downloadedIPA = nil
            downloadError = nil
            downloadStatus = ""
            downloadedBytes = 0
            downloadTotalBytes = 0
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
            accept(release)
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
