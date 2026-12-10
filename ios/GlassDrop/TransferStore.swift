import Foundation
import SwiftUI
import Observation
import UIKit
import UniformTypeIdentifiers
import PhotosUI
import CoreTransferable

struct CertificateCandidate: Identifiable, Sendable {
    let id = UUID()
    let endpoint: Endpoint
    let fingerprint: String
    var groupedFingerprint: String {
        stride(from: 0, to: fingerprint.count, by: 4).map { start in
            let a = fingerprint.index(fingerprint.startIndex, offsetBy: start)
            let b = fingerprint.index(a, offsetBy: min(4, fingerprint.count - start))
            return String(fingerprint[a..<b]).uppercased()
        }.joined(separator: " ")
    }
}

@MainActor @Observable
final class TransferStore {
    var hostInput: String = UserDefaults.standard.string(forKey: "lastHost") ?? "" {
        didSet { if !connectionBusy { candidate = nil; certificateConfirmed = false } }
    }
    var portInput: String = UserDefaults.standard.string(forKey: "lastPort") ?? "39875" {
        didSet { if !connectionBusy { candidate = nil; certificateConfirmed = false } }
    }
    var pairingCode = ""
    var deviceName = UIDevice.current.name
    var connectionBusy = false
    var connectionMessage = "请在 Windows 上启动 GlassDrop，然后输入它显示的 IP 地址。"
    var candidate: CertificateCandidate?
    var certificateConfirmed = false
    var computer: PairedComputer?
    var connected = false
    var remoteFiles: [RemoteFile] = []
    var transfers: [TransferItem] = []
    var receivedFiles: [URL] = []
    var errorMessage: String?
    var selectedTab = 1
    var isImporting = false
    var refreshing = false
    var sceneActive = true

    @ObservationIgnored private var client: LANClient?
    @ObservationIgnored private var jobs: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var polling: Task<Void, Never>?
    @ObservationIgnored private var startupDone = false
    @ObservationIgnored private var lastProgress: [UUID: (Date, UInt64)] = [:]
    @ObservationIgnored private var connectionID = UUID()
    @ObservationIgnored private var stoppingTransfers = false
    @ObservationIgnored private var sharedQueueFiles: [UUID: AppGroupInbox.PendingFile] = [:]
    @ObservationIgnored private var lastShareError: String?
    @ObservationIgnored private var consumingShareInbox = false
    @ObservationIgnored private var publishedSharingIdentity: String?
    @ObservationIgnored private var sharingCredentialError: String?

    let receivedDirectory: URL
    let stagingDirectory: URL
    let outgoingDirectory: URL

    init() {
        let files = FileManager.default
        let documents = files.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let cache = files.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        receivedDirectory = documents.appendingPathComponent("收到的文件", isDirectory: true)
        stagingDirectory = cache.appendingPathComponent("GlassDropPartial", isDirectory: true)
        outgoingDirectory = cache.appendingPathComponent("GlassDropOutgoing", isDirectory: true)
        for folder in [receivedDirectory, stagingDirectory, outgoingDirectory] {
            do { try files.createDirectory(at: folder, withIntermediateDirectories: true) }
            catch { errorMessage = friendlyError(error) }
        }
        refreshLocalFiles()
    }

    func start() async {
        guard !startupDone else { return }
        startupDone = true
        do {
            computer = try SecureStore.load()
            if let computer {
                hostInput = computer.host; portInput = String(computer.port)
                await reconnect()
            }
        } catch { errorMessage = friendlyError(error) }
        await consumeShareInbox()
        beginPolling()
    }

