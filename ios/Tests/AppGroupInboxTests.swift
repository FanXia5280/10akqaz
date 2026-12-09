import Foundation

private struct CheckFailure: Error { let message: String }
private struct Batch {
    let container: URL
    let directory: URL
    let id: UUID
    let itemIDs: [UUID]
    let urls: [URL]
    let contents: [Data]
}

@main
struct AppGroupInboxTests {
    static func expect(_ condition: @autoclosure () -> Bool, _ label: String) throws {
        guard condition() else { throw CheckFailure(message: label) }
        print("PASS: " + label)
    }
    static func expectFailure(_ label: String, _ action: () throws -> Void) throws {
        var failed = false
        do { try action() } catch { failed = true }
        try expect(failed, label)
    }
    private static func batch(in container: URL, count: Int = 2) throws -> Batch {
        let id = UUID()
        let folder = container.appendingPathComponent("ShareInbox/" + id.uuidString, isDirectory: true)
        let items = folder.appendingPathComponent("items", isDirectory: true)
        try FileManager.default.createDirectory(at: items, withIntermediateDirectories: true)
        var ids: [UUID] = []
        var urls: [URL] = []
        var contents: [Data] = []
        var entries: [[String: Any]] = []
        for index in 0..<count {
            let itemID = UUID()
            let data = Data("share payload \(index) 视频\n".utf8)
            let url = items.appendingPathComponent(itemID.uuidString)
            try data.write(to: url)
            ids.append(itemID); urls.append(url); contents.append(data)
            entries.append(["id": itemID.uuidString, "name": "分享-\(index).mov",
                            "relativePath": "items/" + itemID.uuidString, "size": data.count])
        }
        let data = try JSONSerialization.data(withJSONObject: ["version": 1, "id": id.uuidString, "files": entries])
        try data.write(to: folder.appendingPathComponent("manifest.json"))
        return Batch(container: container, directory: folder, id: id, itemIDs: ids, urls: urls, contents: contents)
    }
    private static func mutateManifest(_ batch: Batch, _ change: (inout [String: Any]) -> Void) throws {
        let url = batch.directory.appendingPathComponent("manifest.json")
        var json = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        change(&json)
        try JSONSerialization.data(withJSONObject: json).write(to: url)
    }

    static func main() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("GlassDropInboxTests-" + UUID().uuidString, isDirectory: true)
            .resolvingSymlinksInPath().standardizedFileURL
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let victim = root.appendingPathComponent("unrelated-original.txt")
        let victimData = Data("must never be removed".utf8)
        try victimData.write(to: victim)
        let empty = root.appendingPathComponent("empty", isDirectory: true)
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        let emptyRead = AppGroupInbox.readPending(in: empty)
        try expect(emptyRead.files.isEmpty && emptyRead.errors.isEmpty, "first launch without a ShareInbox is normal")

        let valid = try batch(in: root.appendingPathComponent("valid"))
        let first = AppGroupInbox.readPending(in: valid.container)
        let again = AppGroupInbox.readPending(in: valid.container)
        try expect(first.files.count == 2 && first.errors.isEmpty, "read both committed movie attachments")
        try expect(first.files.map(\.id) == again.files.map(\.id) && first.files.map(\.url) == again.files.map(\.url),
                   "foreground reads and process restarts have stable queue identities")
        for index in valid.urls.indices {
            let bytes = try Data(contentsOf: valid.urls[index])
            try expect(bytes == valid.contents[index], "reading/queuing never moves or deletes source \(index)")
        }
        try AppGroupInbox.acknowledge(first.files[0], in: valid.container)
        let remaining = AppGroupInbox.readPending(in: valid.container)
        try expect(remaining.files.count == 1 && remaining.files[0].id == first.files[1].id,
                   "partial remote success consumes only that file and preserves the rest")
        let second = remaining.files[0]
        let badReceipt = valid.directory.appendingPathComponent("completed/" + second.id.uuidString)
        try FileManager.default.createSymbolicLink(at: badReceipt, withDestinationURL: victim)
        try expectFailure("receipt failure does not delete the last remaining source") {
            try AppGroupInbox.acknowledge(second, in: valid.container)
        }
        let preserved = try Data(contentsOf: second.url)
        try expect(preserved == valid.contents[1], "failed acknowledgement retains exact original bytes")
        try FileManager.default.removeItem(at: badReceipt)
        let retry = AppGroupInbox.readPending(in: valid.container)
        try expect(retry.files.count == 1 && retry.files[0].id == second.id, "failed receipt remains retryable with the same ID")
        try AppGroupInbox.acknowledge(second, in: valid.container)
        try AppGroupInbox.acknowledge(second, in: valid.container)
        try expect(AppGroupInbox.readPending(in: valid.container).files.isEmpty,
                   "successful acknowledgement and repeat acknowledgement are idempotent")

        let interrupted = try batch(in: root.appendingPathComponent("receipt-boundary"), count: 1)
        let queued = AppGroupInbox.readPending(in: interrupted.container).files[0]
        let completed = interrupted.directory.appendingPathComponent("completed", isDirectory: true)
        try FileManager.default.createDirectory(at: completed, withIntermediateDirectories: true)
        let receipt = try JSONSerialization.data(withJSONObject: ["version": 1, "id": queued.id.uuidString,
            "batchID": queued.batchID.uuidString, "size": queued.size])
        try receipt.write(to: completed.appendingPathComponent(queued.id.uuidString))
        try expect(AppGroupInbox.readPending(in: interrupted.container).files.isEmpty &&
                   FileManager.default.fileExists(atPath: queued.url.path),
                   "crash after receipt publication cannot requeue or lose the source")
        try AppGroupInbox.acknowledge(queued, in: interrupted.container)
        try expect(!FileManager.default.fileExists(atPath: queued.url.path), "existing receipt safely completes deferred cleanup")

