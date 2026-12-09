import Foundation

private final class ProgressRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var last: Int64 = 0
    private var events = 0
    private var valid = true
    func record(_ bytes: Int64, _ total: Int64) {
        lock.withLock {
            valid = valid && bytes >= last && bytes <= total && total == 623_940
            last = bytes
            events += 1
        }
    }
    var completed: Bool { lock.withLock { valid && events > 0 && last == 623_940 } }
}

@main
struct UpdateDownloadTests {
    static func expect(_ condition: @autoclosure () -> Bool, _ label: String) throws {
        guard condition() else { throw NSError(domain: "UpdateDownloadTests", code: 1,
                                               userInfo: [NSLocalizedDescriptionKey: label]) }
        print("PASS: " + label)
    }

    static func main() async throws {
        try expect(UpdateDownloader.allows(URL(string: "https://github.com/FanXia5280/10akqaz/releases/download/v0.1.1/GlassDrop-unsigned.ipa")!),
                   "GitHub release URLs use system HTTPS")
        try expect(UpdateDownloader.allows(URL(string: "https://release-assets.githubusercontent.com/example")!),
                   "GitHub asset CDN redirects are supported")
        for input in ["http://github.com/example", "https://github.com.evil.example/test", "https://user@github.com/test", "https://github.com:8443/test", "file:///tmp/test.ipa"] {
            try expect(!UpdateDownloader.allows(URL(string: input)!), "reject invalid redirect: " + input)
        }
        let hash = "0952ab9e675524cf31e5ab94c38db470e6d329162364f69235fb6d8f0445b997"
        let parsedDigest = try UpdateDownloader.digest("sha256:" + hash)
        try expect(parsedDigest == hash, "parse GitHub SHA-256 digest")
        let parsedSum = try UpdateDownloader.checksum(for: "GlassDrop-unsigned.ipa", in: hash + "  GlassDrop-unsigned.ipa\n")
        try expect(parsedSum == hash, "parse checksum manifest for the exact IPA filename")
        do {
            _ = try UpdateDownloader.digest("sha256:bad")
            throw NSError(domain: "UpdateDownloadTests", code: 2)
        } catch UpdateDownloadError.invalidChecksum {
            print("PASS: invalid digest is rejected")
        }
        do {
            _ = try UpdateDownloader.checksum(for: "GlassDrop-unsigned.ipa", in: hash + "  another.ipa\n")
            throw NSError(domain: "UpdateDownloadTests", code: 3)
        } catch UpdateDownloadError.invalidChecksum {
            print("PASS: another asset's checksum cannot validate the IPA")
        }

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("GlassDropUpdateTests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = URL(string: "https://github.com/FanXia5280/10akqaz/releases/download/v0.1.1/GlassDrop-unsigned.ipa")!
        let destination = folder.appendingPathComponent("GlassDrop.ipa")
        let progress = ProgressRecorder()
        let file = try await UpdateDownloader.download(from: source, to: destination, expectedSize: 623_940) { progress.record($0, $1) }
        try await UpdateDownloader.verifyIPA(at: file, expectedSize: 623_940, checksum: hash)
        try expect(progress.completed, "real streamed IPA download reports monotonic byte progress and reaches completion")
        print("PASS: actual GitHub CDN download, size, IPA signature and SHA-256")
        do {
            try await UpdateDownloader.verifyIPA(at: file, expectedSize: 623_941, checksum: hash)
            throw NSError(domain: "UpdateDownloadTests", code: 4)
        } catch UpdateDownloadError.sizeMismatch {
            print("PASS: incomplete or incorrectly sized IPA cannot be shared")
        }
        do {
            try await UpdateDownloader.verifyIPA(at: file, expectedSize: 623_940, checksum: String(repeating: "0", count: 64))
            throw NSError(domain: "UpdateDownloadTests", code: 5)
        } catch UpdateDownloadError.checksumMismatch {
            print("PASS: corrupted IPA checksum cannot be shared")
        }
        let html = folder.appendingPathComponent("error.ipa")
        try Data("oops".utf8).write(to: html)
        do {
            try await UpdateDownloader.verifyIPA(at: html, expectedSize: 4, checksum: nil)
            throw NSError(domain: "UpdateDownloadTests", code: 6)
        } catch UpdateDownloadError.invalidPackage {
            print("PASS: an HTML/error body cannot be shared as an IPA")
        }
        let cancelled = Task {
            try await UpdateDownloader.download(from: source, to: folder.appendingPathComponent("cancelled.ipa"), expectedSize: 623_940) { _, _ in }
        }
        cancelled.cancel()
        do {
            _ = try await cancelled.value
            throw NSError(domain: "UpdateDownloadTests", code: 7)
        } catch is CancellationError {
            print("PASS: cancelling an update download terminates its task")
        } catch {
            guard (error as NSError).code == NSURLErrorCancelled else { throw error }
            print("PASS: cancelling an update download terminates URLSession")
        }
        try expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("cancelled.ipa").path),
                   "cancelled downloads leave no shareable file")
        print("PASS: all update download regressions")
    }
}
