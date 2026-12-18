import AppKit
import Foundation
import SwiftData

// The command-line test links the store without starting the application delegate.
final class AppDelegate {
    static let shared: AppDelegate? = nil
    func updateWindowMode(isFullscreen: Bool) {}
}

@main
struct StoreRoundTrip {
    @MainActor
    static func main() throws {
        let configuration = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: TopItemData.self, PageEntryData.self, configurations: configuration)
        let context = container.mainContext
        let icon = NSImage(size: NSSize(width: 1, height: 1))
        let apps = (0...36).map { index in
            AppInfo(name: "Example", icon: icon, url: URL(fileURLWithPath: "/Synthetic/\(index).app", isDirectory: true))
        }

        // Reproduce different slot keys for the same path, plus a folder and one unaffected neighbour.
        for index in 0..<70 {
            let page = index / 35
            let position = index % 35
            let row = PageEntryData(slotId: "page-\(page)-pos-\(position)", pageIndex: page,
                                    position: position, kind: "empty")
            if index <= 35 || index == 37 {
                row.kind = "app"
                row.appPath = apps[index == 37 ? 35 : index % 35].id
            } else if index == 36 {
                row.kind = "folder"
                row.folderId = "tools"
                row.folderName = "Tools"
                row.appPaths = [apps[36].id]
            }
            context.insert(row)
        }
        try context.save()

        let store = AppStore()
        store.modelContext = context
        store.apps = apps
        store.loadAllOrder()
        let folder = LaunchpadItem.folder(store.folders[0])
        precondition(store.items[35] == folder && store.items[36] == .app(apps[35]))
        precondition(store.moveItem(folder, to: 0) == 0)
        precondition(store.items.count == 70 && store.items[35] == .app(apps[34]))
        precondition(store.items == store.filteredItems)
        let saved = try context.fetch(FetchDescriptor<PageEntryData>())
        precondition(saved.count == 70 && Set(saved.compactMap(\.appPath)).count == 36)
        precondition(saved.filter { $0.kind == "app" }.count == 36)
        let first = saved.first { $0.slotId == "page-0-pos-0" }!
        let modified = first.updatedAt
        precondition(first.appPath == nil && first.folderId == "tools")
        precondition(saved.filter { $0.kind != "folder" }.allSatisfy { $0.folderId == nil && $0.appPaths.isEmpty })
        store.saveAllOrder()
        let repeated = try context.fetch(FetchDescriptor<PageEntryData>())
        precondition(repeated.count == 70 && repeated.contains { $0.slotId == first.slotId && $0.updatedAt == modified })

        let reloaded = AppStore()
        reloaded.modelContext = ModelContext(container)
        reloaded.apps = apps
        reloaded.loadAllOrder()
        precondition(reloaded.items.filter { !$0.isEmptySlot } == store.items.filter { !$0.isEmptySlot })
        precondition(reloaded.items[35] == .app(apps[34]))
        precondition(reloaded.folders[0].name == "Tools" && reloaded.folders[0].apps == [apps[36]])

        // A search result can represent an app that already belongs to another folder.
        let destination = reloaded.createFolder(with: [apps[0], apps[1]], name: "Work", insertAt: 2)
        reloaded.addAppToFolder(apps[36], folder: destination)
        precondition(reloaded.folders.count == 1 && reloaded.folders[0].apps == [apps[0], apps[1], apps[36]])
        precondition(!reloaded.items.contains(folder) && !reloaded.items.contains(.app(apps[36])))

        // Drag a later app onto an earlier one, then add a member from the next page.
        precondition(reloaded.items[2] == .app(apps[3]) && reloaded.items[6] == .app(apps[7]))
        let group = reloaded.createFolder(with: [apps[7], apps[3]], name: "Group", insertAt: 2)
        precondition(reloaded.items[2] == .folder(group) && group.apps == [apps[7], apps[3]])
        precondition(reloaded.items[35] == .app(apps[34]))
        reloaded.addAppToFolder(apps[34], folder: group)

