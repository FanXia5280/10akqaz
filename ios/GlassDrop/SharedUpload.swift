import Foundation
import Darwin

/// One durable sender for the app and its share extension. Task cancellation pauses;
/// explicit `cancel` resolves the remote outcome before retiring the local source.
enum SharedUpload {
    struct Snapshot: Sendable {
        let phase: TransferPhase
        let bytes: UInt64
        let remoteID: String?
        let message: String
    }

    struct Result: Sendable {
        let name: String
        let message: String
        let remoteID: String?
        let completed: Bool
        let sourceRetained: Bool
    }

    private static let maximumSize: UInt64 = 4 * 1024 * 1024 * 1024
    private static let processGate = ProcessGate()

    static func send(_ file: AppGroupInbox.PendingFile, computer: PairedComputer,
                     progress: @escaping @Sendable (Snapshot) -> Void) async throws -> Result {
        try validate(file)
        let endpoint = try validate(computer)
        let store = try await acquire(progress: progress)
        defer { store.release() }
        let record = try store.load(file)
        if let existing = record {
            try existing.validate(for: file, computer: computer)
            if existing.isTerminal { return finish(existing, file: file, container: store.container, progress: progress) }
            if existing.state == .creating {
                throw Failure.invalid("先前创建上传的回包未确认，无法确定 Windows 的上传 ID。为避免重复创建，已保留分享副本；请先取消此项并在 Windows 检查未完成文件，再重新分享。")
            }
            if existing.state == .cancelling || existing.state == .cancellingCompletion {
                throw Failure.invalid("此项正在确认取消结果，请重试「取消」完成清理；分享副本仍保留。")
            }
        }

        // A stale UI item must not resurrect an item consumed by the other process.
        let fresh = try freshFile(file, in: store)
        let identity = try SourceIdentity.read(fresh, in: store)
        progress(Snapshot(phase: .preparing, bytes: 0, remoteID: record?.remoteID, message: "正在计算分享文件的 SHA-256…"))
        let hash = try await FileIO.sha256(fresh.url)
        try identity.check(fresh, in: store)
        try Task.checkCancellation()
        guard isHash(hash) else { throw GlassError.integrity }
        if let previous = record?.sha256, previous != hash {
            throw Failure.invalid("分享源文件的内容已改变，已停止续传并保留副本。请先取消原上传，再重新分享。")
        }
        var current = record ?? Record(file: fresh, computer: computer)
        current.sha256 = hash
        try store.save(current)

        let client = LANClient(endpoint: endpoint, pin: computer.certificateSHA256.lowercased(), token: computer.token)
        progress(Snapshot(phase: .queued, bytes: 0, remoteID: current.remoteID, message: "正在核对 Windows 身份和上传断点…"))
        try await verifyComputer(client, computer: computer)
        var offset: UInt64 = 0
        if let remoteID = current.remoteID {
            do {
                let status = try await client.uploadStatus(id: remoteID)
                let position = try checkedStatus(status, id: remoteID, size: fresh.size)
                // A received confirmation must be committed even if cancellation raced
                // the response. No cancellation check may precede this durable receipt.
                if status.state == "completed" {
                    return try received(&current, name: nil, file: fresh, store: store, progress: progress)
                }
                try Task.checkCancellation()
                if current.state == .completing, position != fresh.size { throw GlassError.badResponse }
                offset = position
            } catch GlassError.server(let code, _) where code == 404 {
                guard current.state != .completing else { throw unknownCompletion() }
                // No complete request was issued for an uploading record. A missing
                // in-memory Windows session can therefore be replaced safely.
                current.remoteID = nil
                current.state = .prepared
                try store.save(current)
            }
        }

        try Task.checkCancellation()
        if current.remoteID == nil {
            try identity.check(fresh, in: store)
            // POST has no idempotency key. Persist intent first so a lost response
            // cannot silently cause another POST on the next launch.
            current.state = .creating
            try store.save(current)
            let created: UploadStatus
            do {
                created = try await client.beginUpload(name: windowsName(fresh.name), size: fresh.size, hash: hash)
            } catch {
                if isRejectedCreation(error) {
                    current.state = .prepared
                    try store.save(current)
                }
                throw error
            }
            guard isID(created.id) else {
                throw Failure.invalid("Windows 返回的上传 ID 无效；已保留源文件和创建待确认记录，请先取消并检查电脑。")
            }
            current.remoteID = created.id
            current.state = .uploading
            // Preserve the ID before cancellation, progress callbacks, or validating
            // the rest of the response. A subsequent cancel can now address it.
            try store.save(current)
            guard created.offset == 0, created.size == nil || created.size == fresh.size,
                  created.state == nil || created.state == "uploading" else { throw GlassError.badResponse }
            offset = 0
        }
        guard let remoteID = current.remoteID else { throw GlassError.badResponse }
        try Task.checkCancellation()
        progress(Snapshot(phase: .transferring, bytes: offset, remoteID: remoteID, message: "正在发送到 Windows…"))
        while offset < fresh.size {
            try Task.checkCancellation()
            try identity.check(fresh, in: store)
            let count = Int(min(UInt64(FileIO.chunkSize), fresh.size - offset))
            let bytes = try await FileIO.readChunk(from: fresh.url, offset: offset, count: count)
            try identity.check(fresh, in: store)
            try Task.checkCancellation()
            let next = offset + UInt64(bytes.count)
            do {
                let status = try await client.uploadChunk(id: remoteID, offset: offset, bytes: bytes)
                guard status.id == remoteID, status.offset == next,
                      status.size == nil || status.size == fresh.size,
                      status.state == nil || status.state == "uploading" else { throw GlassError.badResponse }
            } catch GlassError.server(let code, _) where code == 409 {
                let status = try await client.uploadStatus(id: remoteID)
                let confirmed = try checkedStatus(status, id: remoteID, size: fresh.size)
                if status.state == "completed" {
                    return try received(&current, name: nil, file: fresh, store: store, progress: progress)
                }
                // Only this exact lost chunk may be accepted. Arbitrary jumps or
                // rewinds are never inferred from an error body.
                guard confirmed == next else {
                    throw GlassError.server(409, "上传偏移不一致，已保留源文件；请暂停后重试以重新核对断点")
                }
            }
            offset = next
            progress(Snapshot(phase: .transferring, bytes: offset, remoteID: remoteID, message: "正在发送到 Windows…"))
        }
        try Task.checkCancellation()
        try identity.check(fresh, in: store)
        current.state = .completing
        try store.save(current)
        progress(Snapshot(phase: .verifying, bytes: fresh.size, remoteID: remoteID, message: "等待 Windows 校验完整文件并保存…"))
        let completed = try await client.completeUpload(id: remoteID)
        guard completed.id == remoteID, completed.size == fresh.size, completed.state == "completed",
              isName(completed.name) else { throw GlassError.badResponse }
        return try received(&current, name: completed.name, file: fresh, store: store, progress: progress)
    }