    private func consumeShareInbox() async {
        guard sceneActive, connected, let computer, !isImporting, !consumingShareInbox else { return }
        consumingShareInbox = true
        defer { consumingShareInbox = false }
        let generation = connectionID
        var errors: [String] = []
        // If a local receipt write failed after remote success/cancellation, retry only
        // that cleanup, not the upload. Keep the original source until it succeeds.
        for (id, file) in Array(sharedQueueFiles) where item(id)?.phase == .completed || item(id)?.phase == .cancelled {
            do {
                guard item(id)?.computerID == computer.id else { continue }
                let result: SharedUpload.Result
                if item(id)?.phase == .completed {
                    result = try await SharedUpload.send(file, computer: computer) { _ in }
                } else {
                    result = try await SharedUpload.cancel(file, computer: computer)
                }
                if result.sourceRetained { errors.append(result.message); continue }
                sharedQueueFiles[id] = nil
                update(id) { $0.localURL = nil }
            } catch { errors.append("分享副本仍保留：\(error.localizedDescription)") }
        }
        let result = AppGroupInbox.readPending()
        errors.append(contentsOf: result.errors)
        // A previous queue receipt can outlive a failed unlink, including older versions.
        // Such files are cleanup-only and must never enter the upload queue again.
        for file in result.acknowledgedFiles {
            do { try await SharedUpload.cleanupAcknowledged(file) }
            catch { errors.append("分享副本仍保留：\(error.localizedDescription)") }
        }
        guard generation == connectionID, sceneActive, connected, self.computer?.id == computer.id else { return }
        var added = false
        for file in result.files where !transfers.contains(where: { $0.id == file.id }) {
            do {
                try queueUpload(file.url, name: file.name, id: file.id, sharedFile: file)
                added = true
            } catch { errors.append("\(file.name)：\(friendlyError(error))") }
        }
        let message = errors.isEmpty ? nil : errors.joined(separator: "\n")
        if let message, message != lastShareError { errorMessage = message }
        lastShareError = message
        if added { selectedTab = 0 }
    }

    func onSceneChange(active: Bool) {
        sceneActive = active
        if active {
            beginPolling()
            if computer != nil { Task { await refreshRemoteFiles(silent: true); await consumeShareInbox() } }
            refreshLocalFiles()
            launchQueuedUploads()
        } else {
            polling?.cancel(); polling = nil
            for task in jobs.values { task.cancel() }
            // Foreground transfers only. Waiters also remain paused until the user retries.
            for item in transfers where item.canCancel {
                jobs[item.id]?.cancel()
                update(item.id) { $0.phase = .paused; $0.message = "应用进入后台；回到前台后可继续。" }
            }
        }
    }

    private func enteredEndpoint() throws -> Endpoint {
        let endpoint = try Endpoint(host: hostInput, port: Int(portInput) ?? 0)
        hostInput = endpoint.host
        portInput = String(endpoint.port)
        return endpoint
    }

    func inspectCertificate() async {
        guard !connectionBusy else { return }
        connectionBusy = true
        candidate = nil; certificateConfirmed = false
        defer { connectionBusy = false; launchQueuedUploads() }
        do {
            let endpoint = try enteredEndpoint()
            connectionMessage = "正在连接 \(endpoint.host):\(endpoint.port)，获取证书指纹…"
            let fingerprint = try await LANClient.probe(endpoint)
            candidate = CertificateCandidate(endpoint: endpoint, fingerprint: fingerprint)
            connectionMessage = "请逐组核对下方指纹与 Windows「设备/配对」中显示的 SHA-256 指纹。"
        } catch {
            connectionMessage = friendlyError(error)
            errorMessage = friendlyError(error)
        }
    }

    func pair() async {
        guard !connectionBusy, let candidate, certificateConfirmed else { return }
        let code = pairingCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard code.count == 6, code.allSatisfy({ $0.isASCII && $0.isNumber }) else {
            errorMessage = "请输入 Windows 显示的 6 位配对码。"; return
        }
        let name = deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.utf8.count <= 128 else { errorMessage = "设备名称应为 1–128 字节。"; return }
        connectionBusy = true
        defer { connectionBusy = false; launchQueuedUploads() }
        do {
            let unpaired = LANClient(endpoint: candidate.endpoint, pin: candidate.fingerprint)
            let info = try await unpaired.info()
            connectionMessage = "请在 Windows 上确认来自「\(name)」的配对请求…"
            let defaults = UserDefaults.standard
            let clientID = defaults.string(forKey: "clientID") ?? UUID().uuidString.lowercased()
            defaults.set(clientID, forKey: "clientID")
            let response = try await unpaired.pair(code: code, name: name, clientID: clientID)
            guard response.deviceId == info.deviceId, response.token.count == 64,
                  response.token.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { throw GlassError.badResponse }
            let computer = PairedComputer(id: response.deviceId, name: response.deviceName,
                host: candidate.endpoint.host, port: candidate.endpoint.port,
                certificateSHA256: candidate.fingerprint, token: response.token)
            try SecureStore.save(computer)
            self.computer = computer
            client = LANClient(endpoint: candidate.endpoint, pin: computer.certificateSHA256, token: computer.token)
            connected = true; self.candidate = nil; pairingCode = ""; certificateConfirmed = false
            defaults.set(computer.host, forKey: "lastHost"); defaults.set(String(computer.port), forKey: "lastPort")
            connectionMessage = "已安全连接到 \(computer.name)"
            publishSharingCredentials(computer)
            selectedTab = 0
            await refreshRemoteFiles(silent: true)
            await consumeShareInbox()
        } catch {
            connectionMessage = friendlyError(error)
            errorMessage = friendlyError(error)
        }
    }

