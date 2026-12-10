import Foundation
import UniformTypeIdentifiers
import Darwin

/// NSItemProvider is callback based. Each instance is used by exactly one sequential import.
struct ShareAttachment: @unchecked Sendable {
    let provider: NSItemProvider
}

struct ShareImportReport: Sendable {
    let files: [AppGroupInbox.PendingFile]
    let errors: [String]
    var count: Int { files.count }
}

/// Queue contract (also consumed by the containing app):
/// group.com.glassdrop.shared/ShareInbox/<batch UUID>/manifest.json
/// {"version":1,"id":"<batch UUID>","files":[
///   {"id":"<UUID>","name":"<basename>","relativePath":"items/<UUID>","size":123}
/// ]}
/// Only non-hidden UUID directories are committed batches. The whole staging directory
/// is renamed atomically after the manifest and all successful files have been synced.
/// This writer has exactly one outstanding provider callback; its mutable state is never
/// accessed concurrently. The unchecked conformance bridges Foundation's callback API.
final class ShareInboxWriter: @unchecked Sendable {
    static let maximumFiles = 10
    static let maximumFileBytes: Int64 = 4 * 1024 * 1024 * 1024
    static let maximumTotalBytes: Int64 = 8 * 1024 * 1024 * 1024
    // Keep this ordered list in sync with AppGroupInbox in the containing app.
    private static let groupIdentifiers = [
        "group.com.glassdrop.shared",
        "group.4771129cbbea1a3c.1",
        "group.4771129cbbea1a3c.2",
        "group.4771129cbbea1a3c.3",
        "group.4771129cbbea1a3c.4",
        "group.4771129cbbea1a3c.5",
    ]