    static func cancel(_ file: AppGroupInbox.PendingFile, computer: PairedComputer) async throws -> Result {
        try validate(file)
        let endpoint = try validate(computer)
        let store = try await acquire(progress: { _ in })
        defer { store.release() }
        var current = try store.load(file) ?? Record(file: file, computer: computer)
        try current.validate(for: file, computer: computer)
        if current.isTerminal { return finish(current, file: file, container: store.container) }
        let fresh = try freshFile(file, in: store)
        _ = try SourceIdentity.read(fresh, in: store)
        try Task.checkCancellation()
        guard let remoteID = current.remoteID else {
            // An unknown create can only have produced a staging file: no chunks or
            // complete request could have followed without a durably stored ID.
            current.state = current.state == .creating ? .cancelledUnconfirmedCreation : .cancelled
            try store.save(current)
            return finish(current, file: fresh, container: store.container)
        }
        let client = LANClient(endpoint: endpoint, pin: computer.certificateSHA256.lowercased(), token: computer.token)
        try await verifyComputer(client, computer: computer)
        let mayHaveCompleted = current.state == .completing || current.state == .cancellingCompletion
        do {
            let status = try await client.uploadStatus(id: remoteID)
            _ = try checkedStatus(status, id: remoteID, size: fresh.size)
            if status.state == "completed" {
                return try received(&current, name: nil, file: fresh, store: store)
            }
        } catch GlassError.server(let code, _) where code == 404 {
            guard !mayHaveCompleted else { throw unknownCompletion() }
            current.state = .cancelled
            try store.save(current)
            return finish(current, file: fresh, container: store.container)
        }
        try Task.checkCancellation()
        current.state = mayHaveCompleted ? .cancellingCompletion : .cancelling
        try store.save(current)
        do {
            try await client.deleteUpload(id: remoteID)
        } catch GlassError.server(let code, _) where code == 404 {
            guard !mayHaveCompleted else { throw unknownCompletion() }
            current.state = .cancelled
            try store.save(current)
            return finish(current, file: fresh, container: store.container)
        }
        // Windows DELETE intentionally leaves completed files in place, and may
        // wait behind a complete request whose response was lost. Resolve that race
        // instead of treating HTTP 200 as proof that the file was cancelled.
        do {
            let status = try await client.uploadStatus(id: remoteID)
            _ = try checkedStatus(status, id: remoteID, size: fresh.size)
            if status.state == "completed" {
                return try received(&current, name: nil, file: fresh, store: store)
            }
            throw Failure.invalid("Windows 尚未确认取消，分享副本仍保留；请重试取消。")
        } catch GlassError.server(let code, _) where code == 404 {
            guard !mayHaveCompleted else { throw unknownCompletion() }
            current.state = .cancelled
            try store.save(current)
            return finish(current, file: fresh, container: store.container)
        }
    }

