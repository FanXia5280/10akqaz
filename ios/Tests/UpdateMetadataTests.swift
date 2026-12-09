import Foundation

@main
struct UpdateMetadataTests {
    static func expect(_ value: @autoclosure () -> Bool, _ label: String) throws {
        guard value() else { throw NSError(domain: "UpdateMetadataTests", code: 1,
                                           userInfo: [NSLocalizedDescriptionKey: label]) }
        print("PASS: " + label)
    }

    static func main() throws {
        let owner = "FanXia5280"
        let repository = "10akqaz"
        try expect(ReleaseMetadata.latestURL(owner: owner, repository: repository)?.absoluteString ==
                   "https://github.com/FanXia5280/10akqaz/releases/latest/download/GlassDrop-update.json",
                   "latest metadata is fetched from the stable Release asset without the REST API")
        try expect(ReleaseMetadata.legacyAPIURL(owner: owner, repository: repository)?.host == "api.github.com",
                   "legacy API fallback is kept for old releases")
        try expect(ReleaseMetadata.latestURL(owner: "../evil", repository: repository) == nil,
                   "repository metadata paths reject traversal")
        try expect(ReleaseMetadata.isAllowedResponse(
            URL(string: "https://github.com/FanXia5280/10akqaz/releases/latest/download/GlassDrop-update.json")!,
            owner: owner, repository: repository), "allow the exact stable Release metadata endpoint")
        try expect(ReleaseMetadata.isAllowedResponse(
            URL(string: "https://github.com/FanXia5280/10akqaz/releases/download/v0.1.1/GlassDrop-update.json")!,
            owner: owner, repository: repository), "allow GitHub's missing-asset response before legacy fallback")
        try expect(!ReleaseMetadata.isAllowedResponse(
            URL(string: "https://github.com/FanXia5280/10akqaz/releases/download/v0.1.1/other.json")!,
            owner: owner, repository: repository), "reject unrelated Release assets as update metadata")
        try expect(!ReleaseMetadata.isAllowedResponse(
            URL(string: "https://github.com/FanXia5280/10akqaz/releases/download/v0.1.1/nested/GlassDrop-update.json")!,
            owner: owner, repository: repository), "reject nested or traversal release tags")
        try expect(ReleaseMetadata.isAllowedResponse(
            URL(string: "https://release-assets.githubusercontent.com/signed-object")!,
            owner: owner, repository: repository), "allow GitHub's HTTPS asset redirect")
        try expect(!ReleaseMetadata.isAllowedResponse(
            URL(string: "https://github.com.evil.example/FanXia5280/10akqaz/releases/latest/download/GlassDrop-update.json")!,
            owner: owner, repository: repository), "reject lookalike metadata hosts")
        try expect(!ReleaseMetadata.isAllowedResponse(
            URL(string: "http://github.com/FanXia5280/10akqaz/releases/latest/download/GlassDrop-update.json")!,
            owner: owner, repository: repository), "reject cleartext metadata")
        #if DEBUG
        let fixture = ReleaseMetadata.simulatorFixtureURL(owner: owner, repository: repository)!
        try expect(ReleaseMetadata.isAllowedResponse(fixture, owner: owner, repository: repository,
                                                     simulatorFixture: true),
                   "Debug simulator tests use a pinned fixture in the same public repository")
        try expect(!ReleaseMetadata.isAllowedResponse(fixture, owner: owner, repository: repository),
                   "production metadata does not accept the simulator-only raw fixture")
        #endif
        let exhausted = ReleaseMetadata.rateLimitMessage(statusCode: 403,
                                                          headers: ["x-ratelimit-remaining": "0",
                                                                    "x-ratelimit-reset": "1800000060"],
                                                          now: Date(timeIntervalSince1970: 1_800_000_000))
        try expect(exhausted.contains("额度暂时用完") && exhausted.contains("按公网出口 IP 共享") && exhausted.contains("约 1 分钟"),
                   "actual exhausted headers explain per-IP sharing and retry time")
        let denied = ReleaseMetadata.rateLimitMessage(statusCode: 403,
                                                       headers: ["x-ratelimit-remaining": "17"])
        try expect(denied.contains("不一定是请求额度问题") && !denied.contains("额度暂时用完"),
                   "ordinary forbidden responses are not mislabeled as quota exhaustion")
        let throttled = ReleaseMetadata.rateLimitMessage(statusCode: 429, headers: ["retry-after": "120"])
        try expect(throttled.contains("约 2 分钟"), "HTTP 429 Retry-After is reported accurately")
        try expect(ReleaseMetadata.isAllowedResponse(
            URL(string: "https://github.com/FanXia5280/10akqaz/releases/download/v0.1.1/GlassDrop-update.json")!,
            owner: "fanxia5280", repository: "10AKQAZ"), "allow canonical owner and repository casing in redirects")
        try expect(ReleaseMetadata.isAllowedResponse(
            URL(string: "https://api.github.com/repos/FanXia5280/10akqaz/releases/latest")!,
            owner: "fanxia5280", repository: "10AKQAZ", legacyAPI: true), "legacy API permits canonical repository casing")
        try expect(!ReleaseMetadata.isAllowedResponse(
            URL(string: "https://github.com/FanXia5280/10akqaz-extra/releases/download/v0.1.1/GlassDrop-update.json")!,
            owner: owner, repository: repository), "canonical matching still rejects a different repository")
        let secondary = ReleaseMetadata.rateLimitMessage(statusCode: 403,
            headers: ["X-RateLimit-Remaining": "17", "Retry-After": "120"], now: Date(timeIntervalSince1970: 0))
        try expect(secondary.contains("约 2 分钟") && !secondary.contains("额度暂时用完"),
                   "secondary rate limits honor Retry-After without claiming primary quota exhaustion")
        let dateRetry = ReleaseMetadata.retryDate(statusCode: 429,
            headers: ["Retry-After": "Thu, 01 Jan 1970 00:02:00 GMT"], now: Date(timeIntervalSince1970: 0))
        try expect(dateRetry == Date(timeIntervalSince1970: 120), "HTTP-date Retry-After is parsed")
        try expect(ReleaseMetadata.retryDate(statusCode: 429,
            headers: ["Retry-After": "inf"], now: Date(timeIntervalSince1970: 0)) == nil,
                   "non-finite retry delays are rejected")
        let localRetry = Date(timeIntervalSince1970: 900)
        let shortRetry = ReleaseMetadata.rateLimitMessage(statusCode: 403,
            headers: ["X-RateLimit-Remaining": "17", "Retry-After": "120"],
            minimumRetryDate: localRetry, now: Date(timeIntervalSince1970: 0))
        try expect(shortRetry.contains("约 15 分钟"), "legacy retry guidance includes its local fifteen-minute throttle")
        let longRetry = ReleaseMetadata.rateLimitMessage(statusCode: 403,
            headers: ["X-RateLimit-Remaining": "0", "X-RateLimit-Reset": "3600"],
            minimumRetryDate: localRetry, now: Date(timeIntervalSince1970: 0))
        try expect(longRetry.contains("约 60 分钟"), "a later server quota reset takes precedence over the local throttle")
        let ordinaryForbidden = ReleaseMetadata.rateLimitMessage(statusCode: 403,
            headers: [:], minimumRetryDate: localRetry, now: Date(timeIntervalSince1970: 0))
        try expect(ordinaryForbidden.contains("不一定是请求额度问题"), "local throttling alone does not classify a forbidden response as quota exhaustion")
        let fixtureData = try Data(contentsOf: URL(fileURLWithPath: "ios/Tests/Fixtures/latest-release.json"))
        let release = try JSONDecoder().decode(GitHubRelease.self, from: fixtureData)
        try expect(release.tag_name == "v0.1.1" && release.ipaAssets.first?.size == 623_940 &&
                   release.ipaAssets.first?.digest == "sha256:0952ab9e675524cf31e5ab94c38db470e6d329162364f69235fb6d8f0445b997",
                   "the simulator fixture matches the published IPA size and SHA-256")
        print("PASS: all update metadata and quota diagnostic regressions")
    }
}