        let changed = try batch(in: root.appendingPathComponent("changed-source"), count: 1)
        let old = AppGroupInbox.readPending(in: changed.container).files[0]
        try Data("replacement must survive".utf8).write(to: old.url, options: .atomic)
        try expectFailure("changed source identity cannot be acknowledged or removed") {
            try AppGroupInbox.acknowledge(old, in: changed.container)
        }
        try expect(FileManager.default.fileExists(atPath: old.url.path), "changed source still exists after acknowledgement failure")

        let mixed = try batch(in: root.appendingPathComponent("mixed"))
        try FileManager.default.removeItem(at: mixed.urls[0])
        let mixedRead = AppGroupInbox.readPending(in: mixed.container)
        try expect(mixedRead.files.count == 1 && !mixedRead.errors.isEmpty &&
                   FileManager.default.fileExists(atPath: mixed.urls[1].path),
                   "one missing attachment reports an error but does not block or remove valid siblings")
        let staging = mixed.container.appendingPathComponent("ShareInbox/.staging-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        try expect(AppGroupInbox.readPending(in: mixed.container).files.count == 1, "unpublished staging directories are ignored")

        let traversal = try batch(in: root.appendingPathComponent("traversal"), count: 1)
        try mutateManifest(traversal) { json in
            var entries = json["files"] as! [[String: Any]]
            entries[0]["relativePath"] = "../../unrelated-original.txt"
            json["files"] = entries
        }
        try expect(AppGroupInbox.readPending(in: traversal.container).files.isEmpty,
                   "manifest traversal cannot be consumed")
        let duplicate = try batch(in: root.appendingPathComponent("duplicate"))
        try mutateManifest(duplicate) { json in
            let entries = json["files"] as! [[String: Any]]
            json["files"] = [entries[0], entries[0]]
        }
        try expect(AppGroupInbox.readPending(in: duplicate.container).files.isEmpty &&
                   FileManager.default.fileExists(atPath: duplicate.urls[0].path), "duplicate IDs are rejected without removing originals")

        let link = try batch(in: root.appendingPathComponent("linked-source"), count: 1)
        try FileManager.default.removeItem(at: link.urls[0])
        try FileManager.default.createSymbolicLink(at: link.urls[0], withDestinationURL: victim)
        let linkRead = AppGroupInbox.readPending(in: link.container)
        try expect(linkRead.files.isEmpty && !linkRead.errors.isEmpty, "final attachment symlinks are rejected")
        let parentLink = try batch(in: root.appendingPathComponent("linked-items"), count: 1)
        let items = parentLink.directory.appendingPathComponent("items")
        let renamed = parentLink.directory.appendingPathComponent("real-items")
        try FileManager.default.moveItem(at: items, to: renamed)
        try FileManager.default.createSymbolicLink(at: items, withDestinationURL: renamed)
        try expect(AppGroupInbox.readPending(in: parentLink.container).files.isEmpty,
                   "attachment parent directory symlinks are rejected")
        let huge = try batch(in: root.appendingPathComponent("huge-manifest"), count: 1)
        try Data(repeating: 0, count: 1024 * 1024 + 1).write(to: huge.directory.appendingPathComponent("manifest.json"))
        try expect(AppGroupInbox.readPending(in: huge.container).files.isEmpty &&
                   FileManager.default.fileExists(atPath: huge.urls[0].path), "oversized manifests are bounded before allocation and leave originals intact")
        let victimAfter = try Data(contentsOf: victim)
        try expect(victimAfter == victimData, "unrelated files survive every unsafe path and receipt test")

        let imports = root.appendingPathComponent("file-imports", isDirectory: true)
        try FileManager.default.createDirectory(at: imports, withIntermediateDirectories: true)
        let movie = imports.appendingPathComponent("选择的视频.mov")
        let payload = Data(repeating: 0x71, count: 2 * 1024 * 1024 + 17)
        try payload.write(to: movie)
        let imported = imports.appendingPathComponent("copied.mov")
        try await FileIO.copyImportedFile(from: movie, to: imported)
        let movieBytes = try Data(contentsOf: imported)
        try expect(movieBytes == payload, "Files/movie import copies a multi-chunk source completely")
        let zero = imports.appendingPathComponent("empty.bin")
        try Data().write(to: zero)
        let zeroCopy = imports.appendingPathComponent("empty-copy.bin")
        try await FileIO.copyImportedFile(from: zero, to: zeroCopy)
        let zeroSize = try FileIO.size(of: zeroCopy)
        try expect(zeroSize == 0, "zero-byte files can be imported and queued")
        let oversized = imports.appendingPathComponent("oversized.mov")
        try Data().write(to: oversized)
        let largeHandle = try FileHandle(forWritingTo: oversized)
        try largeHandle.truncate(atOffset: 4 * 1024 * 1024 * 1024 + 1)
        try largeHandle.close()
        var rejected = false
        do { try await FileIO.copyImportedFile(from: oversized, to: imports.appendingPathComponent("must-not-copy.mov")) }
        catch { rejected = true }
        try expect(rejected && !FileManager.default.fileExists(atPath: imports.appendingPathComponent("must-not-copy.mov").path),
                   "oversized sparse files are rejected before copying or allocating their contents")
        print("PASS: all durable share inbox and file import regressions")
    }
}