    /// Only for identity-checked `ReadResult.acknowledgedFiles`, including legacy
    /// receipts whose source unlink was interrupted. Never pass an unconfirmed item.
    static func cleanupAcknowledged(_ file: AppGroupInbox.PendingFile) async throws {
        try validate(file)
        let store = try await acquire(progress: { _ in })
        defer { store.release() }
        try Task.checkCancellation()
        try AppGroupInbox.acknowledge(file, in: store.container)
    }

    private static func verifyComputer(_ client: LANClient, computer: PairedComputer) async throws {
        try Task.checkCancellation()
        let info = try await client.info()
        guard info.deviceId == computer.id else {
            throw Failure.invalid("Windows 设备身份与配对记录不同，已停止传输。请在主 App 中重新核对并连接电脑。")
        }
        try Task.checkCancellation()
    }

    private static func checkedStatus(_ status: UploadStatus, id: String, size: UInt64) throws -> UInt64 {
        guard status.id == id, isID(status.id), status.size == size,
              let offset = status.offset, offset <= size,
              status.state == "uploading" || status.state == "completed" else { throw GlassError.badResponse }
        if status.state == "completed", offset != size { throw GlassError.badResponse }
        return offset
    }

    private static func received(_ record: inout Record, name: String?, file: AppGroupInbox.PendingFile,
                                 store: Store, progress: (@Sendable (Snapshot) -> Void)? = nil) throws -> Result {
        record.state = .completed
        record.completedName = name
        // Never acknowledge a source, or expose completed progress, before the
        // token-free Windows receipt is durably published outside the inbox batch.
        try store.save(record)
        return finish(record, file: file, container: store.container, progress: progress)
    }

    private static func finish(_ record: Record, file: AppGroupInbox.PendingFile, container: URL,
                               progress: (@Sendable (Snapshot) -> Void)? = nil) -> Result {
        let completed = record.state == .completed
        let name = record.completedName ?? file.name
        var message: String
        if completed {
            message = record.completedName.map { "Windows 已收到并通过 SHA-256 校验：\($0)" }
                ?? "Windows 已收到并通过 SHA-256 校验；实际文件名请在电脑查看。"
        } else if record.state == .cancelledUnconfirmedCreation {
            message = "已取消本机发送。先前创建请求的回包未确认，Windows 可能留有未完成的临时文件，请在电脑检查。"
        } else {
            message = record.remoteID == nil ? "已取消发送。" : "已取消发送，未完成的 Windows 上传已清理。"
        }
        var sourceRetained = false
        do {
            try AppGroupInbox.acknowledge(file, in: container)
        } catch {
            sourceRetained = true
            message += " 系统分享副本仍保留：\(error.localizedDescription)。重试仅清理本地队列，不会重复发送。"
        }
        let result = Result(name: name, message: message, remoteID: record.remoteID,
                            completed: completed, sourceRetained: sourceRetained)
        progress?(Snapshot(phase: completed ? .completed : .cancelled, bytes: completed ? file.size : 0,
                           remoteID: record.remoteID, message: message))
        return result
    }