        let restored = AppStore()
        restored.modelContext = ModelContext(container)
        restored.apps = apps
        restored.loadAllOrder()
        for layout in [reloaded, restored] {
            precondition(layout.items[1] == .app(apps[2]) && layout.items[3] == .app(apps[4]))
            precondition(layout.items[35] == .app(apps[35]) && layout.items[36].isEmptySlot)
            guard case .folder(let savedGroup) = layout.items[2] else { preconditionFailure("Folder displaced") }
            precondition(savedGroup.id == group.id && savedGroup.apps == [apps[7], apps[3], apps[34]])
            let allApps = layout.items.compactMap(\.appInfoIfApp) + layout.folders.flatMap(\.apps)
            precondition(allApps.count == apps.count && Set(allApps) == Set(apps))
        }
        print("In-memory store round trip passed")
        try importAndReadFailures(apps: apps)
        try offlineApplications()
    }

    @MainActor
    private static func offlineApplications() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let main = root.appendingPathComponent("Main.app").path
        let member = root.appendingPathComponent("Member.app").path
        let defaults = UserDefaults.standard
        let old = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        defer { defaults.setVolatileDomain(old, forName: UserDefaults.argumentDomain) }
        var arguments = old
        arguments["customApplicationSearchPaths"] = [root.path]
        defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)

        let db = try ModelContainer(for: TopItemData.self, PageEntryData.self,
                                    configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = db.mainContext
        context.insert(PageEntryData(slotId: "page-0-pos-0", pageIndex: 0, position: 0, kind: "app", appPath: main))
        context.insert(PageEntryData(slotId: "page-0-pos-1", pageIndex: 0, position: 1, kind: "folder",
                                     folderId: "offline", folderName: "Offline", appPaths: [member]))
        try context.save()
        let store = AppStore()
        precondition(store.configure(modelContext: context))
        store.processScannedApplications([])
        let restored = AppStore()
        precondition(restored.configure(modelContext: ModelContext(db)))
        for state in [store, restored] {
            precondition(state.items.first?.appInfoIfApp?.id == main)
            precondition(state.folders.first?.apps.map(\.id) == [member])
        }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        restored.processScannedApplications([], unavailableAtStart: [root.path])
        precondition(restored.items.first?.appInfoIfApp?.id == main)
        let scanned = [main, member].map { AppInfo.from(url: URL(fileURLWithPath: $0)) }
        restored.processScannedApplications(scanned)
        precondition(restored.items.first?.appInfoIfApp?.id == main)
        precondition(restored.folders.first?.apps.map(\.id) == [member])
        restored.processScannedApplications([])
        precondition(restored.apps.isEmpty && restored.folders.flatMap(\.apps).isEmpty)
        print("Offline custom directory, reconnect and uninstall tests passed")
    }

    @MainActor
    private static func importAndReadFailures(apps: [AppInfo]) throws {
        func memoryStore() throws -> ModelContainer {
            try ModelContainer(for: TopItemData.self, PageEntryData.self,
                               configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        }
        let live = try memoryStore()
        let current = AppStore()
        let originalApps = Array(apps.prefix(4))
        current.apps = originalApps
        precondition(current.configure(modelContext: live.mainContext))
        precondition(current.items.filter { !$0.isEmptySlot } == originalApps.map(LaunchpadItem.app))
        let before = current.items

        // Empty or incompatible backups must never clear the live database.
        let backup = try memoryStore()
        let source = backup.mainContext
        precondition(!current.importLayout(from: source) && current.layoutError != nil)
        let broken = PageEntryData(slotId: "page-0-pos-0", pageIndex: 0, position: 0, kind: "unknown")
        source.insert(broken)
        source.insert(TopItemData(appPath: apps[2].id, orderIndex: 0))
        try source.save()
        precondition(!current.importLayout(from: source) && current.items == before)
        let untouched = try ModelContext(live).fetch(FetchDescriptor<PageEntryData>())
        precondition(untouched.first { $0.position == 0 }?.appPath == apps[0].id)

        // Failed reads cannot fall back to old rows or let a subsequent scan overwrite the store.
        let failed = AppStore()
        precondition(!failed.configure(modelContext: source) && failed.layoutError != nil)
        failed.apps = originalApps
        failed.rebuildItems()
        precondition(!failed.saveAllOrder())
        let invalid = try ModelContext(backup).fetch(FetchDescriptor<PageEntryData>())
        let legacy = try ModelContext(backup).fetch(FetchDescriptor<TopItemData>())
        precondition(invalid.count == 1 && invalid[0].kind == "unknown" && legacy.count == 1)

        broken.kind = "folder"
        broken.folderId = "imported"
        broken.folderName = "Imported"
        broken.appPaths = [apps[3].id, apps[1].id]
        source.insert(PageEntryData(slotId: "page-0-pos-1", pageIndex: 0, position: 1, kind: "app", appPath: apps[2].id))
        try source.save()
        precondition(failed.loadAllOrder() && failed.layoutError == nil)
        precondition(current.importLayout(from: source) && current.layoutError == nil)
        let expected = FolderInfo(id: "imported", name: "Imported", apps: [apps[3], apps[1]])
        precondition(current.items.filter { !$0.isEmptySlot } == [.folder(expected), .app(apps[2]), .app(apps[0])])
        precondition(current.folders.first?.apps == expected.apps)
        let reread = AppStore()
        reread.modelContext = ModelContext(live)
        reread.apps = originalApps
        precondition(reread.loadAllOrder() && reread.items.count == current.items.count)
        precondition(reread.items.filter { !$0.isEmptySlot } == current.items.filter { !$0.isEmptySlot })
        precondition(reread.folders.first?.apps == expected.apps)
        let unchangedBackup = try ModelContext(backup).fetch(FetchDescriptor<PageEntryData>())
        precondition(unchangedBackup.count == 2 && unchangedBackup.first { $0.position == 0 }?.appPaths == broken.appPaths)

        // A legacy-only backup can be restored, but one with no resolvable apps must be rejected.
        let oldStore = try memoryStore()
        let oldContext = oldStore.mainContext
        oldContext.insert(TopItemData(appPath: "/Synthetic/Unavailable.app", orderIndex: 0))
        try oldContext.save()
        let priorImport = current.items
        precondition(!current.importLayout(from: oldContext) && current.items == priorImport)
        oldContext.insert(TopItemData(appPath: apps[2].id, orderIndex: 1))
        try oldContext.save()
        precondition(current.importLayout(from: oldContext) && current.layoutError == nil)
        precondition(current.items.first == .app(apps[2]) && current.folders.isEmpty)
        precondition(Set(current.items.compactMap(\.appInfoIfApp)) == Set(originalApps))

        // A failed save must not expose the staged import or leave pending SwiftData writes.
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("readonly.store")
        _ = try ModelContainer(for: TopItemData.self, PageEntryData.self,
                               configurations: ModelConfiguration(url: url))
        let readOnly = try ModelContainer(for: TopItemData.self, PageEntryData.self,
                                          configurations: ModelConfiguration(url: url, allowsSave: false))
        let blocked = AppStore()
        blocked.modelContext = readOnly.mainContext
        blocked.apps = originalApps
        precondition(blocked.loadAllOrder())
        blocked.rebuildItems()
        let prior = blocked.items
        precondition(!blocked.importLayout(from: source) && blocked.items == prior && blocked.folders.isEmpty)
        precondition(!readOnly.mainContext.hasChanges && blocked.layoutError != nil)
        precondition(!blocked.saveAllOrder() && blocked.layoutError != nil)
        precondition(!blocked.loadAllOrder() && blocked.items == prior)
        print("Import, failed-read protection and recovery passed")
    }
}
