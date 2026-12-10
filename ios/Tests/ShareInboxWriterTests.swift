import Foundation
import UniformTypeIdentifiers
import Darwin

// macOS CLI only; no real App Group, UIKit, signing, network, or iOS Simulator is required.
// swiftc -swift-version 6 -strict-concurrency=complete \
//   ios/GlassDrop/AppGroupInbox.swift ios/GlassDropShareExtension/ShareInboxWriter.swift \
//   ios/Tests/ShareInboxWriterTests.swift \
//   -o build/share-inbox-writer-tests
// build/share-inbox-writer-tests

private final class CallbackLifetimeProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var removed = false
    private var failure: String?

    func removeAfterCompletion(_ source: URL) {
        do {
            try FileManager.default.removeItem(at: source)
            lock.withLock { removed = true }
        } catch {
            let message = error.localizedDescription
            lock.withLock { failure = message }
        }
    }

    var state: (Bool, String?) { lock.withLock { (removed, failure) } }
}

@main
struct ShareInboxWriterTests {
    private struct Manifest: Decodable {
        let version: Int
        let id: UUID
        let files: [Entry]
    }
    private struct Entry: Decodable {
        let id: UUID
        let name: String
        let relativePath: String
        let size: Int64
    }

    static func expect(_ condition: @autoclosure () -> Bool, _ label: String) throws {
        guard condition() else { throw NSError(domain: "ShareInboxWriterTests", code: 1,
                                               userInfo: [NSLocalizedDescriptionKey: label]) }
        print("PASS: " + label)
    }

    static func rejectPath(_ source: URL, _ label: String) throws {
        var rejected = false
        do {
            let file = try ShareInboxWriter.openRegularFile(source)
            close(file)
        } catch { rejected = true }
        try expect(rejected, label)
    }

    static func expectRejected(_ label: String, action: @Sendable () async throws -> Void) async throws {
        var rejected = false
        do { try await action() } catch { rejected = true }
        try expect(rejected, label)
    }

    static func readSmallFile(_ source: URL) throws -> Data {
        let file = try ShareInboxWriter.openRegularFile(source)
        defer { close(file) }
        var buffer = [UInt8](repeating: 0, count: 1024)
        let count = buffer.withUnsafeMutableBytes { Darwin.read(file, $0.baseAddress, $0.count) }
        guard count >= 0 else { throw NSError(domain: "ShareInboxWriterTests", code: Int(errno)) }
        return Data(buffer.prefix(count))
    }

    static func container(in parent: URL, named name: String) throws -> URL {
        let directory = parent.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        return directory
    }