    func reconnect() async {
        guard let computer, !connectionBusy else { return }
        connectionBusy = true
        defer { connectionBusy = false; launchQueuedUploads() }
        connectionID = UUID()
        connected = false
        await stopTransfers(message: "连接地址变更，传输已暂停，可点击继续。")
        do {
            let endpoint = try Endpoint(host: computer.host, port: computer.port)
            let client = LANClient(endpoint: endpoint, pin: computer.certificateSHA256, token: computer.token)
            self.client = client
            let info = try await client.info()
            guard info.deviceId == computer.id else { throw GlassError.certificateChanged }
            remoteFiles = try await client.files()
            self.client = client; connected = true
            connectionMessage = "已安全连接到 \(computer.name)"
            publishSharingCredentials(computer)
            await consumeShareInbox()
        } catch {
            connected = false
            connectionMessage = friendlyError(error)
        }
    }

    /// Change only the LAN address, preserving the exact trusted certificate and token.
    func updateAddressAndReconnect() async {
        guard !connectionBusy, var computer else { return }
        do {
            let endpoint = try enteredEndpoint()
            computer.host = endpoint.host; computer.port = endpoint.port
            try SecureStore.save(computer)
            self.computer = computer
            await reconnect()
        } catch { errorMessage = friendlyError(error) }
    }

    func forgetComputer(revoke: Bool) async {
        guard !connectionBusy else { return }
        connectionBusy = true
        defer { connectionBusy = false; launchQueuedUploads() }
        connectionID = UUID()
        connected = false
        await stopTransfers(message: "配对已停止，传输已暂停。")
        if revoke, let client {
            do { try await client.unpair() }
            catch { errorMessage = "Windows 未收到撤销请求。请在 Windows 上也删除此设备。\n\(friendlyError(error))" }
        }
        do { try SecureStore.clear() }
        catch { errorMessage = friendlyError(error); return }
        computer = nil; client = nil; connected = false; remoteFiles = []
        publishedSharingIdentity = nil
        candidate = nil; certificateConfirmed = false
        connectionMessage = "已删除本机信任记录。可以重新核对证书并配对。"
    }

    func refreshRemoteFiles(silent: Bool = false) async {
        guard !Task.isCancelled, !refreshing else { return }
        guard let client else { if !silent { errorMessage = GlassError.noConnection.localizedDescription }; return }
        let generation = connectionID
        refreshing = true
        defer { refreshing = false }
        do {
            let files = try await client.files()
            guard !Task.isCancelled, generation == connectionID, computer != nil else { return }
            remoteFiles = files
            connected = true
            connectionMessage = "已安全连接到 \(computer?.name ?? "Windows")"
            if let computer { publishSharingCredentials(computer) }
            launchQueuedUploads()
            retryPendingAcknowledgements()
            await consumeShareInbox()
        } catch {
            guard !Task.isCancelled, generation == connectionID, computer != nil else { return }
            connected = false
            connectionMessage = friendlyError(error)
            if !silent { errorMessage = friendlyError(error) }
        }
    }

    /// A successful foreground connection publishes credentials only to the App Group's
    /// Keychain access group. Never serialize the bearer token into shared queue files.
    private func publishSharingCredentials(_ computer: PairedComputer) {
        let identity = [computer.id, computer.name, computer.host, String(computer.port),
                        computer.certificateSHA256, computer.token].joined(separator: "|")
        guard publishedSharingIdentity != identity else { return }
        do {
            try SecureStore.saveForSharing(computer)
            publishedSharingIdentity = identity
            sharingCredentialError = nil
        } catch {
            // Ordinary main-app transfers remain usable; direct sharing shows the cause.
            let message = "已连接 Windows，但分享窗口的安全凭据未同步：\n\(error.localizedDescription)"
            if sharingCredentialError != message { errorMessage = message }
            sharingCredentialError = message
        }
    }

