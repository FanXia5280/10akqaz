import Foundation
import Security
import CryptoKit

struct Endpoint: Sendable {
    let host: String
    let port: Int

    init(host: String, port: Int) throws {
        let input = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let addressParts = input.split(separator: ":", omittingEmptySubsequences: false)
        guard (1...2).contains(addressParts.count), let hostPart = addressParts.first else { throw GlassError.invalidAddress }
        let clean = String(hostPart)
        let resolvedPort: Int
        if addressParts.count == 2 {
            let portPart = addressParts[1]
            guard !portPart.isEmpty, portPart.allSatisfy({ $0.isASCII && $0.isNumber }), let pastedPort = Int(portPart) else {
                throw GlassError.invalidAddress
            }
            resolvedPort = pastedPort
        } else { resolvedPort = port }
        let parts = clean.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4, (1...65535).contains(resolvedPort) else { throw GlassError.invalidAddress }
        let octets = parts.compactMap { Int($0) }
        guard octets.count == 4, octets.allSatisfy({ (0...255).contains($0) }),
              zip(parts, octets).allSatisfy({ String($0.1) == String($0.0) }) else { throw GlassError.invalidAddress }
        let local = octets[0] == 10 || octets[0] == 127 ||
            (octets[0] == 192 && octets[1] == 168) ||
            (octets[0] == 172 && (16...31).contains(octets[1])) ||
            (octets[0] == 169 && octets[1] == 254)
        guard local else { throw GlassError.invalidAddress }
        self.host = clean
        self.port = resolvedPort
    }

    func url(_ path: String) -> URL {
        var components = URLComponents()
        components.scheme = "https"
        components.host = host
        components.port = port
        components.path = path
        return components.url!
    }
}

