import Foundation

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

enum ReleaseMetadata {
    static let maximumBytes = 4 * 1024 * 1024
    private static let trustedCDNHosts: Set<String> = [
        "release-assets.githubusercontent.com",
        "objects.githubusercontent.com",
        "github-releases.githubusercontent.com"
    ]

    static func latestURL(owner: String, repository: String) -> URL? {
        guard valid(owner), valid(repository) else { return nil }
        return URL(string: "https://github.com/\(owner)/\(repository)/releases/latest/download/GlassDrop-update.json")
    }

    static func legacyAPIURL(owner: String, repository: String) -> URL? {
        guard valid(owner), valid(repository) else { return nil }
        return URL(string: "https://api.github.com/repos/\(owner)/\(repository)/releases/latest")
    }

    #if DEBUG
    static func simulatorFixtureURL(owner: String, repository: String) -> URL? {
        guard valid(owner), valid(repository) else { return nil }
        return URL(string: "https://raw.githubusercontent.com/\(owner)/\(repository)/main/ios/Tests/Fixtures/latest-release.json")
    }
    #endif

    static func isAllowedResponse(_ url: URL, owner: String, repository: String,
                                  legacyAPI: Bool = false, simulatorFixture: Bool = false) -> Bool {
        guard url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
              url.port == nil, let host = url.host?.lowercased() else { return false }
        if simulatorFixture {
            return host == "raw.githubusercontent.com" &&
                url.path == "/\(owner)/\(repository)/main/ios/Tests/Fixtures/latest-release.json"
        }
        let repositoryPath = "/\(owner.lowercased())/\(repository.lowercased())"
        if legacyAPI {
            return host == "api.github.com" &&
                url.path.lowercased() == "/repos\(repositoryPath)/releases/latest"
        }
        if host == "github.com" {
            guard url.path.lowercased().hasPrefix(repositoryPath + "/") else { return false }
            let releasePath = String(url.path.dropFirst(repositoryPath.count))
            if releasePath == "/releases/latest/download/GlassDrop-update.json" { return true }
            let releaseAssetPrefix = "/releases/download/"
            let assetSuffix = "/GlassDrop-update.json"
            guard releasePath.hasPrefix(releaseAssetPrefix), releasePath.hasSuffix(assetSuffix) else { return false }
            let tag = releasePath.dropFirst(releaseAssetPrefix.count).dropLast(assetSuffix.count)
            return !tag.isEmpty && !tag.contains("/")
        }
        return trustedCDNHosts.contains(host)
    }

    static func retryDate(statusCode: Int, headers: [String: String], now: Date = Date()) -> Date? {
        let normalized = normalizedHeaders(headers)
        guard statusCode == 403 || statusCode == 429 else { return nil }
        if let raw = normalized["retry-after"] {
            if let seconds = TimeInterval(raw), seconds.isFinite, seconds >= 0 {
                let date = now.addingTimeInterval(seconds)
                if date <= .distantFuture { return date }
            }
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
            if let date = formatter.date(from: raw), date > now { return date }
        }
        if normalized["x-ratelimit-remaining"] == "0",
           let raw = normalized["x-ratelimit-reset"], let timestamp = TimeInterval(raw),
           timestamp.isFinite, timestamp > now.timeIntervalSince1970,
           timestamp <= Date.distantFuture.timeIntervalSince1970 {
            return Date(timeIntervalSince1970: timestamp)
        }
        return nil
    }

    static func retryWaitMessage(until retryDate: Date, now: Date = Date()) -> String {
        "GitHub 暂时限制了更新请求。" + waitMessage(until: retryDate, now: now)
    }

    static func rateLimitMessage(statusCode: Int, headers: [String: String],
                                 minimumRetryDate: Date? = nil, now: Date = Date()) -> String {
        let normalized = normalizedHeaders(headers)
        let exhausted = normalized["x-ratelimit-remaining"] == "0"
        let serverRetryAt = retryDate(statusCode: statusCode, headers: headers, now: now)
        let retryAt: Date?
        if let serverRetryAt, let minimumRetryDate {
            retryAt = max(serverRetryAt, minimumRetryDate)
        } else {
            retryAt = serverRetryAt ?? minimumRetryDate
        }
        guard exhausted || statusCode == 429 || serverRetryAt != nil else {
            return "GitHub 拒绝了更新检查（HTTP \(statusCode)）。这不一定是请求额度问题，请稍后重试。"
        }
        let reason = exhausted
            ? "GitHub 公共查询额度暂时用完；匿名请求会按公网出口 IP 共享额度。"
            : "GitHub 暂时限制了更新请求。"
        if let retryAt { return reason + waitMessage(until: retryAt, now: now) }
        return reason + "请稍后重试。"
    }

    private static func normalizedHeaders(_ headers: [String: String]) -> [String: String] {
        Dictionary(headers.map { ($0.key.lowercased(), $0.value.trimmingCharacters(in: .whitespacesAndNewlines)) },
                   uniquingKeysWith: { first, _ in first })
    }

    private static func waitMessage(until date: Date, now: Date) -> String {
        guard let minutes = Int(exactly: ceil(max(0, date.timeIntervalSince(now)) / 60.0)) else {
            return "请稍后重试。"
        }
        return "请约 \(max(1, minutes)) 分钟后重试。"
    }

    private static func valid(_ value: String) -> Bool {
        !value.isEmpty && value.count <= 100 && value != "." && value != ".." &&
            value.unicodeScalars.allSatisfy {
                CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.").contains($0)
            }
    }
}