    static func main() async throws {
        let name = "GlassDropShareInboxTests-" + UUID().uuidString
        let varRoot = URL(fileURLWithPath: "/var/tmp", isDirectory: true).appendingPathComponent(name, isDirectory: true)
        let tmpRoot = URL(fileURLWithPath: "/tmp", isDirectory: true).appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: varRoot, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: varRoot) }
        try FileManager.default.createDirectory(at: tmpRoot, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }
        // Resolving aliases is used ONLY to construct expected test paths, never by the writer.
        let canonicalVarRoot = varRoot.resolvingSymlinksInPath()
        let canonicalTmpRoot = tmpRoot.resolvingSymlinksInPath()
        let marker = Data("Files/Photos provider URL".utf8)
        let varSource = varRoot.appendingPathComponent("source.mov")
        let tmpSource = tmpRoot.appendingPathComponent("source.jpg")
        try marker.write(to: varSource)
        try marker.write(to: tmpSource)
        let canonicalVarSource = canonicalVarRoot.appendingPathComponent("source.mov")
        let canonicalTmpSource = canonicalTmpRoot.appendingPathComponent("source.jpg")
        let varPath = try ShareInboxWriter.sourcePathComponents(varSource)
        let canonicalVarPath = try ShareInboxWriter.sourcePathComponents(canonicalVarSource)
        let tmpPath = try ShareInboxWriter.sourcePathComponents(tmpSource)
        let canonicalTmpPath = try ShareInboxWriter.sourcePathComponents(canonicalTmpSource)
        try expect(varPath == canonicalVarPath, "/var is equivalent only to its verified protected system target")
        try expect(tmpPath == canonicalTmpPath, "/tmp is equivalent only to its verified protected system target")
        let varData = try readSmallFile(varSource)
        let tmpData = try readSmallFile(tmpSource)
        let canonicalData = try readSmallFile(canonicalVarSource)
        try expect(varData == marker && tmpData == marker && canonicalData == marker,
                   "regular files remain readable through /var, /tmp, and canonical URLs")
        try expect(ShareInboxWriter.shouldUseCoordinatedPathFallback(for: EPERM),
                   "coordinated provider URL fallback handles sandbox EPERM")
        try expect(ShareInboxWriter.shouldUseCoordinatedPathFallback(for: EACCES),
                   "coordinated provider URL fallback handles sandbox EACCES")
        try expect(!ShareInboxWriter.shouldUseCoordinatedPathFallback(for: ELOOP) &&
                   !ShareInboxWriter.shouldUseCoordinatedPathFallback(for: ENOTDIR),
                   "symlink and non-directory traversal failures never use the coordinated path fallback")

        let directory = try container(in: varRoot, named: "real-directory")
        try marker.write(to: directory.appendingPathComponent("inside.mov"))
        let linkedFile = varRoot.appendingPathComponent("linked.mov")
        let linkedDirectory = varRoot.appendingPathComponent("linked-directory")
        let nestedAlias = varRoot.appendingPathComponent("tmp")
        try FileManager.default.createSymbolicLink(at: linkedFile, withDestinationURL: varSource)
        try FileManager.default.createSymbolicLink(at: linkedDirectory, withDestinationURL: directory)
        try FileManager.default.createSymbolicLink(at: nestedAlias, withDestinationURL: directory)
        try rejectPath(linkedFile, "custom final-file symlinks are rejected")
        try rejectPath(linkedDirectory.appendingPathComponent("inside.mov"), "custom parent-directory symlinks are rejected")
        try rejectPath(nestedAlias.appendingPathComponent("inside.mov"), "an attachment directory named tmp is not a trusted root alias")
        try rejectPath(directory, "directories cannot masquerade as ordinary files")
        let fifo = varRoot.appendingPathComponent("fifo")
        try expect(mkfifo(fifo.path, 0o600) == 0, "FIFO fixture created without opening it")
        try rejectPath(fifo, "special files are rejected without blocking on read")
        // Build raw file URLs, rather than standardized paths that would erase the attack.
        let rawBase = "file:///var/tmp/" + name
        for suffix in ["/real-directory/../source.mov", "/real-directory/./inside.mov", "/real-directory/%2E%2E/source.mov"] {
            try rejectPath(URL(string: rawBase + suffix)!, "reject literal or encoded traversal: " + suffix)
        }
        try rejectPath(URL(string: "file://elsewhere.invalid/var/tmp/" + name + "/source.mov")!,
                       "remote file URL hosts cannot be silently treated as local paths")
        try rejectPath(URL(string: "file:///tmp/bad%00.mov")!, "decoded NUL bytes are rejected")
        try rejectPath(URL(string: "https://example.invalid/source.mov")!, "non-file provider URLs are rejected")

        let lifetimeContainer = try container(in: canonicalVarRoot, named: "lifetime-container")
        let ephemeral = varRoot.appendingPathComponent("provider-ephemeral.mov")
        let payload = Data(repeating: 0xA5, count: 2 * 1024 * 1024 + 37)
        try payload.write(to: ephemeral)
        let probe = CallbackLifetimeProbe()
        let report = try await ShareInboxWriter.receiveFileRepresentationForTesting(in: lifetimeContainer, suggestedName: "影片") { completion in
            completion(ephemeral, nil)
            // This is the exact URL lifetime promised by loadFileRepresentation: after
            // its receiver callback returns the provider may immediately remove the file.
            probe.removeAfterCompletion(ephemeral)
        }
        let state = probe.state
        try expect(state.0 && state.1 == nil && !FileManager.default.fileExists(atPath: ephemeral.path),
                   "provider removes the temporary source immediately after callback return")
        let inbox = lifetimeContainer.appendingPathComponent("ShareInbox", isDirectory: true)
        let batches = try FileManager.default.contentsOfDirectory(at: inbox, includingPropertiesForKeys: nil)
        try expect(report.count == 1 && report.errors.isEmpty && batches.count == 1,
                   "synchronous callback copy publishes exactly one batch without leftover staging")
        let batch = batches[0]
        let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: batch.appendingPathComponent("manifest.json")))
        try expect(manifest.version == 1 && manifest.id.uuidString == batch.lastPathComponent && manifest.files.count == 1,
                   "manifest v1 batch identifier and file count remain compatible with the containing app")
        let entry = manifest.files[0]
        try expect(entry.relativePath == "items/" + entry.id.uuidString && entry.name == "影片.mov" && entry.size == Int64(payload.count),
                   "manifest keeps UUID items path, safe display name, and exact streamed size")
        let stored = try Data(contentsOf: batch.appendingPathComponent(entry.relativePath))
        try expect(stored == payload, "all streamed bytes survive after the provider URL has expired")

        let symlinkContainer = try container(in: canonicalVarRoot, named: "symlink-container")
        try await expectRejected("NSFileCoordinator cannot normalize a custom source symlink into an accepted attachment") {
            _ = try await ShareInboxWriter.receiveFileRepresentationForTesting(in: symlinkContainer) { completion in
                completion(linkedFile, nil)
            }
        }
        let symlinkInbox = symlinkContainer.appendingPathComponent("ShareInbox", isDirectory: true)
        let rejectedBatches = try FileManager.default.contentsOfDirectory(at: symlinkInbox, includingPropertiesForKeys: nil)
        try expect(rejectedBatches.isEmpty, "rejected custom symlink leaves no visible batch or unpublished files")
        let traversalContainer = try container(in: canonicalVarRoot, named: "traversal-container")
        let traversal = URL(string: rawBase + "/real-directory/../source.mov")!
        try await expectRejected("original traversal is rejected before file coordination can standardize it") {
            _ = try await ShareInboxWriter.receiveFileRepresentationForTesting(in: traversalContainer) { completion in
                completion(traversal, nil)
            }
        }

        let sparse = varRoot.appendingPathComponent("too-large.mov")
        let sparseFD = open(sparse.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        try expect(sparseFD >= 0, "oversize sparse-file fixture created")
        let truncated = ftruncate(sparseFD, off_t(ShareInboxWriter.maximumFileBytes + 1))
        close(sparseFD)
        try expect(truncated == 0, "sparse fixture exceeds 4 GiB without allocating 4 GiB of contents")
        let limitContainer = try container(in: canonicalVarRoot, named: "limit-container")
        try await expectRejected("4 GiB limit is enforced before copying an oversized provider file") {
            _ = try await ShareInboxWriter.receiveFileRepresentationForTesting(in: limitContainer) { completion in
                completion(sparse, nil)
            }
        }
        let limitInbox = limitContainer.appendingPathComponent("ShareInbox", isDirectory: true)
        let oversizeBatches = try FileManager.default.contentsOfDirectory(at: limitInbox, includingPropertiesForKeys: nil)
        try expect(oversizeBatches.isEmpty, "oversize failure removes only its own unpublished staging batch")
        print("PASS: all standalone share inbox writer regressions")
        print("NOT COVERED: real security-scope grants, iOS sandbox/App Group signing, Files/Photos UI, or UIKit lifecycle")
    }
}