/// A nil pin is probe mode: record the actual leaf certificate and CANCEL authentication.
/// Only an exact user-confirmed DER SHA-256 match may receive a trust credential.
final class PinnedTrust: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let endpoint: Endpoint
    private let pin: String?
    private let lock = NSLock()
    private var observed: String?
    private var mismatch = false

    init(endpoint: Endpoint, pin: String?) {
        self.endpoint = endpoint
        self.pin = pin?.lowercased()
    }

    var observedFingerprint: String? { lock.withLock { observed } }
    var didMismatch: Bool { lock.withLock { mismatch } }

    func handle(_ challenge: URLAuthenticationChallenge,
                completion: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              challenge.protectionSpace.host == endpoint.host,
              challenge.protectionSpace.port == endpoint.port,
              let trust = challenge.protectionSpace.serverTrust,
              let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
              let certificate = chain.first else {
            completion(.cancelAuthenticationChallenge, nil)
            return
        }
        let der = SecCertificateCopyData(certificate) as Data
        let fingerprint = SHA256.hash(data: der).map { String(format: "%02x", $0) }.joined()
        lock.withLock {
            observed = fingerprint
            if let pin, pin != fingerprint { mismatch = true }
        }
        guard let pin, pin.count == 64, pin == fingerprint else {
            completion(.cancelAuthenticationChallenge, nil)
            return
        }
        // The entire certificate is pinned after explicit out-of-band user comparison.
        // No global trust override, no public endpoints, no redirects.
        completion(.useCredential, URLCredential(trust: trust))
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        handle(challenge, completion: completionHandler)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        handle(challenge, completion: completionHandler)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

func lanSessionConfiguration() -> URLSessionConfiguration {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForRequest = 30
    configuration.timeoutIntervalForResource = 60 * 60
    configuration.waitsForConnectivity = false
    configuration.httpMaximumConnectionsPerHost = 3
    configuration.tlsMinimumSupportedProtocolVersion = .TLSv12
    configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
    configuration.urlCache = nil
    configuration.httpCookieStorage = nil
    return configuration
}

final class LANClient: Sendable {
    let endpoint: Endpoint
    let pin: String
    private let token: String?
    private let trust: PinnedTrust
    private let session: URLSession

    init(endpoint: Endpoint, pin: String, token: String? = nil) {
        self.endpoint = endpoint
        self.pin = pin
        self.token = token
        let delegate = PinnedTrust(endpoint: endpoint, pin: pin)
        trust = delegate
        session = URLSession(configuration: lanSessionConfiguration(), delegate: delegate, delegateQueue: nil)
    }

    deinit { session.invalidateAndCancel() }

    static func probe(_ endpoint: Endpoint) async throws -> String {
        let trust = PinnedTrust(endpoint: endpoint, pin: nil)
        let configuration = lanSessionConfiguration()
        configuration.timeoutIntervalForRequest = 12
        let session = URLSession(configuration: configuration, delegate: trust, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        do { _ = try await session.data(from: endpoint.url("/v1/info")) }
        catch {
            if Task.isCancelled { throw CancellationError() }
            if let fingerprint = trust.observedFingerprint { return fingerprint }
            throw CertificateProbeFailure(error, host: endpoint.host, port: endpoint.port)
        }
        // Probe mode must never authenticate or obtain application data.
        throw GlassError.certificateUnavailable
    }

    func makeRequest(_ path: String, method: String = "GET", body: Data? = nil,
                     contentType: String = "application/json", headers: [String: String] = [:], timeout: TimeInterval = 30) -> URLRequest {
        var request = URLRequest(url: endpoint.url(path), timeoutInterval: timeout)
        request.httpMethod = method
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if body != nil { request.setValue(contentType, forHTTPHeaderField: "Content-Type") }
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        return request
    }

    private func data(_ request: URLRequest) async throws -> Data {
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw GlassError.badResponse }
            guard (200...299).contains(http.statusCode) else {
                let details = try? JSONDecoder().decode(ErrorBody.self, from: data)
                throw GlassError.server(http.statusCode, details?.message ?? details?.error ?? "请求失败")
            }
            guard data.count <= 4 * 1024 * 1024 else { throw GlassError.badResponse }
            return data
        } catch {
            if trust.didMismatch { throw GlassError.certificateChanged }
            throw error
        }
    }

    private func json<T: Decodable & Sendable>(_ type: T.Type, _ request: URLRequest) async throws -> T {
        let bytes = try await data(request)
        return try JSONDecoder().decode(type, from: bytes)
    }

    func info() async throws -> ServerInfo {
        let result = try await json(ServerInfo.self, makeRequest("/v1/info"))
        guard result.protocol == 1, result.platform == "windows" else { throw GlassError.protocolMismatch }
        return result
    }

    func pair(code: String, name: String, clientID: String) async throws -> PairResponse {
        let body = try JSONSerialization.data(withJSONObject: ["code": code, "deviceName": name, "clientId": clientID])
        return try await json(PairResponse.self, makeRequest("/v1/pair", method: "POST", body: body, timeout: 75))
    }

    func files() async throws -> [RemoteFile] {
        try await json(FileList.self, makeRequest("/v1/files")).files
    }

    func beginUpload(name: String, size: UInt64, hash: String) async throws -> UploadStatus {
        let body = try JSONSerialization.data(withJSONObject: ["name": name, "size": NSNumber(value: size), "sha256": hash])
        return try await json(UploadStatus.self, makeRequest("/v1/uploads", method: "POST", body: body))
    }

    func uploadStatus(id: String) async throws -> UploadStatus {
        try await json(UploadStatus.self, makeRequest("/v1/uploads/\(try safeID(id))"))
    }

    func uploadChunk(id: String, offset: UInt64, bytes: Data) async throws -> UploadStatus {
        try await json(UploadStatus.self, makeRequest("/v1/uploads/\(try safeID(id))", method: "PUT", body: bytes,
            contentType: "application/octet-stream", headers: ["X-Offset": String(offset)]))
    }

    func completeUpload(id: String) async throws -> UploadCompleted {
        try await json(UploadCompleted.self, makeRequest("/v1/uploads/\(try safeID(id))/complete", method: "POST", body: Data("{}".utf8), timeout: 180))
    }

    func deleteUpload(id: String) async throws {
        _ = try await data(makeRequest("/v1/uploads/\(try safeID(id))", method: "DELETE"))
    }

    func acknowledge(id: String, hash: String) async throws {
        let body = try JSONSerialization.data(withJSONObject: ["sha256": hash])
        _ = try await data(makeRequest("/v1/files/\(try safeID(id))/received", method: "POST", body: body))
    }

    func unpair() async throws { _ = try await data(makeRequest("/v1/pairing", method: "DELETE")) }

    func download(file: RemoteFile, to partial: URL, progress: @escaping @Sendable (UInt64) -> Void) async throws {
        try Task.checkCancellation()
        let exists = FileManager.default.fileExists(atPath: partial.path)
        let existing: UInt64
        if exists { existing = try FileIO.size(of: partial) }
        else { existing = 0 }
        guard existing <= file.size else { throw GlassError.integrity }
        progress(existing)
        if existing == file.size, exists { return }
        let id = try safeID(file.id)
        let request = makeRequest("/v1/files/\(id)/content", headers: existing > 0 ? ["Range": "bytes=\(existing)-"] : [:], timeout: 180)
        let worker = StreamingDownload(endpoint: endpoint, pin: pin, destination: partial, offset: existing,
            expectedSize: file.size, progress: progress)
        try await worker.run(request)
    }

    private func safeID(_ value: String) throws -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_")
        guard !value.isEmpty, value.count <= 128, value.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { throw GlassError.badResponse }
        return value
    }
}