    private static func sharedContainerURL() -> URL? {
        for identifier in groupIdentifiers {
            if let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier) {
                return container
            }
        }
        return nil
    }

    typealias FileRepresentationCompletion = @Sendable (URL?, Error?) -> Void
    typealias FileRepresentationLoader = @Sendable (@escaping FileRepresentationCompletion) -> Void

    private struct Entry: Encodable {
        let id: UUID
        let name: String
        let relativePath: String
        let size: Int64
    }
    private struct Manifest: Encodable {
        let version = 1
        let id: UUID
        let files: [Entry]
    }
    private struct CopyFailure: Error {
        let underlying: Error
    }
    private struct ImportFailure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private let batchID: UUID
    private let containerURL: URL
    private let inboxFD: Int32
    private let stagingFD: Int32
    private let itemsFD: Int32
    private let stagingName: String
    private var entries = [Entry]()
    private var totalBytes: Int64 = 0
    private var committed = false

    private init(containerURL: URL? = nil) throws {
        let id = UUID()
        guard let container = containerURL ?? Self.sharedContainerURL() else {
            throw ImportFailure(message: "无法访问共享空间。请确认主 App 与分享扩展至少共同获授权一个 App Group。")
        }
        let canonical = container.resolvingSymlinksInPath().standardizedFileURL
        let groupFD = open(canonical.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard groupFD >= 0 else { throw Self.diskError("无法打开共享空间") }
        defer { close(groupFD) }
        let inbox = try Self.directory("ShareInbox", in: groupFD)
        let name = ".staging-\(id.uuidString)"
        let stage: Int32
        do {
            // Unlike the shared inbox, a staging directory must be newly created.
            guard mkdirat(inbox, name, 0o700) == 0 else { throw Self.diskError("无法创建接收批次") }
            stage = openat(inbox, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard stage >= 0 else {
                unlinkat(inbox, name, AT_REMOVEDIR)
                throw Self.diskError("无法打开接收批次")
            }
        } catch {
            close(inbox)
            throw error
        }
        let items: Int32
        do { items = try Self.directory("items", in: stage) }
        catch {
            close(stage)
            unlinkat(inbox, name, AT_REMOVEDIR)
            close(inbox)
            throw error
        }
        batchID = id
        self.containerURL = canonical
        inboxFD = inbox
        stagingFD = stage
        itemsFD = items
        stagingName = name
    }

    deinit {
        if !committed {
            // Remove only this writer's own unpublished files. Never touch other batches.
            for entry in entries { unlinkat(itemsFD, entry.id.uuidString, 0) }
            unlinkat(stagingFD, "manifest.json", 0)
            unlinkat(stagingFD, "manifest.tmp", 0)
            unlinkat(stagingFD, "items", AT_REMOVEDIR)
            unlinkat(inboxFD, stagingName, AT_REMOVEDIR)
        }
        close(itemsFD)
        close(stagingFD)
        close(inboxFD)
    }

    static func receive(_ attachments: [ShareAttachment], omitted: Int) async -> ShareImportReport {
        var errors = [String]()
        if omitted > 0 { errors.append("超过 10 个文件的限制，另有 \(omitted) 个文件未加入。请分批分享。") }
        guard !attachments.isEmpty else {
            return ShareImportReport(files: [], errors: errors + ["没有收到可用的文件附件。请在「照片」或「文件」中选择文件后分享。"])
        }
        do {
            let writer = try ShareInboxWriter()
            for (index, attachment) in attachments.prefix(maximumFiles).enumerated() {
                do { try await writer.receive(attachment.provider) }
                catch {
                    let label = safeBasename(attachment.provider.suggestedName ?? "文件 \(index + 1)")
                    errors.append("\(label)：\(error.localizedDescription)")
                }
            }
            guard !writer.entries.isEmpty else { return ShareImportReport(files: [], errors: errors) }
            let files = try writer.pendingFiles()
            try writer.commit()
            return ShareImportReport(files: files, errors: errors)
        } catch {
            return ShareImportReport(files: [], errors: errors + ["无法保存分享队列：\(error.localizedDescription)。请重新分享这些文件。"])
        }
    }

    private func receive(_ provider: NSItemProvider) async throws {
        // Files may advertise only public.item; Photos usually advertises a concrete
        // public.movie / public.image subtype. Try file representations before file URLs.
        let identifiers = provider.registeredTypeIdentifiers.filter { identifier in
            guard let type = UTType(identifier) else { return identifier == UTType.item.identifier }
            return type.conforms(to: .item) && !type.conforms(to: .url) && !type.conforms(to: .directory)
        }
        var lastError: Error = ImportFailure(message: "该附件没有可读取的文件表示。")
        let suggestedName = provider.suggestedName
        let attachment = ShareAttachment(provider: provider)
        for identifier in identifiers.prefix(8) {
            do {
                try await loadFileRepresentation(suggestedName: suggestedName) { completion in
                    _ = attachment.provider.loadFileRepresentation(forTypeIdentifier: identifier) { url, error in
                        completion(url, error as Error?)
                    }
                }
                return
            } catch let failure as CopyFailure {
                throw failure.underlying
            } catch { lastError = error }
        }
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { [self] item, error in
                    guard let url = item as? URL, url.isFileURL else {
                        continuation.resume(throwing: (error as Error?) ?? ImportFailure(message: "附件不是本地文件 URL。"))
                        return
                    }
                    do {
                        try self.copyCoordinated(url, suggestedName: suggestedName)
                        continuation.resume()
                    } catch { continuation.resume(throwing: error) }
                }
            }
            return
        }
        throw lastError
    }

    private func loadFileRepresentation(suggestedName: String?, load: FileRepresentationLoader) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            load { [self] url, error in
                guard let url else {
                    continuation.resume(throwing: error ?? ImportFailure(message: "无法读取附件文件。"))
                    return
                }
                do {
                    // This completion must consume the temporary URL before returning.
                    // Do not dispatch/Task/await the copy or resume before it has finished.
                    try self.copyCoordinated(url, suggestedName: suggestedName)
                    continuation.resume()
                } catch { continuation.resume(throwing: CopyFailure(underlying: error)) }
            }
        }
    }

    /// Standalone Darwin regression tests inject their own container and callback.
    /// The extension UI never uses this entry point or an injected App Group path.
    static func receiveFileRepresentationForTesting(in containerURL: URL, suggestedName: String? = nil,
                                                    load: FileRepresentationLoader) async throws -> ShareImportReport {
        let writer = try ShareInboxWriter(containerURL: containerURL)
        try await writer.loadFileRepresentation(suggestedName: suggestedName, load: load)
        let files = try writer.pendingFiles()
        try writer.commit()
        return ShareImportReport(files: files, errors: [])
    }

    private func copyCoordinated(_ source: URL, suggestedName: String?) throws {
        // Validate the requested URL before NSFileCoordinator can normalize dot components
        // or resolve a custom symlink. Only verified, protected root aliases are equivalent.
        _ = try Self.rawPathComponents(source)
        let access = source.startAccessingSecurityScopedResource()
        defer { if access { source.stopAccessingSecurityScopedResource() } }
        let requestedPath = try Self.sourcePathComponents(source)
        var coordinationError: NSError?
        let result = CoordinatedResult()
        NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: source, options: [], error: &coordinationError) { readable in
            let readableAccess = readable != source && readable.startAccessingSecurityScopedResource()
            defer { if readableAccess { readable.stopAccessingSecurityScopedResource() } }
            do {
                guard try Self.sourcePathComponents(readable) == requestedPath else {
                    throw ImportFailure(message: "文件路径在准备时发生变化或包含符号链接，请重新分享。")
                }
                try self.copy(readable, suggestedName: suggestedName)
                result.succeeded = true
            } catch { result.error = error }
        }
        if result.succeeded { return }
        if let coordinationError { throw coordinationError }
        if let error = result.error { throw error }
        throw ImportFailure(message: "文件提供方未能准备文件，请重试。")
    }

    private func copy(_ source: URL, suggestedName: String?) throws {
        // The provider URL is opened only inside its NSFileCoordinator accessor and while
        // its security scope is active. Some iOS File Provider directories deny descriptor-
        // relative traversal from `/` with EPERM despite allowing the coordinated URL itself.
        let input = try Self.openRegularFile(source, allowCoordinatedPathFallback: true)
        defer { close(input) }
        var info = stat()
        guard fstat(input, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_size >= 0 else {
            throw ImportFailure(message: "不支持目录、符号链接或特殊文件。")
        }
        let expected = Int64(info.st_size)
        try checkSize(expected)
        let id = UUID()
        let temporaryName = ".\(id.uuidString).tmp"
        let output = openat(itemsFD, temporaryName, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard output >= 0 else { throw Self.diskError("无法创建接收文件") }
        var moved = false
        defer {
            close(output)
            if !moved { unlinkat(itemsFD, temporaryName, 0) }
        }
        var buffer = [UInt8](repeating: 0, count: 1024 * 1024)
        var copied: Int64 = 0
        while true {
            let count = buffer.withUnsafeMutableBytes { Darwin.read(input, $0.baseAddress, $0.count) }
            if count < 0 {
                if errno == EINTR { continue }
                throw Self.diskError("读取文件失败")
            }
            if count == 0 { break }
            copied += Int64(count)
            try checkSize(copied)
            try buffer.withUnsafeBytes { bytes in
                guard let base = bytes.baseAddress else { return }
                try Self.writeAll(output, bytes: base, count: count)
            }
        }
        var after = stat()
        guard fstat(input, &after) == 0, copied == expected, after.st_size == info.st_size,
              after.st_mtimespec.tv_sec == info.st_mtimespec.tv_sec,
              after.st_mtimespec.tv_nsec == info.st_mtimespec.tv_nsec else {
            throw ImportFailure(message: "文件在复制时发生变化，请重试。")
        }
        guard fsync(output) == 0 else { throw Self.diskError("无法完成文件写入") }
        guard renameat(itemsFD, temporaryName, itemsFD, id.uuidString) == 0 else {
            throw Self.diskError("无法提交接收文件")
        }
        moved = true
        let original = source.lastPathComponent
        // Prefer the provider's display name, adding an extension from the file URL if needed.
        var name = Self.safeBasename(suggestedName?.isEmpty == false ? suggestedName! : original)
        if (name as NSString).pathExtension.isEmpty, !source.pathExtension.isEmpty {
            name = Self.safeBasename(name + "." + source.pathExtension)
        }
        entries.append(Entry(id: id, name: name, relativePath: "items/\(id.uuidString)", size: copied))
        totalBytes += copied
    }

    private func checkSize(_ size: Int64) throws {
        guard size <= Self.maximumFileBytes else { throw ImportFailure(message: "单个文件超过 4 GiB。") }
        guard size <= Self.maximumTotalBytes - totalBytes else { throw ImportFailure(message: "本次分享合计超过 8 GiB，请分批发送。") }
    }

    /// Capture identity before publication so another process can acknowledge the batch
    /// while this window still retains the file ID needed to read its durable receipt.
    private func pendingFiles() throws -> [AppGroupInbox.PendingFile] {
        try entries.map { entry in
            var info = stat()
            guard fstatat(itemsFD, entry.id.uuidString, &info, AT_SYMLINK_NOFOLLOW) == 0,
                  (info.st_mode & S_IFMT) == S_IFREG, info.st_size == entry.size else {
                throw Self.diskError("分享副本在发布前发生变化")
            }
            let url = containerURL.appendingPathComponent("ShareInbox", isDirectory: true)
                .appendingPathComponent(batchID.uuidString, isDirectory: true)
                .appendingPathComponent(entry.relativePath)
            return AppGroupInbox.PendingFile(id: entry.id, batchID: batchID, name: entry.name,
                url: url, size: UInt64(entry.size), device: Int32(info.st_dev), inode: UInt64(info.st_ino))
        }
    }

    private func commit() throws {
        let manifest = try JSONEncoder().encode(Manifest(id: batchID, files: entries))
        let file = openat(stagingFD, "manifest.tmp", O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard file >= 0 else { throw Self.diskError("无法创建队列清单") }
        defer { close(file) }
        try manifest.withUnsafeBytes { bytes in
            if let base = bytes.baseAddress { try Self.writeAll(file, bytes: base, count: bytes.count) }
        }
        guard fsync(file) == 0,
              renameat(stagingFD, "manifest.tmp", stagingFD, "manifest.json") == 0,
              fsync(itemsFD) == 0, fsync(stagingFD) == 0 else {
            throw Self.diskError("无法完成队列清单")
        }
        guard renameat(inboxFD, stagingName, inboxFD, batchID.uuidString) == 0 else {
            throw Self.diskError("无法发布接收批次")
        }
        committed = true
        // The successful rename is the visibility boundary. A later directory-sync error
        // must not delete an already visible batch or falsely ask the user to reshare it.
        _ = fsync(inboxFD)
    }

    private static func directory(_ name: String, in parent: Int32) throws -> Int32 {
        if mkdirat(parent, name, 0o700) != 0, errno != EEXIST { throw diskError("无法创建共享目录") }
        let fd = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw diskError("共享目录不安全或不可读取") }
        return fd
    }

    private static func rawPathComponents(_ source: URL) throws -> [String] {
        guard source.isFileURL, let url = URLComponents(url: source, resolvingAgainstBaseURL: true),
              url.host == nil || url.host == "" || url.host?.lowercased() == "localhost",
              url.user == nil, url.password == nil, url.port == nil, url.query == nil, url.fragment == nil,
              let path = url.percentEncodedPath.removingPercentEncoding,
              path.hasPrefix("/"), !path.contains("\0") else {
            throw ImportFailure(message: "只接受有效的本地文件路径。")
        }
        // Do not standardize or resolve the provider URL: that would hide traversal or
        // symlinks before our descriptor-relative checks. Decode once, including %2E/%2F.
        let components = path.split(separator: "/").map(String.init)
        guard !components.isEmpty, !components.contains(".."), !components.contains(".") else {
            throw ImportFailure(message: "文件路径包含不安全的跳转。")
        }
        return components
    }

    private static func expandSystemAlias(_ components: [String], root: Int32) throws -> [String] {
        guard let alias = components.first, alias == "var" || alias == "tmp" else { return components }
        var info = stat()
        guard fstatat(root, alias, &info, AT_SYMLINK_NOFOLLOW) == 0 else { throw diskError("无法检查系统目录别名") }
        // A real root directory needs no translation. Never resolve arbitrary link targets.
        guard (info.st_mode & S_IFMT) == S_IFLNK else { return components }
        var buffer = [CChar](repeating: 0, count: 128)
        let count = buffer.withUnsafeMutableBufferPointer { readlinkat(root, alias, $0.baseAddress!, $0.count) }
        guard count > 0, count < buffer.count else { throw diskError("无法检查系统目录别名") }
        let target = String(decoding: buffer.prefix(count).map { UInt8(bitPattern: $0) }, as: UTF8.self)
        let prefix: [String]
        switch (alias, target) {
        case ("var", "private/var"), ("var", "/private/var"):
            prefix = ["private", "var"]
        case ("tmp", "private/tmp"), ("tmp", "/private/tmp"):
            prefix = ["private", "tmp"]
        case ("tmp", "private/var/tmp"), ("tmp", "/private/var/tmp"):
            prefix = ["private", "var", "tmp"]
        case ("tmp", "var/tmp"), ("tmp", "/var/tmp"):
            prefix = try expandSystemAlias(["var", "tmp"], root: root)
        default:
            throw ImportFailure(message: "系统目录别名指向非受支持的位置。")
        }
        // /var and /tmp at the protected filesystem root are the ONLY exceptions.
        // A file or folder named var/tmp anywhere inside an attachment is still no-follow.
        return prefix + Array(components.dropFirst())
    }

    /// Internal visibility also lets standalone macOS tests exercise the real path checks.
    static func sourcePathComponents(_ source: URL) throws -> [String] {
        let components = try rawPathComponents(source)
        let root = open("/", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard root >= 0 else { throw diskError("无法读取文件路径") }
        defer { close(root) }
        return try expandSystemAlias(components, root: root)
    }

    static func shouldUseCoordinatedPathFallback(for error: Int32) -> Bool {
        error == EPERM || error == EACCES
    }

    static func openRegularFile(_ source: URL, allowCoordinatedPathFallback: Bool = false) throws -> Int32 {
        let raw = try rawPathComponents(source)
        var directoryFD = open("/", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directoryFD >= 0 else { throw diskError("无法读取文件路径") }
        defer { close(directoryFD) }
        let components = try expandSystemAlias(raw, root: directoryFD)
        // Open every component relative to its validated directory descriptor. O_NOFOLLOW
        // prevents custom symlinks in parent directories and the final file, including races.
        for component in components.dropLast() {
            let next = openat(directoryFD, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard next >= 0 else {
                let traversalError = errno
                guard allowCoordinatedPathFallback && Self.shouldUseCoordinatedPathFallback(for: traversalError) else {
                    throw ImportFailure(message: "文件路径含符号链接或不可访问的目录（\(traversalError)）。")
                }
                // This fallback is used only from the NSFileCoordinator accessor while the
                // provider's security-scoped URL is open. Keep O_NOFOLLOW on the leaf and
                // validate the descriptor below; do not fall back for ELOOP/ENOTDIR.
                let descriptor = open(source.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
                guard descriptor >= 0 else { throw diskError("授权文件提供器路径不可读取") }
                return try Self.validateRegularFile(descriptor)
            }
            close(directoryFD)
            directoryFD = next
        }
        let fd = openat(directoryFD, components.last!, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw diskError("无法读取普通文件（不支持符号链接）") }
        return try Self.validateRegularFile(fd)
    }

    private static func validateRegularFile(_ descriptor: Int32) throws -> Int32 {
        var info = stat()
        guard fstat(descriptor, &info) == 0 else {
            let error = diskError("无法检查接收文件")
            close(descriptor)
            throw error
        }
        guard (info.st_mode & S_IFMT) == S_IFREG, info.st_size >= 0 else {
            close(descriptor)
            throw ImportFailure(message: "不支持目录、符号链接或特殊文件。")
        }
        return descriptor
    }

    private static func writeAll(_ file: Int32, bytes: UnsafeRawPointer, count: Int) throws {
        var offset = 0
        while offset < count {
            let written = Darwin.write(file, bytes.advanced(by: offset), count - offset)
            if written < 0, errno == EINTR { continue }
            guard written > 0 else { throw diskError("写入文件失败（请检查可用空间）") }
            offset += written
        }
    }

    private static func safeBasename(_ name: String) -> String {
        let forbidden = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/\\:"))
        let cleaned = name.precomposedStringWithCanonicalMapping.unicodeScalars.map {
            forbidden.contains($0) ? "_" : String($0)
        }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
        var result = ""
        for character in cleaned {
            if result.utf8.count + String(character).utf8.count > 200 { break }
            result.append(character)
        }
        return result.isEmpty || result == "." || result == ".." ? "共享文件" : result
    }

    private static func diskError(_ message: String) -> ImportFailure {
        let code = errno
        return ImportFailure(message: "\(message)（\(code)）。")
    }
}

/// NSFileCoordinator invokes this accessor synchronously; no reference escapes it.
private final class CoordinatedResult: @unchecked Sendable {
    var error: Error?
    var succeeded = false
}