    private func beginPolling() {
        guard polling == nil, sceneActive else { return }
        polling = Task { [weak self] in
            while !Task.isCancelled {
                if let self, self.computer != nil, !self.connectionBusy { await self.refreshRemoteFiles(silent: true) }
                do { try await Task.sleep(for: .seconds(4)) } catch { return }
            }
        }
    }

    func importFiles(_ urls: [URL]) async {
        guard !isImporting else { errorMessage = "正在导入上一批文件，请稍候。"; return }
        guard connected, !connectionBusy, computer != nil else {
            errorMessage = "请先在“连接”页面连接 Windows，再导入要发送的文件。"
            return
        }
        let generation = connectionID
        isImporting = true
        defer { isImporting = false }
        for source in urls {
            let folder = outgoingDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            do {
                try Task.checkCancellation()
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let destination = folder.appendingPathComponent(safeName(source.lastPathComponent))
                try await FileIO.copyImportedFile(from: source, to: destination)
                guard generation == connectionID, computer != nil else { throw GlassError.noConnection }
                try queueUpload(destination)
            } catch {
                try? FileManager.default.removeItem(at: folder)
                errorMessage = friendlyError(error)
                if error is CancellationError || generation != connectionID { break }
            }
        }
    }

    func importPhotos(_ items: [PhotosPickerItem]) async {
        guard !isImporting else { errorMessage = "正在导入上一批文件，请稍候。"; return }
        guard connected, !connectionBusy, computer != nil else {
            errorMessage = "请先连接 Windows，然后再导入照片或视频。"
            return
        }
        let generation = connectionID
        isImporting = true
        defer { isImporting = false }
        for item in items {
            let folder = outgoingDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            do {
                try Task.checkCancellation()
                guard let imported = try await item.loadTransferable(type: ImportedPhoto.self) else {
                    throw GlassError.disk("无法读取所选照片或视频")
                }
                defer { try? FileManager.default.removeItem(at: imported.url.deletingLastPathComponent()) }
                try Task.checkCancellation()
                guard generation == connectionID, computer != nil else { throw GlassError.noConnection }
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let destination = folder.appendingPathComponent(safeName(imported.url.lastPathComponent))
                try FileManager.default.moveItem(at: imported.url, to: destination)
                try queueUpload(destination)
            } catch {
                try? FileManager.default.removeItem(at: folder)
                errorMessage = friendlyError(error)
                if error is CancellationError || generation != connectionID { break }
            }
        }
    }

    private func queueUpload(_ url: URL, name: String? = nil, id: UUID = UUID(),
                             sharedFile: AppGroupInbox.PendingFile? = nil) throws {
        guard !transfers.contains(where: { $0.id == id }) else { return }
        let size = try FileIO.size(of: url)
        if let sharedFile {
            guard sharedFile.size == size else { throw GlassError.integrity }
            sharedQueueFiles[id] = sharedFile
        }
        transfers.insert(TransferItem(id: id, name: safeName(name ?? url.lastPathComponent), direction: .sending,
            size: size, phase: .queued, localURL: url, computerID: computer?.id), at: 0)
        launchQueuedUploads()
    }

    private var activeUploadCount: Int {
        jobs.keys.filter { item($0)?.direction == .sending }.count
    }

    private func launchQueuedUploads() {
        guard sceneActive, connected, !connectionBusy, !stoppingTransfers else { return }
        for queued in transfers.reversed() where queued.direction == .sending && queued.phase == .queued && jobs[queued.id] == nil {
            guard activeUploadCount < 2 else { break }
            if queued.computerID == computer?.id { runUpload(queued.id) }
        }
    }

    private func stopTransfers(message: String) async {
        stoppingTransfers = true
        defer { stoppingTransfers = false }
        let writers = Array(jobs.values)
        for writer in writers { writer.cancel() }
        for item in transfers where item.canCancel {
            jobs[item.id]?.cancel()
            update(item.id) { $0.phase = .paused; $0.message = message }
        }
        for writer in writers { await writer.value }
    }

