import Foundation
import CryptoKit
import CoreTransferable
import UniformTypeIdentifiers

/// Blocking disk work is kept off MainActor; each worker owns its handles.
enum FileIO {
    static let chunkSize = 1024 * 1024

    static func size(of url: URL) throws -> UInt64 {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, size >= 0 else { throw GlassError.disk("请选择普通文件") }
        return UInt64(size)
    }

    static func copyImportedFile(from source: URL, to destination: URL) async throws {
        try await worker {
            let access = source.startAccessingSecurityScopedResource()
            defer { if access { source.stopAccessingSecurityScopedResource() } }
            let result = CoordinatedCopyResult()
            var coordinationError: NSError?
            // File providers (including iCloud Drive) may need to materialize the selected file first.
            NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: source, options: [], error: &coordinationError) { readable in
                do { try copyInChunks(from: readable, to: destination) }
                catch { result.record(error) }
            }
            if let coordinationError { throw coordinationError }
            if let error = result.error { throw error }
            try Task.checkCancellation()
        }
    }

    static func readChunk(from url: URL, offset: UInt64, count: Int) async throws -> Data {
        try await worker {
            try Task.checkCancellation()
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            try handle.seek(toOffset: offset)
            guard let bytes = try handle.read(upToCount: count), bytes.count == count else {
                throw GlassError.disk("源文件读取中断")
            }
            try Task.checkCancellation()
            return bytes
        }
    }

    static func sha256(_ url: URL) async throws -> String {
        try await worker {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            var hash = SHA256()
            while true {
                try Task.checkCancellation()
                guard let data = try handle.read(upToCount: chunkSize), !data.isEmpty else { break }
                hash.update(data: data)
            }
            try Task.checkCancellation()
            return hash.finalize().map { String(format: "%02x", $0) }.joined()
        }
    }

    private static func worker<T: Sendable>(_ operation: @escaping @Sendable () throws -> T) async throws -> T {
        let task = Task.detached(priority: .utility, operation: operation)
        return try await withTaskCancellationHandler {
            let result = try await task.value
            try Task.checkCancellation()
            return result
        } onCancel: { task.cancel() }
    }

    private static func copyInChunks(from source: URL, to destination: URL) throws {
        _ = try size(of: source)
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        guard FileManager.default.createFile(atPath: destination.path, contents: nil) else {
            throw GlassError.disk("无法创建导入文件")
        }
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        do {
            while true {
                try Task.checkCancellation()
                guard let data = try input.read(upToCount: chunkSize), !data.isEmpty else { break }
                try output.write(contentsOf: data)
            }
            try output.synchronize()
        } catch {
            try? output.close()
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
    }
}

private final class CoordinatedCopyResult: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Error?
    var error: Error? { lock.withLock { stored } }
    func record(_ error: Error) { lock.withLock { stored = error } }
}

struct ImportedPhoto: Transferable, Sendable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .data) { received in
            let folder = FileManager.default.temporaryDirectory
                .appendingPathComponent("GlassDropPhotos", isDirectory: true)
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let destination = folder.appendingPathComponent(received.file.lastPathComponent)
            do {
                try await FileIO.copyImportedFile(from: received.file, to: destination)
                return ImportedPhoto(url: destination)
            } catch {
                try? FileManager.default.removeItem(at: folder)
                throw error
            }
        }
    }
}
