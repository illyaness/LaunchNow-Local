import Foundation
import SwiftData
import SQLite3
import Darwin

// 启动、导入与导出使用同一目录。独立版从不打开原版的 LaunchNow/Data.store。
enum LayoutStorage {
    private static let previewID = "Kevin.LaunchNow.DragTest"
    private static let localID = "io.github.illyaness.LaunchNowLocal"
    static let isIsolated = Bundle.main.bundleIdentifier == previewID

    static func directory() throws -> URL {
        let manager = FileManager.default
        let directory: URL
        if isIsolated {
            let checking = ProcessInfo.processInfo.arguments.contains("--verify-drag")
            let name = checking ? "LaunchNow-DragTest-Verification" : "LaunchNow-DragTest"
            directory = manager.temporaryDirectory.appendingPathComponent(name, isDirectory: true)
        } else {
            let support = try manager.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                          appropriateFor: nil, create: true)
            directory = support.appendingPathComponent("LaunchNow Local", isDirectory: true)
        }
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        try checkDirectory(directory)
        return directory
    }

    // AppStore 初始化前执行。仅第一次启动迁移预览版，已存在的本地布局和偏好优先。
    static func prepareForLaunch() throws {
        guard Bundle.main.bundleIdentifier == localID else { return }
        let local = try directory().appendingPathComponent("Data.store")
        guard try stamp(local) == nil else { return }
        try requireEmptyDestination(local)

        let defaults = UserDefaults.standard
        let migrationKey = "didImportLaunchNowPreview"
        guard !defaults.bool(forKey: migrationKey) else { return }
        let preview = FileManager.default.temporaryDirectory.appendingPathComponent("LaunchNow-DragTest/Data.store")
        if try stamp(preview) != nil {
            try backupStore(from: preview, to: local)
        }
        let oldValues = defaults.persistentDomain(forName: previewID) ?? [:]
        let localValues = defaults.persistentDomain(forName: localID) ?? [:]
        for (key, value) in preferencesToImport(oldValues, current: localValues) {
            defaults.set(value, forKey: key)
        }
        defaults.set(true, forKey: migrationKey)
    }

    static func preferencesToImport(_ old: [String: Any], current: [String: Any]) -> [String: Any] {
        let keys = ["dragAnimationSpeed", "reorderDelay", "scrollSensitivity", "iconScale",
                    "showAppNameBelowIcon", "materialOpacity", "isFullscreenMode", "savedWindowFrame",
                    "hiddenApplicationPaths", "defaultApplicationSearchPaths", "customApplicationSearchPaths"]
        return old.filter { keys.contains($0.key) && current[$0.key] == nil }
    }

    // 即便以只读方式打开 WAL 库，SQLite 也可能创建或更新 -shm。先复制稳定的主文件
    // 和 WAL，再由 SQLite 的备份 API 整合已提交的事务，不在原目录打开 SQLite 连接。
    static func backupStore(from source: URL, to destination: URL) throws {
        let manager = FileManager.default
        let parent = destination.deletingLastPathComponent()
        try checkDirectory(parent)
        try checkDirectory(source.deletingLastPathComponent())
        try requireEmptyDestination(destination)
        let work = parent.appendingPathComponent(".snapshot-" + UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: work, withIntermediateDirectories: false,
                                    attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: work) }
        let copy = work.appendingPathComponent("source")
        let output = work.appendingPathComponent("backup")
        let suffixes = ["", "-wal", "-journal"]
        let files = suffixes.map { URL(fileURLWithPath: source.path + $0) }
        let before = try files.map(stamp)
        guard let main = before[0], main.size > 0 else { throw CocoaError(.fileReadCorruptFile) }
        for i in files.indices where before[i] != nil {
            try manager.copyItem(at: files[i], to: URL(fileURLWithPath: copy.path + suffixes[i]))
        }
        guard try files.map(stamp) == before else { throw POSIXError(.EBUSY) }
        try consolidate(copy, to: output)
        // 同卷独占发布，源库损坏、磁盘满或另一进程先完成时均不替换已有文件。
        try requireEmptyDestination(destination)
        guard renamex_np(output.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    private static func consolidate(_ source: URL, to destination: URL) throws {
        var input: OpaquePointer?
        var output: OpaquePointer?
        defer { sqlite3_close(input); sqlite3_close(output) }
        guard sqlite3_open_v2(source.path, &input, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
              sqlite3_open_v2(destination.path, &output,
                              SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK,
              let backup = sqlite3_backup_init(output, "main", input, "main") else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let step = sqlite3_backup_step(backup, -1)
        let finish = sqlite3_backup_finish(backup)
        guard step == SQLITE_DONE, finish == SQLITE_OK else {
            if step == SQLITE_FULL || finish == SQLITE_FULL { throw CocoaError(.fileWriteOutOfSpace) }
            throw CocoaError(.fileReadCorruptFile)
        }
        // 发布前确认可单文件恢复，没有依赖私有工作目录里的日志。
        guard sqlite3_exec(output, "PRAGMA journal_mode=DELETE", nil, nil, nil) == SQLITE_OK else {
            throw CocoaError(.fileWriteUnknown)
        }
        var check: OpaquePointer?
        defer { sqlite3_finalize(check) }
        guard sqlite3_prepare_v2(output, "PRAGMA quick_check", -1, &check, nil) == SQLITE_OK,
              sqlite3_step(check) == SQLITE_ROW, let message = sqlite3_column_text(check, 0),
              String(cString: message) == "ok" else { throw CocoaError(.fileReadCorruptFile) }
    }

    private static func checkDirectory(_ url: URL) throws {
        let info = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard info.isDirectory == true, info.isSymbolicLink != true else {
            throw CocoaError(.fileReadUnsupportedScheme)
        }
    }

    private static func requireEmptyDestination(_ file: URL) throws {
        for suffix in ["", "-wal", "-shm", "-journal"] {
            guard try stamp(URL(fileURLWithPath: file.path + suffix)) == nil else {
                throw CocoaError(.fileWriteFileExists)
            }
        }
    }

    private struct Stamp: Equatable {
        let inode: ino_t
        let size: off_t
        let seconds: time_t
        let nanoseconds: Int
    }

    private static func stamp(_ url: URL) throws -> Stamp? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            if errno == ENOENT { return nil }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        guard (info.st_mode & S_IFMT) == S_IFREG else { throw CocoaError(.fileReadCorruptFile) }
        return Stamp(inode: info.st_ino, size: info.st_size, seconds: info.st_mtimespec.tv_sec,
                     nanoseconds: info.st_mtimespec.tv_nsec)
    }
}

// MARK: - 统一持久化模型（顶层项：应用或文件夹）
@Model
final class TopItemData {
    // 统一主键：对于应用可使用 appPath，对于文件夹使用 folderId
    @Attribute(.unique) var id: String
    var kind: String                 // "app" or "folder"
    var orderIndex: Int              // 顶层混合顺序索引
    // 应用字段
    var appPath: String?
    // 文件夹字段
    var folderName: String?
    var appPaths: [String]           // 文件夹内的应用顺序
    // 时间戳
    var createdAt: Date
    var updatedAt: Date

    // 文件夹构造
    init(folderId: String,
         folderName: String,
         appPaths: [String],
         orderIndex: Int,
         createdAt: Date = Date(),
         updatedAt: Date = Date()) {
        self.id = folderId
        self.kind = "folder"
        self.orderIndex = orderIndex
        self.appPath = nil
        self.folderName = folderName
        self.appPaths = appPaths
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    // 应用构造
    init(appPath: String,
         orderIndex: Int,
         createdAt: Date = Date(),
         updatedAt: Date = Date()) {
        self.id = appPath
        self.kind = "app"
        self.orderIndex = orderIndex
        self.appPath = appPath
        self.folderName = nil
        self.appPaths = []
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    // 空槽位构造
    init(emptyId: String,
         orderIndex: Int,
         createdAt: Date = Date(),
         updatedAt: Date = Date()) {
        self.id = emptyId
        self.kind = "empty"
        self.orderIndex = orderIndex
        self.appPath = nil
        self.folderName = nil
        self.appPaths = []
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

// MARK: - 每页独立排序持久化模型（按“页-槽位”存储）
@Model
final class PageEntryData {
    // 槽位唯一键：例如 "page-0-pos-3"
    @Attribute(.unique) var slotId: String
    var pageIndex: Int
    var position: Int
    var kind: String          // "app" | "folder" | "empty"
    // app 条目
    var appPath: String?
    // folder 条目
    var folderId: String?
    var folderName: String?
    var appPaths: [String]
    // 时间戳
    var createdAt: Date
    var updatedAt: Date

    init(slotId: String,
         pageIndex: Int,
         position: Int,
         kind: String,
         appPath: String? = nil,
         folderId: String? = nil,
         folderName: String? = nil,
         appPaths: [String] = [],
         createdAt: Date = Date(),
         updatedAt: Date = Date()) {
        self.slotId = slotId
        self.pageIndex = pageIndex
        self.position = position
        self.kind = kind
        self.appPath = appPath
        self.folderId = folderId
        self.folderName = folderName
        self.appPaths = appPaths
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

extension PageEntryData {
    func update(_ item: LaunchpadItem, pageIndex: Int, position: Int) {
        let kind: String
        var path: String?
        var folder: FolderInfo?
        switch item {
        case .app(let app):
            kind = "app"
            path = app.id
        case .folder(let current):
            kind = "folder"
            folder = current
        case .empty:
            kind = "empty"
        }

        // 同一槽位切换类型时也要清除上一个条目的路径或文件夹字段。
        let paths = folder?.apps.map(\.id) ?? []
        guard self.pageIndex != pageIndex || self.position != position || self.kind != kind ||
              appPath != path || folderId != folder?.id || folderName != folder?.name ||
              appPaths != paths else { return }
        self.pageIndex = pageIndex
        self.position = position
        self.kind = kind
        appPath = path
        folderId = folder?.id
        folderName = folder?.name
        appPaths = paths
        if let folder { createdAt = folder.createdAt }
        updatedAt = Date()
    }
}