    private func runUpload(_ id: UUID) {
        guard sceneActive, connected, !connectionBusy, !stoppingTransfers else {
            update(id) { $0.phase = .paused; $0.message = "连接恢复后，点击重试继续。" }
            return
        }
        guard jobs[id] == nil, let client, let item = item(id), let url = item.localURL,
              item.computerID == computer?.id else { errorMessage = GlassError.noConnection.localizedDescription; return }
        guard item.size <= 4 * 1024 * 1024 * 1024 else {
            update(id) { $0.phase = .failed; $0.message = "首版 Windows 接收单个文件最大 4 GiB。" }
            return
        }
        guard activeUploadCount < 2 else {
            update(id) { $0.phase = .queued; $0.message = "等待其他文件传完…" }
            return
        }
        let sharedFile = sharedQueueFiles[id]
        let uploadComputer = computer
        update(id) { $0.phase = .preparing; $0.message = "计算 SHA-256…" }
        jobs[id] = Task { [weak self] in
            guard let self else { return }
            defer { self.jobs[id] = nil; self.lastProgress[id] = nil; self.launchQueuedUploads() }
            do {
                if let sharedFile, let uploadComputer {
                    let result = try await SharedUpload.send(sharedFile, computer: uploadComputer) { [weak self] state in
                        Task { @MainActor [weak self] in
                            guard let self, self.jobs[id] != nil, self.sceneActive,
                                  self.item(id)?.phase != .cancelled,
                                  self.item(id)?.phase != .completed else { return }
                            self.update(id) {
                                $0.phase = state.phase; $0.remoteID = state.remoteID
                                $0.transferred = state.bytes; $0.message = state.message
                            }
                        }
                    }
                    self.update(id) {
                        $0.phase = result.completed ? .completed : .cancelled
                        $0.remoteID = result.remoteID; $0.message = result.message
                        if result.completed { $0.transferred = $0.size }
                        if !result.sourceRetained { $0.localURL = nil }
                    }
                    if !result.sourceRetained { self.sharedQueueFiles[id] = nil }
                    // Retained sources retry only the locked receipt cleanup.
                    return
                }
                let hash: String
                if item.sha256.isEmpty { hash = try await FileIO.sha256(url) }
                else { hash = item.sha256 }
                try Task.checkCancellation()
                guard try FileIO.size(of: url) == item.size else { throw GlassError.integrity }
                self.update(id) { $0.sha256 = hash; $0.phase = .queued; $0.message = "准备上传" }
                var remoteID = self.item(id)?.remoteID
                var offset: UInt64 = 0
                if let existing = remoteID {
                    do {
                        let status = try await client.uploadStatus(id: existing)
                        try Task.checkCancellation()
                        guard status.id == existing, status.size == item.size,
                              let confirmedOffset = status.offset, confirmedOffset <= item.size,
                              status.state == "uploading" || status.state == "completed" else { throw GlassError.badResponse }
                        offset = confirmedOffset
                        if status.state == "completed" {
                            guard offset == item.size else { throw GlassError.integrity }
                            self.finishUpload(id, message: "Windows 已收到")
                            return
                        }
                    } catch GlassError.server(let code, _) where code == 404 {
                        remoteID = nil
                        self.update(id) { $0.remoteID = nil }
                    }
                }
                try Task.checkCancellation()
                if remoteID == nil {
                    let status = try await client.beginUpload(name: item.name, size: item.size, hash: hash)
                    // Preserve the id before checking cancellation, so DELETE can clean up the created upload.
                    remoteID = status.id
                    self.update(id) { $0.remoteID = status.id }
                    try Task.checkCancellation()
                    guard status.offset == 0 else { throw GlassError.badResponse }
                    offset = 0
                }
                guard let remoteID, offset <= item.size else { throw GlassError.badResponse }
                try Task.checkCancellation()
                self.update(id) { $0.phase = .transferring; $0.transferred = offset; $0.message = ""; $0.startedAt = Date() }
                while offset < item.size {
                    try Task.checkCancellation()
                    let count = Int(min(UInt64(FileIO.chunkSize), item.size - offset))
                    let bytes = try await FileIO.readChunk(from: url, offset: offset, count: count)
                    try Task.checkCancellation()
                    do {
                        let status = try await client.uploadChunk(id: remoteID, offset: offset, bytes: bytes)
                        try Task.checkCancellation()
                        guard status.id == remoteID, status.offset == offset + UInt64(bytes.count) else { throw GlassError.badResponse }
                        offset += UInt64(bytes.count)
                    } catch GlassError.server(let code, _) where code == 409 {
                        let status = try await client.uploadStatus(id: remoteID)
                        try Task.checkCancellation()
                        // A lost reply may mean this exact chunk was already committed.
                        guard status.id == remoteID, status.size == item.size,
                              status.state == "uploading", status.offset == offset + UInt64(bytes.count) else {
                            throw GlassError.server(409, "上传偏移发生冲突，请稍后重试")
                        }
                        offset += UInt64(bytes.count)
                    }
                    self.progress(id, bytes: offset)
                }
                try Task.checkCancellation()
                self.update(id) { $0.phase = .verifying; $0.message = "等待 Windows 校验完整文件…" }
                let result = try await client.completeUpload(id: remoteID)
                try Task.checkCancellation()
                guard result.id == remoteID, result.size == item.size, result.state == "completed" else { throw GlassError.integrity }
                self.finishUpload(id, message: "Windows 已收到：\(result.name)")
            } catch {
                if self.item(id)?.phase != .cancelled {
                    self.update(id) {
                        $0.phase = Task.isCancelled ? .paused : .failed
                        $0.message = friendlyError(error)
                    }
                }
            }
        }
    }

