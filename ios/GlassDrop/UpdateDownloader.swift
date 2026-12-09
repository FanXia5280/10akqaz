import Foundation

/// Release downloads use normal system HTTPS trust and never share the LAN client's credentials or trust delegate.
enum UpdateDownloadError: LocalizedError, Sendable {
    case invalidURL
    case invalidSize
    case response(Int)
    case sizeMismatch
    case invalidChecksum
    case checksumMismatch
    case invalidPackage

    var errorDescription: String? {
        switch self {
        case .invalidURL: "更新下载地址无效，请重新检测更新。"
        case .invalidSize: "更新文件大小无效，请重新检测更新。"
        case .response(let status): "下载失败（HTTP \(status)），请稍后重试。"
        case .sizeMismatch: "下载文件大小与发布记录不符，请重新检测并下载。"
        case .invalidChecksum: "更新校验信息无效，请稍后重新检测。"
        case .checksumMismatch: "下载文件 SHA-256 校验失败，请重新下载。"
        case .invalidPackage: "下载内容不是有效的 IPA 压缩包，请重新检测更新。"
        }
    }
}

enum UpdateDownloader {
    static let maximumSize: UInt64 = 2 * 1024 * 1024 * 1024

    static func allows(_ url: URL) -> Bool {
        let hosts: Set<String> = ["github.com", "release-assets.githubusercontent.com",
                                  "objects.githubusercontent.com", "github-releases.githubusercontent.com"]
        return url.scheme?.lowercased() == "https" && url.user == nil && url.password == nil &&
            (url.port == nil || url.port == 443) && hosts.contains(url.host?.lowercased() ?? "")
    }

    static func digest(_ raw: String?) throws -> String? {
        guard let raw else { return nil }
        let parts = raw.lowercased().split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0] == "sha256", isSHA256(String(parts[1])) else {
            throw UpdateDownloadError.invalidChecksum
        }
        return String(parts[1])
    }

    static func checksum(for filename: String, in text: String) throws -> String {
        let matches = text.split(whereSeparator: \.isNewline).compactMap { line -> String? in
            let fields = line.split(maxSplits: 1, whereSeparator: \.isWhitespace)
            guard fields.count == 2 else { return nil }
            let name = fields[1].trimmingCharacters(in: .whitespaces)
            guard name == filename || name == "*" + filename else { return nil }
            return String(fields[0]).lowercased()
        }
        guard matches.count == 1, let value = matches.first, isSHA256(value) else {
            throw UpdateDownloadError.invalidChecksum
        }
        return value
    }

    static func download(from url: URL, to destination: URL, expectedSize: UInt64,
                         progress: @escaping @Sendable (Int64, Int64) -> Void) async throws -> URL {
        try Task.checkCancellation()
        guard allows(url) else { throw UpdateDownloadError.invalidURL }
        guard expectedSize > 0, expectedSize <= maximumSize else { throw UpdateDownloadError.invalidSize }
        let delegate = ReleaseDownloadDelegate(destination: destination, expectedSize: Int64(expectedSize), progress: progress)
        return try await delegate.start(url)
    }

    static func verifyIPA(at url: URL, expectedSize: UInt64, checksum: String?) async throws {
        try Task.checkCancellation()
        guard try FileIO.size(of: url) == expectedSize else { throw UpdateDownloadError.sizeMismatch }
        let signature = try await FileIO.readChunk(from: url, offset: 0, count: 4)
        guard signature == Data([0x50, 0x4b, 0x03, 0x04]) else { throw UpdateDownloadError.invalidPackage }
        if let checksum {
            guard isSHA256(checksum) else { throw UpdateDownloadError.invalidChecksum }
            guard try await FileIO.sha256(url) == checksum.lowercased() else {
                throw UpdateDownloadError.checksumMismatch
            }
        }
        try Task.checkCancellation()
    }

    private static func isSHA256(_ input: String) -> Bool {
        input.utf8.count == 64 && input.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}

private final class ReleaseDownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let destination: URL
    private let expectedSize: Int64
    private let progress: @Sendable (Int64, Int64) -> Void
    private let lock = NSLock()
    // Cancellation may arrive from any executor; URLSession's callbacks use one serial queue.
    private var cancelled = false
    private var task: URLSessionDownloadTask?
    private var continuation: CheckedContinuation<URL, any Error>?
    private var failure: (any Error)?
    private var savedFile: URL?

    init(destination: URL, expectedSize: Int64, progress: @escaping @Sendable (Int64, Int64) -> Void) {
        self.destination = destination
        self.expectedSize = expectedSize
        self.progress = progress
    }

    func start(_ url: URL) async throws -> URL {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 60 * 60
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.tlsMinimumSupportedProtocolVersion = .TLSv12
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url)
        request.setValue("GlassDrop-iOS-Update", forHTTPHeaderField: "User-Agent")
        request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let download: URLSessionDownloadTask? = lock.withLock {
                    if cancelled { return nil }
                    self.continuation = continuation
                    let download = session.downloadTask(with: request)
                    task = download
                    return download
                }
                guard let download else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                download.resume()
            }
        } onCancel: {
            let download = self.lock.withLock {
                self.cancelled = true
                return self.task
            }
            download?.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        guard let url = request.url, UpdateDownloader.allows(url) else {
            lock.withLock { failure = UpdateDownloadError.invalidURL }
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesWritten <= expectedSize,
              totalBytesExpectedToWrite <= 0 || totalBytesExpectedToWrite <= expectedSize else {
            lock.withLock { failure = UpdateDownloadError.sizeMismatch }
            downloadTask.cancel()
            return
        }
        progress(totalBytesWritten, expectedSize)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        do {
            if lock.withLock({ cancelled }) { throw CancellationError() }
            guard let response = downloadTask.response as? HTTPURLResponse else { throw GlassError.badResponse }
            guard response.statusCode == 200 else { throw UpdateDownloadError.response(response.statusCode) }
            guard let url = response.url, UpdateDownloader.allows(url) else { throw UpdateDownloadError.invalidURL }
            guard try FileIO.size(of: location) == UInt64(expectedSize) else { throw UpdateDownloadError.sizeMismatch }
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            // Move the system temporary file before this callback returns; no full IPA Data buffer is created.
            try FileManager.default.moveItem(at: location, to: destination)
            lock.withLock { savedFile = destination }
        } catch {
            lock.withLock { failure = error }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let result: (CheckedContinuation<URL, any Error>?, URL?, (any Error)?) = lock.withLock {
            let problem: (any Error)? = cancelled ? CancellationError() : (failure ?? error)
            let result = (continuation, savedFile, problem)
            continuation = nil
            self.task = nil
            return result
        }
        guard let continuation = result.0 else { return }
        if let error = result.2 {
            if let file = result.1 { try? FileManager.default.removeItem(at: file) }
            continuation.resume(throwing: error)
        } else if let file = result.1 {
            progress(expectedSize, expectedSize)
            continuation.resume(returning: file)
        } else {
            continuation.resume(throwing: GlassError.badResponse)
        }
    }
}