    private static func freshFile(_ file: AppGroupInbox.PendingFile, in store: Store) throws -> AppGroupInbox.PendingFile {
        try store.checkAttachment()
        let pending = AppGroupInbox.readPending(in: store.container)
        guard let fresh = pending.files.first(where: { $0.batchID == file.batchID && $0.id == file.id }) else {
            let details = pending.errors.first.map { "（\($0)）" } ?? ""
            throw Failure.invalid("分享源文件已被处理或不可读取，且没有可用的完成确认；未重新发送\(details)。")
        }
        guard fresh.name == file.name, fresh.size == file.size,
              fresh.url.standardizedFileURL == file.url.standardizedFileURL,
              fresh.device == file.device, fresh.inode == file.inode else {
            throw Failure.invalid("分享源文件身份、路径或大小已改变，已停止操作并保留副本。")
        }
        return fresh
    }

    private static func validate(_ file: AppGroupInbox.PendingFile) throws {
        guard file.size <= maximumSize, file.url.isFileURL, isName(file.name), file.name.utf8.count <= 200 else {
            throw Failure.invalid("分享文件的名称、大小或本地路径无效，未开始传输。")
        }
    }

    private static func validate(_ computer: PairedComputer) throws -> Endpoint {
        guard isID(computer.id), isHash(computer.certificateSHA256), isHash(computer.token) else {
            throw Failure.invalid("共享配对凭据无效。请先打开主 App，核对证书后重新连接 Windows 一次。")
        }
        return try Endpoint(host: computer.host, port: computer.port)
    }

    private static func isHash(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy {
            (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
        }
    }

    private static func isID(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 128 && value.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }
    }