    private func finishUpload(_ id: UUID, message: String) {
        let removed = item(id)?.localURL.map { discardOutgoingCopy($0, transferID: id) } ?? true
        update(id) {
            $0.phase = .completed; $0.transferred = $0.size; $0.message = message
            if removed { $0.localURL = nil }
        }
    }

    @discardableResult
    private func discardOutgoingCopy(_ url: URL, transferID: UUID) -> Bool {
        if let sharedFile = sharedQueueFiles[transferID] {
            do {
                try AppGroupInbox.acknowledge(sharedFile)
                sharedQueueFiles[transferID] = nil
                return true
            } catch {
                errorMessage = "传输已结束，但分享副本仍安全保留：\(friendlyError(error))"
                return false
            }
        }
        let folder = url.deletingLastPathComponent().standardizedFileURL
        guard folder.deletingLastPathComponent().standardizedFileURL == outgoingDirectory.standardizedFileURL,
              UUID(uuidString: folder.lastPathComponent) != nil else { return false }
        do {
            if !FileManager.default.fileExists(atPath: folder.path) { return true }
            let values = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values.isDirectory == true, values.isSymbolicLink != true else { return false }
            try FileManager.default.removeItem(at: folder)
            return true
        } catch {
            errorMessage = "临时副本尚未清理：\(friendlyError(error))"
            return false
        }
    }

    private func sendAcknowledgement(_ item: TransferItem, client: LANClient) async {
        guard let remoteID = item.remoteID else { return }
        do {
            try Task.checkCancellation()
            try await client.acknowledge(id: remoteID, hash: item.sha256)
            update(item.id) { $0.acknowledgementPending = false; $0.message = "已保存并通过校验，Windows 已确认收到。" }
        } catch GlassError.server(let code, _) where code == 404 || code == 410 {
            update(item.id) { $0.acknowledgementPending = false; $0.message = "文件已保存并通过校验；Windows 队列已移除。" }
        } catch {
            update(item.id) { $0.message = "文件已保存并通过校验，等待向 Windows 重发收到确认。" }
        }
    }

    private func retryPendingAcknowledgements() {
        guard sceneActive, connected, !connectionBusy, !stoppingTransfers, let client else { return }
        for item in transfers where item.phase == .completed && item.acknowledgementPending && item.computerID == computer?.id && jobs[item.id] == nil {
            jobs[item.id] = Task { [weak self] in
                guard let self else { return }
                defer { self.jobs[item.id] = nil }
                await self.sendAcknowledgement(item, client: client)
            }
        }
    }

