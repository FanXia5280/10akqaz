import Foundation
import CryptoKit
import CoreTransferable
import UniformTypeIdentifiers
import Darwin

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
            let sourceSize = try size(of: source)
            guard sourceSize <= 4 * 1024 * 1024 * 1024 else { throw GlassError.disk("单个文件超过 4 GiB，请选择较小的文件。") }
            let result = CoordinatedCopyResult()
            var coordinationError: NSError?
            // File providers (including iCloud Drive) may need to materialize the selected file first.
            NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: source, options: [], error: &coordinationError) { readable in
                do { try copyInChunks(from: readable, to: destination); result.recordSuccess() }
                catch { result.record(error) }
            }
            if let coordinationError { throw coordinationError }
            if let error = result.error { throw error }
            guard result.completed else { throw GlassError.disk("文件提供方尚未准备好文件，请重试。") }
            try Task.checkCancellation()
        }
    }

    static func readChunk(from url: URL, offset: UInt64, count: Int) async throws -> Data {
        try await worker {
            try Task.checkCancellation()
            let handle = try openForReading(url)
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
            let handle = try openForReading(url)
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

    private static func openForReading(_ url: URL) throws -> FileHandle {
        guard url.isFileURL else { throw GlassError.disk("请选择本地普通文件") }
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw GlassError.disk("无法读取文件，请确认文件已下载到本机并可访问。") }
        var info = stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            close(descriptor)
            throw GlassError.disk("不支持目录、符号链接或特殊文件")
        }
        return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }

    private static func copyInChunks(from source: URL, to destination: URL) throws {
        let expected = try size(of: source)
        guard expected <= 4 * 1024 * 1024 * 1024 else { throw GlassError.disk("单个文件超过 4 GiB，请选择较小的文件。") }
        let input = try openForReading(source)
        defer { try? input.close() }
        guard FileManager.default.createFile(atPath: destination.path, contents: nil) else {
            throw GlassError.disk("无法创建导入文件")
        }
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        var copied: UInt64 = 0
        do {
            while true {
                try Task.checkCancellation()
                guard let data = try input.read(upToCount: chunkSize), !data.isEmpty else { break }
                guard UInt64(data.count) <= expected - copied else { throw GlassError.disk("源文件在导入时变大，请重试。") }
                try output.write(contentsOf: data)
                copied += UInt64(data.count)
            }
            guard copied == expected, try size(of: source) == expected else {
                throw GlassError.disk("源文件在导入时发生变化，请重试。")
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
    private var didComplete = false
    var error: Error? { lock.withLock { stored } }
    var completed: Bool { lock.withLock { didComplete } }
    func record(_ error: Error) { lock.withLock { stored = error } }
    func recordSuccess() { lock.withLock { didComplete = true } }
}

struct ImportedPhoto: Transferable, Sendable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in
            try await importFile(received.file)
        }
        FileRepresentation(importedContentType: .image) { received in
            try await importFile(received.file)
        }
        FileRepresentation(importedContentType: .item) { received in
            try await importFile(received.file)
        }
    }

    private static func importFile(_ source: URL) async throws -> ImportedPhoto {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("GlassDropPhotos", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let destination = folder.appendingPathComponent(source.lastPathComponent)
        do {
            try await FileIO.copyImportedFile(from: source, to: destination)
            return ImportedPhoto(url: destination)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }
}