/// Streams directly to a private .part file. A failed connection preserves bytes for a Range retry.
private final class StreamingDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let trust: PinnedTrust
    private let destination: URL
    private let offset: UInt64
    private let expectedSize: UInt64
    private let progress: @Sendable (UInt64) -> Void
    private let lock = NSLock()
    private var cancelled = false
    private var continuation: CheckedContinuation<Void, Error>?
    private var session: URLSession?
    private var task: URLSessionDataTask?
    // All fields below are accessed only on the serial delegate queue after start.
    private var handle: FileHandle?
    private var written: UInt64
    private var failure: Error?
    private var lastProgress = Date.distantPast

    init(endpoint: Endpoint, pin: String, destination: URL, offset: UInt64,
         expectedSize: UInt64, progress: @escaping @Sendable (UInt64) -> Void) {
        trust = PinnedTrust(endpoint: endpoint, pin: pin)
        self.destination = destination
        self.offset = offset
        self.expectedSize = expectedSize
        self.progress = progress
        written = offset
    }

    func run(_ request: URLRequest) async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                lock.withLock {
                    guard !cancelled else { continuation.resume(throwing: CancellationError()); return }
                    do {
                        if !FileManager.default.fileExists(atPath: destination.path) {
                            guard FileManager.default.createFile(atPath: destination.path, contents: nil) else { throw GlassError.disk("无法创建临时文件") }
                        }
                        handle = try FileHandle(forWritingTo: destination)
                        try handle?.seek(toOffset: offset)
                    } catch {
                        try? handle?.close(); handle = nil
                        continuation.resume(throwing: error)
                        return
                    }
                    self.continuation = continuation
                    let queue = OperationQueue()
                    queue.maxConcurrentOperationCount = 1
                    queue.name = "GlassDrop.file-stream"
                    let session = URLSession(configuration: lanSessionConfiguration(), delegate: self, delegateQueue: queue)
                    self.session = session
                    let task = session.dataTask(with: request)
                    self.task = task
                    task.resume()
                }
            }
        } onCancel: { self.cancel() }
    }

    private func cancel() {
        let task = lock.withLock { cancelled = true; return self.task }
        task?.cancel()
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        trust.handle(challenge, completion: completionHandler)
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        trust.handle(challenge, completion: completionHandler)
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse else {
            failure = GlassError.badResponse; completionHandler(.cancel); return
        }
        guard http.statusCode == (offset > 0 ? 206 : 200) else {
            failure = GlassError.server(http.statusCode, offset > 0 ? "断点已失效，请取消后重新接收" : "无法下载文件")
            completionHandler(.cancel); return
        }
        let remaining = expectedSize - offset
        guard http.expectedContentLength >= 0, UInt64(http.expectedContentLength) == remaining else {
            failure = GlassError.integrity; completionHandler(.cancel); return
        }
        if offset > 0 {
            let range = http.value(forHTTPHeaderField: "Content-Range") ?? ""
            guard range == "bytes \(offset)-\(expectedSize - 1)/\(expectedSize)" else {
                failure = GlassError.integrity; completionHandler(.cancel); return
            }
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard failure == nil else { return }
        guard UInt64(data.count) <= expectedSize - written else {
            failure = GlassError.integrity; dataTask.cancel(); return
        }
        do {
            try handle?.write(contentsOf: data)
            written += UInt64(data.count)
            if Date().timeIntervalSince(lastProgress) >= 0.1 || written == expectedSize {
                lastProgress = Date(); progress(written)
            }
        } catch { failure = error; dataTask.cancel() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        do { try handle?.synchronize() } catch { if failure == nil { failure = error } }
        do { try handle?.close() } catch { if failure == nil { failure = error } }
        handle = nil
        let resultError: Error? = trust.didMismatch ? GlassError.certificateChanged : (failure ?? error)
        let continuation = lock.withLock { let value = self.continuation; self.continuation = nil; self.task = nil; self.session = nil; return value }
        session.finishTasksAndInvalidate()
        if let resultError { continuation?.resume(throwing: resultError) }
        else if written != expectedSize { continuation?.resume(throwing: GlassError.integrity) }
        else { progress(written); continuation?.resume() }
    }
}