    func receive(_ file: RemoteFile) {
        guard sceneActive, connected, !connectionBusy, let client, let computer else { errorMessage = GlassError.noConnection.localizedDescription; return }
        guard ["ready", "transferring", "completed"].contains(file.state) else { return }
        guard !transfers.contains(where: { $0.remoteID == file.id && $0.computerID == computer.id && $0.direction == .receiving && $0.phase != .cancelled && $0.phase != .failed }) else { return }
        guard file.size <= UInt64(Int64.max), file.sha256.count == 64,
              file.sha256.allSatisfy({ $0.isHexDigit && $0.isASCII }),
              !file.name.isEmpty, file.name != ".", file.name != "..", file.name.utf8.count <= 1024,
              !file.name.contains("/"), !file.name.contains("\\"),
              file.name.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else {
            errorMessage = GlassError.invalidFileName.localizedDescription; return
        }
        let id = UUID()
        transfers.insert(TransferItem(id: id, name: file.name, direction: .receiving, size: file.size,
            remoteID: file.id, sha256: file.sha256.lowercased(), computerID: computer.id), at: 0)
        runDownload(id, client: client)
    }

    private func runDownload(_ id: UUID, client: LANClient) {
        guard sceneActive, connected, !connectionBusy, !stoppingTransfers,
              jobs[id] == nil, let item = item(id), let remoteID = item.remoteID,
              item.computerID == computer?.id else { return }
        let part = stagingDirectory.appendingPathComponent(id.uuidString + ".part")
        update(id) { $0.phase = .transferring; $0.message = ""; $0.startedAt = Date() }
        jobs[id] = Task { [weak self] in
            guard let self else { return }
            defer { self.jobs[id] = nil; self.lastProgress[id] = nil }
            do {
                let file = RemoteFile(id: remoteID, name: item.name, size: item.size, sha256: item.sha256, state: "ready", bytesTransferred: nil)
                try await client.download(file: file, to: part) { [self] bytes in
                    Task { @MainActor in self.progress(id, bytes: bytes) }
                }
                try Task.checkCancellation()
                self.update(id) { $0.phase = .verifying; $0.message = "正在校验 SHA-256…" }
                let hash = try await FileIO.sha256(part)
                guard hash == item.sha256 else {
                    try? FileManager.default.removeItem(at: part)
                    throw GlassError.integrity
                }
                try Task.checkCancellation()
                let final = self.uniqueDestination(self.safeName(item.name))
                try FileManager.default.moveItem(at: part, to: final)
                self.update(id) {
                    $0.localURL = final; $0.phase = .completed; $0.transferred = $0.size
                    $0.acknowledgementPending = true; $0.message = "已保存到「文件」App / GlassDrop"
                }
                self.refreshLocalFiles()
                if let saved = self.item(id) { await self.sendAcknowledgement(saved, client: client) }
                await self.refreshRemoteFiles(silent: true)
            } catch {
                if self.item(id)?.phase != .cancelled {
                    self.update(id) { $0.phase = Task.isCancelled ? .paused : .failed; $0.message = friendlyError(error) }
                }
            }
        }
    }

    func retry(_ id: UUID) {
        guard sceneActive, connected, !connectionBusy, let item = item(id), jobs[id] == nil,
              item.computerID == computer?.id, let client else { return }
        if item.acknowledgementPending { retryPendingAcknowledgements(); return }
        guard item.canRetry else { return }
        if item.direction == .sending { runUpload(id) }
        else { runDownload(id, client: client) }
    }

    func pause(_ id: UUID) {
        guard item(id)?.canCancel == true else { return }
        jobs[id]?.cancel()
        update(id) { $0.phase = .paused; $0.message = "已暂停，点击重试可继续。" }
    }