    private static func isName(_ value: String) -> Bool {
        !value.isEmpty && value != "." && value != ".." && value.utf8.count <= 1024 &&
            value.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) && !"/\\:".unicodeScalars.contains($0) }
    }

    private static func windowsName(_ original: String) -> String {
        let forbidden = CharacterSet(charactersIn: "<>:\"/\\|?*").union(.controlCharacters)
        var name = original.components(separatedBy: forbidden).joined(separator: "_")
            .trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        if name.isEmpty || name == "." || name == ".." { name = "未命名文件" }
        let stem = String(name.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false).first ?? "").uppercased()
        let reserved = ["CON", "PRN", "AUX", "NUL", "COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8", "COM9",
                        "LPT1", "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9"]
        if reserved.contains(stem) { name = "_" + name }
        while name.utf8.count > 220 { name.removeLast() }
        return name
    }

    private static func isRejectedCreation(_ error: Error) -> Bool {
        guard case GlassError.server(let code, _) = error else { return false }
        // These explicit protocol refusals cannot have created an upload. Network
        // errors, malformed replies and server failures remain ambiguous.
        return [400, 401, 403, 404, 413, 429].contains(code)
    }

    private static func unknownCompletion() -> Failure {
        .invalid("Windows 已不认识先前正在校验的上传，无法确定文件是否已保存。分享副本仍保留；为避免重复发送或误报取消，请先在 Windows 检查接收目录。")
    }

    private enum State: String, Codable, Sendable {
        case prepared, creating, uploading, completing, completed
        case cancelling, cancellingCompletion, cancelled, cancelledUnconfirmedCreation
    }

    /// Deliberately excludes credentials, endpoint, source URL and arbitrary paths.
    private struct Record: Codable, Sendable {
        let version: Int
        let batchID: UUID
        let fileID: UUID
        let size: UInt64
        let computerID: String
        let certificateSHA256: String
        var sha256: String?
        var remoteID: String?
        var state: State
        var completedName: String?

        init(file: AppGroupInbox.PendingFile, computer: PairedComputer) {
            version = 1
            batchID = file.batchID
            fileID = file.id
            size = file.size
            computerID = computer.id
            certificateSHA256 = computer.certificateSHA256.lowercased()
            state = .prepared
        }

        var isTerminal: Bool { state == .completed || state == .cancelled || state == .cancelledUnconfirmedCreation }
        var filename: String { "\(batchID.uuidString)-\(fileID.uuidString).json" }

        func validate() throws {
            guard version == 1, size <= maximumSize, isID(computerID), isHash(certificateSHA256),
                  certificateSHA256 == certificateSHA256.lowercased(),
                  sha256 == nil || (isHash(sha256!) && sha256 == sha256?.lowercased()),
                  remoteID == nil || isID(remoteID!), completedName == nil || isName(completedName!) else {
                throw Failure.invalid("共享上传记录无效，已保留源文件；未覆盖原记录。")
            }
            switch state {
            case .prepared:
                guard remoteID == nil, completedName == nil else { throw GlassError.badResponse }
            case .creating, .cancelledUnconfirmedCreation:
                guard sha256 != nil, remoteID == nil, completedName == nil else { throw GlassError.badResponse }
            case .uploading, .completing, .cancelling, .cancellingCompletion:
                guard sha256 != nil, remoteID != nil, completedName == nil else { throw GlassError.badResponse }
            case .completed:
                guard sha256 != nil, remoteID != nil else { throw GlassError.badResponse }
            case .cancelled:
                guard completedName == nil, remoteID == nil || sha256 != nil else { throw GlassError.badResponse }
            }
        }

        func validate(for file: AppGroupInbox.PendingFile, computer: PairedComputer) throws {
            try validate()
            guard batchID == file.batchID, fileID == file.id, size == file.size else {
                throw Failure.invalid("共享上传记录与源文件不一致，未恢复或覆盖记录。")
            }
            guard computerID == computer.id, certificateSHA256 == computer.certificateSHA256.lowercased() else {
                throw Failure.invalid("此分享文件已有另一台 Windows 或另一证书的上传记录，不能改用当前目标续传。请恢复原配对处理此项，或重新分享为新项目。")
            }
        }
    }

    /// flock behavior alone must not be relied on for two tasks in one process.
    /// The tiny synchronous critical section only protects this Boolean, never I/O.
    private final class ProcessGate: @unchecked Sendable {
        private let lock = NSLock()
        private var occupied = false
        func acquireIfAvailable() -> Bool {
            lock.withLock {
                guard !occupied else { return false }
                occupied = true
                return true
            }
        }
        func release() { lock.withLock { occupied = false } }
    }

    private static func acquire(progress: @escaping @Sendable (Snapshot) -> Void) async throws -> Store {
        try Task.checkCancellation()
        var waits = 0
        while !processGate.acquireIfAvailable() {
            if waits % 4 == 0 {
                progress(Snapshot(phase: .queued, bytes: 0, remoteID: nil, message: "等待本 App 中的其他分享上传结束…"))
            }
            waits += 1
            try await Task.sleep(for: .milliseconds(250))
            try Task.checkCancellation()
        }
        var containerFD: Int32 = -1
        var directoryFD: Int32 = -1
        var lockFD: Int32 = -1
        do {
            try Task.checkCancellation()
            guard AppGroupInbox.activeGroupIdentifier != nil, let container = AppGroupInbox.containerURL, container.isFileURL else {
                throw Failure.invalid("系统分享空间不可用，请检查主 App 与分享扩展相同的 App Group 授权。")
            }
            // Only the OS-supplied container may resolve /var's system alias.
            let canonical = container.resolvingSymlinksInPath().standardizedFileURL
            containerFD = open(canonical.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard containerFD >= 0 else { throw diskError("无法打开共享上传容器") }
            if mkdirat(containerFD, Store.directoryName, 0o700) == 0 {
                try synchronize(containerFD)
            } else if errno != EEXIST { throw diskError("无法创建共享上传记录目录") }
            directoryFD = try openDirectory(Store.directoryName, in: containerFD)
            lockFD = openat(directoryFD, "lock", O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, 0o600)
            if lockFD >= 0 {
                try synchronize(lockFD)
                try synchronize(directoryFD)
            } else {
                guard errno == EEXIST else { throw diskError("无法创建共享上传锁") }
                lockFD = openat(directoryFD, "lock", O_RDWR | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
                guard lockFD >= 0 else { throw diskError("共享上传锁不安全或不可读取") }
            }
            let store = Store(container: canonical, containerFD: containerFD, directoryFD: directoryFD, lockFD: lockFD)
            try store.checkAttachment()
            waits = 0
            while true {
                try Task.checkCancellation()
                if flock(lockFD, LOCK_EX | LOCK_NB) == 0 {
                    try store.checkAttachment()
                    // Also flush metadata left visible by a prior interrupted fsync.
                    // A loaded terminal receipt must be durable before its source is acknowledged.
                    try synchronize(lockFD)
                    try synchronize(directoryFD)
                    try synchronize(containerFD)
                    try Task.checkCancellation()
                    return store
                }
                let code = errno
                guard code == EWOULDBLOCK || code == EAGAIN || code == EINTR else {
                    throw Failure.disk("无法取得共享上传锁", code)
                }
                if waits % 4 == 0 {
                    progress(Snapshot(phase: .queued, bytes: 0, remoteID: nil, message: "等待主 App 或分享扩展完成当前上传；可暂停等待。"))
                }
                waits += 1
                try await Task.sleep(for: .milliseconds(250))
                try store.checkAttachment()
            }
        } catch {
            // close releases any acquired flock even when cancellation races return.
            if lockFD >= 0 { close(lockFD) }
            if directoryFD >= 0 { close(directoryFD) }
            if containerFD >= 0 { close(containerFD) }
            processGate.release()
            throw error
        }
    }

    private struct Store: Sendable {
        static let directoryName = ".GlassDropTransfers"
        private static let maximumRecordBytes = 16 * 1024
        let container: URL
        let containerFD: Int32
        let directoryFD: Int32
        let lockFD: Int32

        func release() {
            // This fixed lock is never unlinked or replaced, including on failure.
            _ = flock(lockFD, LOCK_UN)
            close(lockFD)
            close(directoryFD)
            close(containerFD)
            processGate.release()
        }

        func checkAttachment() throws {
            var directory = stat()
            var namedDirectory = stat()
            var lock = stat()
            var namedLock = stat()
            guard fstat(directoryFD, &directory) == 0,
                  fstatat(containerFD, Self.directoryName, &namedDirectory, AT_SYMLINK_NOFOLLOW) == 0,
                  (namedDirectory.st_mode & S_IFMT) == S_IFDIR,
                  directory.st_dev == namedDirectory.st_dev, directory.st_ino == namedDirectory.st_ino,
                  fstat(lockFD, &lock) == 0, (lock.st_mode & S_IFMT) == S_IFREG, lock.st_nlink == 1,
                  fstatat(directoryFD, "lock", &namedLock, AT_SYMLINK_NOFOLLOW) == 0,
                  (namedLock.st_mode & S_IFMT) == S_IFREG,
                  lock.st_dev == namedLock.st_dev, lock.st_ino == namedLock.st_ino else {
                throw Failure.invalid("共享上传锁或记录目录已改变，已停止操作；请保留分享副本。")
            }
        }

        func load(_ file: AppGroupInbox.PendingFile) throws -> Record? {
            try checkAttachment()
            let name = "\(file.batchID.uuidString)-\(file.id.uuidString).json"
            let descriptor = openat(directoryFD, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            if descriptor < 0, errno == ENOENT { return nil }
            guard descriptor >= 0 else { throw diskError("共享上传记录不安全或不可读取") }
            defer { close(descriptor) }
            var before = stat()
            guard fstat(descriptor, &before) == 0, (before.st_mode & S_IFMT) == S_IFREG,
                  before.st_nlink == 1, before.st_size > 0, before.st_size <= Self.maximumRecordBytes else {
                throw Failure.invalid("共享上传记录不是普通文件或超过大小限制，未覆盖记录。")
            }
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while true {
                let count = buffer.withUnsafeMutableBytes { Darwin.read(descriptor, $0.baseAddress, $0.count) }
                if count < 0, errno == EINTR { continue }
                guard count >= 0 else { throw diskError("无法读取共享上传记录") }
                if count == 0 { break }
                guard count <= Self.maximumRecordBytes - data.count else { throw Failure.invalid("共享上传记录过大") }
                data.append(contentsOf: buffer.prefix(count))
            }
            var after = stat()
            guard fstat(descriptor, &after) == 0, before.st_size == after.st_size,
                  data.count == after.st_size, before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
                  before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec,
                  before.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec,
                  before.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec else {
                throw Failure.invalid("共享上传记录在读取时改变，未恢复传输。")
            }
            let record = try JSONDecoder().decode(Record.self, from: data)
            try record.validate()
            guard record.filename == name, record.batchID == file.batchID,
                  record.fileID == file.id, record.size == file.size else {
                throw Failure.invalid("共享上传记录的 ID 或大小不匹配，未恢复传输。")
            }
            return record
        }

        func save(_ record: Record) throws {
            try checkAttachment()
            try record.validate()
            let data = try JSONEncoder().encode(record)
            guard data.count <= Self.maximumRecordBytes else { throw Failure.invalid("共享上传记录过大") }
            var previous = stat()
            if fstatat(directoryFD, record.filename, &previous, AT_SYMLINK_NOFOLLOW) == 0 {
                guard (previous.st_mode & S_IFMT) == S_IFREG, previous.st_nlink == 1 else {
                    throw Failure.invalid("共享上传记录路径不安全，未覆盖原记录。")
                }
            } else if errno != ENOENT { throw diskError("无法检查共享上传记录") }
            let temporary = ".\(UUID().uuidString).tmp"
            let descriptor = openat(directoryFD, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard descriptor >= 0 else { throw diskError("无法保存共享上传记录；源文件仍保留") }
            defer { close(descriptor); _ = unlinkat(directoryFD, temporary, 0) }
            try data.withUnsafeBytes { bytes in
                guard let base = bytes.baseAddress else { throw Failure.invalid("共享上传记录为空") }
                var offset = 0
                while offset < bytes.count {
                    let written = Darwin.write(descriptor, base.advanced(by: offset), bytes.count - offset)
                    if written < 0, errno == EINTR { continue }
                    guard written > 0 else { throw diskError("无法写入共享上传记录；源文件仍保留") }
                    offset += written
                }
            }
            try synchronize(descriptor)
            try checkAttachment()
            guard renameat(directoryFD, temporary, directoryFD, record.filename) == 0 else {
                throw diskError("无法提交共享上传记录；源文件仍保留")
            }
            try synchronize(directoryFD)
        }
    }

    private struct SourceIdentity: Sendable, Equatable {
        let device: Int32
        let inode: UInt64
        let size: UInt64
        let modifiedSeconds: Int64
        let modifiedNanoseconds: Int64
        let changedSeconds: Int64
        let changedNanoseconds: Int64

        static func read(_ file: AppGroupInbox.PendingFile, in store: Store) throws -> SourceIdentity {
            try store.checkAttachment()
            let expected = store.container.appendingPathComponent("ShareInbox", isDirectory: true)
                .appendingPathComponent(file.batchID.uuidString, isDirectory: true)
                .appendingPathComponent("items", isDirectory: true).appendingPathComponent(file.id.uuidString)
            guard file.url.standardizedFileURL == expected.standardizedFileURL else {
                throw Failure.invalid("分享源路径不属于当前共享队列，已停止操作。")
            }
            let inbox = try openDirectory("ShareInbox", in: store.containerFD)
            defer { close(inbox) }
            let batch = try openDirectory(file.batchID.uuidString, in: inbox)
            defer { close(batch) }
            let items = try openDirectory("items", in: batch)
            defer { close(items) }
            let descriptor = openat(items, file.id.uuidString, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard descriptor >= 0 else { throw diskError("分享源文件不安全或不可读取") }
            defer { close(descriptor) }
            var info = stat()
            guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
                  info.st_nlink == 1, info.st_size >= 0, UInt64(info.st_size) == file.size,
                  Int32(info.st_dev) == file.device, UInt64(info.st_ino) == file.inode,
                  try FileIO.size(of: file.url) == file.size else {
                throw Failure.invalid("分享源文件的身份或大小已改变，已保留副本。")
            }
            return SourceIdentity(device: Int32(info.st_dev), inode: UInt64(info.st_ino), size: UInt64(info.st_size),
                modifiedSeconds: Int64(info.st_mtimespec.tv_sec), modifiedNanoseconds: Int64(info.st_mtimespec.tv_nsec),
                changedSeconds: Int64(info.st_ctimespec.tv_sec), changedNanoseconds: Int64(info.st_ctimespec.tv_nsec))
        }

        func check(_ file: AppGroupInbox.PendingFile, in store: Store) throws {
            guard try Self.read(file, in: store) == self else {
                throw Failure.invalid("分享源文件在读取或发送时发生变化，已停止传输并保留副本。")
            }
        }
    }

    private static func openDirectory(_ name: String, in parent: Int32) throws -> Int32 {
        let descriptor = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw diskError("共享目录不安全或不可读取") }
        return descriptor
    }

    private static func synchronize(_ descriptor: Int32) throws {
        while fsync(descriptor) != 0 {
            if errno == EINTR { continue }
            throw diskError("无法同步共享上传记录；源文件仍保留")
        }
    }

    private static func diskError(_ message: String) -> Failure { .disk(message, errno) }
    private enum Failure: LocalizedError, Sendable {
        case invalid(String)
        case disk(String, Int32)
        var errorDescription: String? {
            switch self {
            case .invalid(let message): return message
            case .disk(let message, let code): return "\(message)（\(code)）"
            }
        }
    }
}
