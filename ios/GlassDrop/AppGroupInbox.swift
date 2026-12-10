import Foundation
import Darwin

/// The extension atomically publishes manifest v1. Reading never moves or deletes its
/// files: the App Group remains the durable queue across disconnects and app restarts.
/// Only an explicit success/cancel acknowledgement can consume an item.
enum AppGroupInbox {
    static let groupIdentifier = "group.com.glassdrop.shared"
    private static let fallbackGroupIdentifiers = [
        "group.4771129cbbea1a3c.1",
        "group.4771129cbbea1a3c.2",
        "group.4771129cbbea1a3c.3",
        "group.4771129cbbea1a3c.4",
        "group.4771129cbbea1a3c.5",
    ]
    private static let maximumManifestBytes = 1024 * 1024

    static var groupIdentifiers: [String] { [groupIdentifier] + fallbackGroupIdentifiers }

    static var activeGroupIdentifier: String? {
        groupIdentifiers.first {
            FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) != nil
        }
    }

    static var containerURL: URL? {
        guard let identifier = activeGroupIdentifier else { return nil }
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier)
    }

    private static func sharedContainerURL() -> URL? { containerURL }

    struct PendingFile: Sendable {
        let id: UUID
        let batchID: UUID
        let name: String
        let url: URL
        let size: UInt64
        let device: Int32
        let inode: UInt64
    }

    struct ReadResult: Sendable {
        let files: [PendingFile]
        let errors: [String]
        var acknowledgedFiles: [PendingFile] = []
    }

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
    private struct Receipt: Codable {
        let version: Int
        let id: UUID
        let batchID: UUID
        let size: UInt64
    }

    static func readPending() -> ReadResult {
        guard let container = sharedContainerURL() else {
            return ReadResult(files: [], errors: ["无法访问系统分享队列。主 App 与分享扩展至少需要一个相同且有效的 App Group 授权。"])
        }
        return readPending(in: container)
    }

    /// An explicit container is used by the isolated filesystem regressions, not the UI.
    static func readPending(in container: URL) -> ReadResult {
        var pending: [PendingFile] = []
        var acknowledgedFiles: [PendingFile] = []
        var errors: [String] = []
        do {
            let (root, inboxFD) = try openInbox(in: container)
            defer { close(inboxFD) }
            let names = try FileManager.default.contentsOfDirectory(atPath: root.path).sorted()
            var ids = Set<UUID>()
            for name in names {
                guard let batchID = UUID(uuidString: name), batchID.uuidString == name else { continue }
                do {
                    let batchFD = try openDirectory(name, in: inboxFD)
                    defer { close(batchFD) }
                    let manifest = try readManifest(in: batchFD, id: batchID)
                    let itemsFD = try openDirectory("items", in: batchFD)
                    defer { close(itemsFD) }
                    let completedFD = openat(batchFD, "completed", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                    if completedFD < 0, errno != ENOENT { throw diskError("确认记录目录不安全或不可读取") }
                    defer { if completedFD >= 0 { close(completedFD) } }
                    for entry in manifest.files {
                        do {
                            let acknowledged = completedFD >= 0 ? try hasReceipt(entry, batchID: batchID, in: completedFD) : false
                            if acknowledged {
                                var info = stat()
                                if fstatat(itemsFD, entry.id.uuidString, &info, AT_SYMLINK_NOFOLLOW) != 0 {
                                    if errno == ENOENT { continue }
                                    throw diskError("已确认的分享副本暂时无法检查")
                                }
                            }
                            let fileFD = try openRegular(entry.id.uuidString, in: itemsFD)
                            defer { close(fileFD) }
                            var info = stat()
                            guard fstat(fileFD, &info) == 0, info.st_size == entry.size else {
                                throw InboxError.invalid("分享文件大小发生变化")
                            }
                            guard ids.insert(entry.id).inserted else { throw InboxError.invalid("分享文件 ID 重复") }
                            let url = root.appendingPathComponent(name, isDirectory: true)
                                .appendingPathComponent(entry.relativePath)
                            let file = PendingFile(id: entry.id, batchID: batchID, name: entry.name, url: url,
                                size: UInt64(entry.size), device: Int32(info.st_dev), inode: UInt64(info.st_ino))
                            if acknowledged { acknowledgedFiles.append(file) }
                            else { pending.append(file) }
                        } catch {
                            errors.append("\(entry.name)：\(error.localizedDescription)")
                        }
                    }
                } catch {
                    errors.append("分享队列 \(name)：\(error.localizedDescription)")
                }
            }
        } catch let error as InboxError where error.isMissing {
            // No ShareInbox directory yet is the normal first-launch state.
        } catch {
            errors.append(error.localizedDescription)
        }
        return ReadResult(files: pending, errors: errors, acknowledgedFiles: acknowledgedFiles)
    }

    static func acknowledge(_ file: PendingFile) throws {
        guard let container = sharedContainerURL() else {
            throw InboxError.invalid("系统分享空间不可用，原文件仍保留在队列中。请检查主 App 与扩展共同获授权的 App Group。")
        }
        try acknowledge(file, in: container)
    }

    static func acknowledge(_ file: PendingFile, in container: URL) throws {
        let (root, inboxFD) = try openInbox(in: container)
        defer { close(inboxFD) }
        let name = file.batchID.uuidString
        let expected = root.appendingPathComponent(name, isDirectory: true)
            .appendingPathComponent("items", isDirectory: true).appendingPathComponent(file.id.uuidString)
        guard file.url.standardizedFileURL == expected.standardizedFileURL else {
            throw InboxError.invalid("分享文件路径与队列记录不一致")
        }
        let batchFD = openat(inboxFD, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if batchFD < 0, errno == ENOENT { return } // Already retired by an earlier acknowledgement.
        guard batchFD >= 0 else { throw diskError("无法打开分享批次") }
        defer { close(batchFD) }
        let manifest = try readManifest(in: batchFD, id: file.batchID)
        guard let entry = manifest.files.first(where: { $0.id == file.id }), entry.name == file.name,
              UInt64(entry.size) == file.size else { throw InboxError.invalid("分享清单发生变化，原文件未清理") }
        let itemsFD = try openDirectory("items", in: batchFD)
        defer { close(itemsFD) }
        if mkdirat(batchFD, "completed", 0o700) != 0, errno != EEXIST { throw diskError("无法保存分享确认记录") }
        let completedFD = try openDirectory("completed", in: batchFD)
        defer { close(completedFD) }
        let alreadyConfirmed = try hasReceipt(entry, batchID: file.batchID, in: completedFD)
        var info = stat()
        let status = fstatat(itemsFD, file.id.uuidString, &info, AT_SYMLINK_NOFOLLOW)
        if status == 0 {
            guard (info.st_mode & S_IFMT) == S_IFREG, info.st_size == entry.size,
                  Int32(info.st_dev) == file.device, UInt64(info.st_ino) == file.inode else {
                throw InboxError.invalid("分享源文件已改变，保留原文件以免误删")
            }
        } else if errno != ENOENT || !alreadyConfirmed {
            throw diskError("分享源文件不可读取，未清理队列")
        }
        if !alreadyConfirmed {
            let receipt = Receipt(version: 1, id: file.id, batchID: file.batchID, size: file.size)
            let data = try JSONEncoder().encode(receipt)
            let temporary = ".\(UUID().uuidString).tmp"
            let descriptor = openat(completedFD, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard descriptor >= 0 else { throw diskError("无法写入分享确认记录") }
            defer { close(descriptor); unlinkat(completedFD, temporary, 0) }
            try data.withUnsafeBytes { bytes in
                if let base = bytes.baseAddress { try writeAll(descriptor, bytes: base, count: bytes.count) }
            }
            guard fsync(descriptor) == 0,
                  renameat(completedFD, temporary, completedFD, file.id.uuidString) == 0 else {
                throw diskError("无法提交分享确认记录；原文件仍保留")
            }
            // Receipt publication precedes removal. A crash at either boundary leaves
            // either a retryable source or a durable confirmation, never an orphaned move.
            _ = fsync(completedFD)
        }
        if status == 0, unlinkat(itemsFD, file.id.uuidString, 0) != 0 {
            throw diskError("已确认传输，但本地分享副本暂时无法清理")
        }
        _ = fsync(itemsFD)
        retireIfFinished(manifest, name: name, inboxFD: inboxFD, batchFD: batchFD,
                         itemsFD: itemsFD, completedFD: completedFD)
    }

    private static func readManifest(in batchFD: Int32, id: UUID) throws -> Manifest {
        let data = try readSmallFile("manifest.json", in: batchFD, maximum: maximumManifestBytes)
        let manifest = try JSONDecoder().decode(Manifest.self, from: data)
        guard manifest.version == 1, manifest.id == id, !manifest.files.isEmpty, manifest.files.count <= 10 else {
            throw InboxError.invalid("分享清单版本或文件数量无效")
        }
        var ids = Set<UUID>()
        var total: Int64 = 0
        for entry in manifest.files {
            guard ids.insert(entry.id).inserted, entry.size >= 0, entry.size <= 4 * 1024 * 1024 * 1024,
                  entry.relativePath == "items/\(entry.id.uuidString)", entry.name == safeName(entry.name),
                  entry.name.utf8.count <= 200, total <= 8 * 1024 * 1024 * 1024 - entry.size else {
                throw InboxError.invalid("分享清单包含重复 ID、不安全路径、名称或超限文件")
            }
            total += entry.size
        }
        return manifest
    }

    private static func hasReceipt(_ entry: Entry, batchID: UUID, in completedFD: Int32) throws -> Bool {
        var info = stat()
        if fstatat(completedFD, entry.id.uuidString, &info, AT_SYMLINK_NOFOLLOW) != 0 {
            if errno == ENOENT { return false }
            throw diskError("分享确认记录不可读取")
        }
        let data = try readSmallFile(entry.id.uuidString, in: completedFD, maximum: 4096)
        let receipt = try JSONDecoder().decode(Receipt.self, from: data)
        guard receipt.version == 1, receipt.id == entry.id, receipt.batchID == batchID,
              receipt.size == UInt64(entry.size) else { throw InboxError.invalid("分享确认记录无效；原文件未清理") }
        return true
    }

    private static func retireIfFinished(_ manifest: Manifest, name: String, inboxFD: Int32,
                                         batchFD: Int32, itemsFD: Int32, completedFD: Int32) {
        // Remove metadata only after all receipts exist AND every source has been removed.
        // No recursive removal is used; unexpected files/directories are left untouched.
        for entry in manifest.files {
            guard (try? hasReceipt(entry, batchID: manifest.id, in: completedFD)) == true else { return }
            var info = stat()
            guard fstatat(itemsFD, entry.id.uuidString, &info, AT_SYMLINK_NOFOLLOW) != 0, errno == ENOENT else { return }
        }
        let retired = ".finished-\(name)"
        guard renameat(inboxFD, name, inboxFD, retired) == 0 else { return }
        for entry in manifest.files { _ = unlinkat(completedFD, entry.id.uuidString, 0) }
        _ = unlinkat(batchFD, "manifest.json", 0)
        _ = unlinkat(batchFD, "completed", AT_REMOVEDIR)
        _ = unlinkat(batchFD, "items", AT_REMOVEDIR)
        _ = unlinkat(inboxFD, retired, AT_REMOVEDIR)
        _ = fsync(inboxFD)
    }

    private static func openInbox(in container: URL) throws -> (URL, Int32) {
        guard container.isFileURL else { throw InboxError.invalid("分享容器路径无效") }
        // Resolve only the OS-provided trusted container, never a manifest/source path.
        // iOS legitimately returns paths rooted at the /var -> /private/var alias.
        let canonical = container.resolvingSymlinksInPath().standardizedFileURL
        let containerFD = open(canonical.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard containerFD >= 0 else { throw diskError("分享容器不可读取") }
        defer { close(containerFD) }
        let inboxFD = try openDirectory("ShareInbox", in: containerFD)
        return (canonical.appendingPathComponent("ShareInbox", isDirectory: true), inboxFD)
    }

    private static func openDirectory(_ name: String, in parent: Int32) throws -> Int32 {
        let descriptor = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw diskError("分享目录不安全或不可读取") }
        return descriptor
    }

    private static func openRegular(_ name: String, in parent: Int32) throws -> Int32 {
        let descriptor = openat(parent, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw diskError("分享文件不安全或不可读取") }
        var info = stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_size >= 0 else {
            close(descriptor)
            throw InboxError.invalid("分享文件不是普通文件")
        }
        return descriptor
    }

    private static func readSmallFile(_ name: String, in parent: Int32, maximum: Int) throws -> Data {
        let descriptor = try openRegular(name, in: parent)
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_size <= maximum else { throw InboxError.invalid("分享记录超过大小限制") }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        while true {
            let count = buffer.withUnsafeMutableBytes { Darwin.read(descriptor, $0.baseAddress, $0.count) }
            if count < 0, errno == EINTR { continue }
            guard count >= 0 else { throw diskError("无法读取分享记录") }
            if count == 0 { break }
            guard count <= maximum - data.count else { throw InboxError.invalid("分享记录在读取时超过大小限制") }
            data.append(contentsOf: buffer.prefix(count))
        }
        guard data.count == info.st_size else { throw InboxError.invalid("分享记录在读取时发生变化") }
        return data
    }

    private static func writeAll(_ descriptor: Int32, bytes: UnsafeRawPointer, count: Int) throws {
        var offset = 0
        while offset < count {
            let written = Darwin.write(descriptor, bytes.advanced(by: offset), count - offset)
            if written < 0, errno == EINTR { continue }
            guard written > 0 else { throw diskError("无法保存分享确认记录") }
            offset += written
        }
    }

    private static func safeName(_ original: String) -> String {
        let forbidden = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/\\:"))
        let cleaned = original.precomposedStringWithCanonicalMapping.unicodeScalars.map {
            forbidden.contains($0) ? "_" : String($0)
        }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
        var name = ""
        for character in cleaned {
            if name.utf8.count + String(character).utf8.count > 200 { break }
            name.append(character)
        }
        return name.isEmpty || name == "." || name == ".." ? "共享文件" : name
    }

    private static func diskError(_ message: String) -> InboxError { .disk(message, errno) }
    private enum InboxError: LocalizedError {
        case invalid(String)
        case disk(String, Int32)
        var isMissing: Bool { if case .disk(_, let code) = self { return code == ENOENT }; return false }
        var errorDescription: String? {
            switch self {
            case .invalid(let message): return message
            case .disk(let message, let code): return "\(message)（\(code)）"
            }
        }
    }
}