    func cancel(_ id: UUID) {
        guard let item = item(id), item.canCancel || item.canRetry else { return }
        let writer = jobs[id]
        let uploadClient = item.computerID == computer?.id ? client : nil
        let sharedFile = sharedQueueFiles[id]
        let uploadComputer = item.computerID == computer?.id ? computer : nil
        writer?.cancel()
        update(id) { $0.phase = .cancelled; $0.message = "正在停止并清理临时文件…" }
        // DELETE and local removal happen only after the last writer/hasher has stopped.
        Task {
            await writer?.value
            if let sharedFile {
                guard let uploadComputer else {
                    self.update(id) {
                        $0.phase = .failed; $0.message = "请连接原 Windows 后再次取消；分享副本和远端状态仍保留。"
                    }
                    return
                }
                do {
                    let result = try await SharedUpload.cancel(sharedFile, computer: uploadComputer)
                    self.update(id) {
                        $0.phase = result.completed ? .completed : .cancelled
                        $0.remoteID = result.remoteID; $0.message = result.message
                        if result.completed { $0.transferred = $0.size }
                        if !result.sourceRetained { $0.localURL = nil }
                    }
                    if !result.sourceRetained { self.sharedQueueFiles[id] = nil }
                } catch {
                    self.update(id) {
                        $0.phase = .failed; $0.message = "尚未确认取消，文件仍保留：\n\(friendlyError(error))"
                    }
                }
                return
            }
            var message = "已取消"
            if item.direction == .sending {
                if let remoteID = self.item(id)?.remoteID, let uploadClient {
                    do { try await uploadClient.deleteUpload(id: remoteID) }
                    catch GlassError.server(let code, _) where code == 404 { /* Already removed. */ }
                    catch { message = "本机已取消，Windows 暂存清理失败，可在电脑上清理。\n\(friendlyError(error))" }
                } else if self.item(id)?.remoteID != nil {
                    message = "本机已取消；请在原 Windows 上清理未完成的暂存文件。"
                }
                if let url = item.localURL, self.discardOutgoingCopy(url, transferID: id) {
                    self.update(id) { $0.localURL = nil }
                }
                if item.phase == .verifying { message += "\n若 Windows 已完成校验，最终文件可能已保存。" }
            } else {
                do { try FileManager.default.removeItem(at: self.stagingDirectory.appendingPathComponent(id.uuidString + ".part")) }
                catch let error as CocoaError where error.code == .fileNoSuchFile { /* Nothing to remove. */ }
                catch { message = "已停止，临时文件清理失败：\(friendlyError(error))" }
            }
            self.update(id) { $0.message = message }
        }
    }

    private func item(_ id: UUID) -> TransferItem? { transfers.first { $0.id == id } }
    private func update(_ id: UUID, _ action: (inout TransferItem) -> Void) {
        guard let index = transfers.firstIndex(where: { $0.id == id }) else { return }
        action(&transfers[index])
    }
    private func progress(_ id: UUID, bytes: UInt64) {
        guard let current = item(id), current.phase == .transferring else { return }
        let now = Date()
        var speed = current.speedBytesPerSecond
        if let (date, prior) = lastProgress[id], now.timeIntervalSince(date) > 0.15, bytes >= prior {
            speed = Double(bytes - prior) / now.timeIntervalSince(date)
            lastProgress[id] = (now, bytes)
        } else if lastProgress[id] == nil { lastProgress[id] = (now, bytes) }
        update(id) { $0.transferred = bytes; $0.speedBytesPerSecond = speed }
    }

    func refreshLocalFiles() {
        receivedFiles = ((try? FileManager.default.contentsOfDirectory(at: receivedDirectory,
            includingPropertiesForKeys: [.isRegularFileKey, .creationDateKey], options: [.skipsHiddenFiles])) ?? [])
            .filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    private func uniqueDestination(_ name: String) -> URL {
        var result = receivedDirectory.appendingPathComponent(name)
        let original = URL(fileURLWithPath: name)
        let stem = original.deletingPathExtension().lastPathComponent
        let ext = original.pathExtension
        var number = 1
        while FileManager.default.fileExists(atPath: result.path) {
            let candidate = "\(stem) (\(number))" + (ext.isEmpty ? "" : ".\(ext)")
            result = receivedDirectory.appendingPathComponent(candidate)
            number += 1
        }
        return result
    }

    private func safeName(_ original: String) -> String {
        let forbidden = CharacterSet(charactersIn: "<>:\"/\\|?*").union(.controlCharacters)
        var name = original.components(separatedBy: forbidden).joined(separator: "_")
            .trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        if name.isEmpty || name == "." || name == ".." { name = "未命名文件" }
        let stem = String(name.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false).first ?? "").uppercased()
        let reserved = ["CON", "PRN", "AUX", "NUL", "COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8", "COM9", "LPT1", "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9"]
        if reserved.contains(stem) { name = "_" + name }
        while name.utf8.count > 220 { name.removeLast() }
        return name
    }
}
