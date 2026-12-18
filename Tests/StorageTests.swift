import Foundation
import SwiftData
import SQLite3

@main
enum StorageTests {
    private static func expectFailure(_ block: () throws -> Void) {
        do { try block(); preconditionFailure("Unexpectedly published a backup") } catch {}
    }

    @MainActor
    static func main() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent("LaunchNow-storage-" + UUID().uuidString)
        try manager.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: root) }
        let source = root.appendingPathComponent("Preview.store")
        let local = root.appendingPathComponent("Data.store")
        let path = "/Synthetic/Example.app"
        let expected = [path, "/Synthetic/Two.app"]
        let live = try ModelContainer(for: TopItemData.self, PageEntryData.self,
                                      configurations: ModelConfiguration(url: source))
        let item = PageEntryData(slotId: "page-0-pos-0", pageIndex: 0, position: 0,
                                 kind: "folder", folderId: "tools", folderName: "Tools", appPaths: expected)
        live.mainContext.insert(item)
        try live.mainContext.save()
        let wal = URL(fileURLWithPath: source.path + "-wal")
        let memory = URL(fileURLWithPath: source.path + "-shm")
        let originals = try [source, wal, memory].map { try Data(contentsOf: $0) }
        precondition(!originals[1].isEmpty)

        // Backup while SwiftData is still open. Include WAL changes without touching the source.
        try LayoutStorage.backupStore(from: source, to: local)
        let after = try [source, wal, memory].map { try Data(contentsOf: $0) }
        precondition(after == originals)
        precondition(!manager.fileExists(atPath: local.path + "-wal"))
        let saved = try Data(contentsOf: local)
        item.folderName = "Changed after import"
        try live.mainContext.save()
        expectFailure { try LayoutStorage.backupStore(from: source, to: local) }
        let unchanged = try Data(contentsOf: local)
        precondition(saved == unchanged)

        let loaded = try ModelContainer(for: TopItemData.self, PageEntryData.self,
                                        configurations: ModelConfiguration(url: local))
        let rows = try loaded.mainContext.fetch(FetchDescriptor<PageEntryData>())
        precondition(rows.count == 1 && rows[0].folderName == "Tools" && rows[0].appPaths == expected)

        let blocked = root.appendingPathComponent("Blocked.store")
        try Data("keep".utf8).write(to: URL(fileURLWithPath: blocked.path + "-wal"))
        expectFailure { try LayoutStorage.backupStore(from: source, to: blocked) }
        precondition(!manager.fileExists(atPath: blocked.path))
        let missing = root.appendingPathComponent("Missing.store")
        let bad = root.appendingPathComponent("Bad.store")
        let invalidOutput = root.appendingPathComponent("BadCopy.store")
        try Data("Not SQLite".utf8).write(to: bad)
        expectFailure { try LayoutStorage.backupStore(from: missing, to: invalidOutput) }
        expectFailure { try LayoutStorage.backupStore(from: bad, to: invalidOutput) }
        precondition(!manager.fileExists(atPath: invalidOutput.path))

        let old: [String: Any] = ["dragAnimationSpeed": 0.75, "reorderDelay": 1.5, "unknown": 1]
        let migrated = LayoutStorage.preferencesToImport(old, current: ["reorderDelay": 0.7])
        precondition(migrated.count == 1 && migrated["dragAnimationSpeed"] as? Double == 0.75)
        print("Persistent storage, WAL recovery and independent preference tests passed")
    }
}
