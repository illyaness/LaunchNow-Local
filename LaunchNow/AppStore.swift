import Foundation
import AppKit
import Combine
import SwiftData
import UniformTypeIdentifiers
import SwiftUI

final class AppStore: ObservableObject {
    @Published var showWelcomeSheet: Bool = false
    @Published var apps: [AppInfo] = []
    @Published var folders: [FolderInfo] = []
    @Published private(set) var items: [LaunchpadItem] = []
    @Published private(set) var filteredItems: [LaunchpadItem] = []
    @Published var isSetting = false
    @Published var currentPage = 0
    @Published var searchText: String = ""
    @Published var isFullscreenMode: Bool = false {
        didSet {
            UserDefaults.standard.set(isFullscreenMode, forKey: "isFullscreenMode")
            DispatchQueue.main.async { [weak self] in
                if let appDelegate = AppDelegate.shared {
                    appDelegate.updateWindowMode(isFullscreen: self?.isFullscreenMode ?? false)
                }
            }
            
            triggerGridRefresh()
        }
    }
    
    @Published var scrollSensitivity: Double = 0.15 {
        didSet {
            UserDefaults.standard.set(scrollSensitivity, forKey: "scrollSensitivity")
        }
    }

    @Published var dragAnimationSpeed = DragSettings.defaultSpeed {
        didSet { UserDefaults.standard.set(dragAnimationSpeed, forKey: "dragAnimationSpeed") }
    }

    @Published var reorderDelay = DragSettings.defaultDelay {
        didSet { UserDefaults.standard.set(reorderDelay, forKey: "reorderDelay") }
    }
    
    @Published var iconScale: Double = 0.8 {
        didSet {
            UserDefaults.standard.set(iconScale, forKey: "iconScale")
            triggerGridRefresh()
        }
    }
    
    @Published var showAppNameBelowIcon: Bool = true {
        didSet {
            UserDefaults.standard.set(showAppNameBelowIcon, forKey: "showAppNameBelowIcon")
            triggerGridRefresh()
        }
    }

    @Published var isGlobalPinchEnabled: Bool = false {
        didSet {
            UserDefaults.standard.set(isGlobalPinchEnabled, forKey: "isGlobalPinchEnabled")
        }
    }
    
    @Published var materialOpacity: Double = 0.72 {
        didSet {
            UserDefaults.standard.set(materialOpacity, forKey: "materialOpacity")
        }
    }
    
    @Published var referenceContentSize: CGSize = .zero

    private let hiddenAppsDefaultsKey = "hiddenApplicationPaths"
    @Published var hiddenAppPaths: Set<String> = [] {
        didSet {
            UserDefaults.standard.set(Array(hiddenAppPaths), forKey: hiddenAppsDefaultsKey)
            applyHiddenApps()
        }
    }
    
    // Option 模式：仅允许创建/加入文件夹，禁止网格让位与插入
    @Published var isOptionFolderMode: Bool = false
    
    // 缓存管理器
    private let cacheManager = AppCacheManager.shared
    
    // 文件夹相关状态
    @Published var openFolder: FolderInfo? = nil {
        didSet {
            // When closing an open folder, ensure we reset editing/dragging states so grid drag works again
            if oldValue != nil && openFolder == nil {
                // End any folder-name editing session
                isFolderNameEditing = false
                // Exit option mode
                isOptionFolderMode = false
                // Clear drag handoff states ONLY if not currently handing off a drag
                if handoffDraggingApp == nil {
                    handoffDragScreenLocation = nil
                }
                // Do not reset handoffDraggingApp here to allow cross-surface drag handoff
                // Reset keyboard activation flag
                openFolderActivatedByKeyboard = false
                // Ensure UI refreshes and grid becomes interactive again
                triggerFolderUpdate()
                triggerGridRefresh()
            }
        }
    }
    @Published var openFolderActivatedByKeyboard: Bool = false
    @Published var isFolderNameEditing: Bool = false
    @Published var handoffDraggingApp: AppInfo? = nil
    @Published var handoffDragScreenLocation: CGPoint? = nil
    
    // 触发器
    @Published var folderUpdateTrigger: UUID = UUID()
    @Published var gridRefreshTrigger: UUID = UUID()
    
    var modelContext: ModelContext?
    @Published private(set) var layoutError: String?
    private var needsSaveRetry = false
    
    private var isConfigured: Bool = false

    // MARK: - Auto rescan (FSEvents)
    private var fsEventStream: FSEventStreamRef?
    private var pendingChangedAppPaths: Set<String> = []
    private var pendingForceFullScan: Bool = false
    private let fullRescanThreshold: Int = 50
    private var scanGeneration = 0

    // 状态标记
    private var hasPerformedInitialScan: Bool = false
    private var cancellables: Set<AnyCancellable> = []
    private var hasAppliedOrderFromStore: Bool = false
    
    // 后台刷新队列与节流
    private let refreshQueue = DispatchQueue(label: "app.store.refresh", qos: .userInitiated)
    private let searchQueue = DispatchQueue(label: "app.store.search", qos: .userInitiated)
    private var gridRefreshWorkItem: DispatchWorkItem?
    private var folderUpdateWorkItem: DispatchWorkItem?
    private var rescanWorkItem: DispatchWorkItem?
    private let fsEventsQueue = DispatchQueue(label: "app.store.fsevents")
    private let fsEventsStateLock = NSLock()
    private let searchIndexLock = NSLock()
    private var appNameIndex: [String: String] = [:]
    private var folderNameIndex: [String: String] = [:]
    
    // 计算属性
    private var itemsPerPage: Int { GridLayout.itemsPerPage }
    
    private let systemDefaultSearchPaths: [String] = [
        "/Applications",
        "\(NSHomeDirectory())/Applications",
        "/System/Applications",
        "/System/Cryptexes/App/System/Applications"
    ]

    @Published var defaultSearchPaths: [String] = [] {
        didSet {
            UserDefaults.standard.set(defaultSearchPaths, forKey: "defaultApplicationSearchPaths")
            if isConfigured {
                restartAutoRescan()
                scanApplicationsWithOrderPreservation()
                // 扫描应用是异步的，这里稍作延迟后清理空页面，确保扫描结果已应用
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
                    self?.removeEmptyPages()
                }
            }
        }
    }

    @Published var customSearchPaths: [String] = [] {
        didSet {
            UserDefaults.standard.set(customSearchPaths, forKey: "customApplicationSearchPaths")
            // 路径发生变化时，重启自动扫描监听并触发一次智能扫描
            if isConfigured {
                restartAutoRescan()
                scanApplicationsWithOrderPreservation()
                // 扫描应用是异步的，这里稍作延迟后清理空页面，确保扫描结果已应用
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                    self?.removeEmptyPages()
                }
            }
        }
    }

    private func effectiveApplicationSearchPaths() -> [String] {
        let all = defaultSearchPaths + customSearchPaths
        // 去重 + 仅保留存在的目录
        var seen = Set<String>()
        var result: [String] = []
        for raw in all {
            let path = (raw as NSString).expandingTildeInPath
            if !seen.contains(path), FileManager.default.fileExists(atPath: path, isDirectory: nil) {
                seen.insert(path)
                result.append(path)
            }
        }
        return result
    }

    // 目录临时离线和用户从搜索范围移除目录是两件事。仅保护仍在设置中的目录。
    private var unavailableCustomRoots: Set<String> {
        Set(customSearchPaths.compactMap { raw -> String? in
            let path = URL(fileURLWithPath: (raw as NSString).expandingTildeInPath).standardizedFileURL.path
            let manager = FileManager.default
            return manager.isReadableFile(atPath: path) && manager.isExecutableFile(atPath: path) ? nil : path
        })
    }

    private static func isUnavailable(_ path: String, in roots: Set<String>) -> Bool {
        roots.contains { path.hasPrefix($0 + "/") }
    }

    private func isPathUnderEffectiveSearchPaths(_ path: String) -> Bool {
        let expanded = (path as NSString).expandingTildeInPath
        let bases = effectiveApplicationSearchPaths()
        for base in bases {
            if expanded == base || expanded.hasPrefix(base + "/") {
                return true
            }
        }
        return false
    }

    func isAppHidden(path: String) -> Bool {
        hiddenAppPaths.contains(path)
    }

    func setAppHidden(_ hidden: Bool, app: AppInfo) {
        let path = app.url.path
        if hidden {
            hiddenAppPaths.insert(path)
        } else {
            hiddenAppPaths.remove(path)
            ensureAppInTopLevelIfNeeded(app)
        }
    }

    private func ensureAppInTopLevelIfNeeded(_ app: AppInfo) {
        guard FileManager.default.fileExists(atPath: app.url.path) else { return }
        if !apps.contains(where: { $0.url.path == app.url.path }) {
            apps.append(app)
            apps.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        }
    }

    private func applyHiddenApps() {
        guard isConfigured else { return }

        var foldersChanged = false
        if !hiddenAppPaths.isEmpty {
            for idx in folders.indices {
                let before = folders[idx].apps.count
                folders[idx].apps.removeAll { isAppHidden(path: $0.url.path) }
                if folders[idx].apps.count != before {
                    foldersChanged = true
                }
            }
        }

        if foldersChanged {
            folders.removeAll { $0.apps.isEmpty }
        }

        rebuildItems()
        removeEmptyPages()
        pruneEmptyFolders()
        triggerFolderUpdate()
        triggerGridRefresh()
        saveAllOrder()
    }

    func hidableApps(searchText: String) -> [AppInfo] {
        var byPath: [String: AppInfo] = [:]
        for app in apps {
            byPath[app.url.path] = app
        }
        for folder in folders {
            for app in folder.apps {
                if byPath[app.url.path] == nil {
                    byPath[app.url.path] = app
                }
            }
        }
        for path in hiddenAppPaths {
            if byPath[path] != nil { continue }
            guard isPathUnderEffectiveSearchPaths(path) else { continue }
            let url = URL(fileURLWithPath: path)
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            byPath[path] = appInfo(from: url)
        }
        let allApps = Array(byPath.values)
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered: [AppInfo]
        if query.isEmpty {
            filtered = allApps
        } else {
            filtered = allApps.filter { app in
                app.name.lowercased().contains(query) || app.url.path.lowercased().contains(query)
            }
        }
        return filtered.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    init() {
        dragAnimationSpeed = DragSettings.speed(UserDefaults.standard.object(forKey: "dragAnimationSpeed") as? Double)
        reorderDelay = DragSettings.delay(UserDefaults.standard.object(forKey: "reorderDelay") as? Double)
        self.isFullscreenMode = UserDefaults.standard.bool(forKey: "isFullscreenMode")
        self.scrollSensitivity = UserDefaults.standard.double(forKey: "scrollSensitivity")
        // 如果没有保存过设置，使用默认值
        if self.scrollSensitivity == 0.0 {
            self.scrollSensitivity = 0.15
        }
        let savedIconScale = UserDefaults.standard.object(forKey: "iconScale") as? Double
        if let savedIconScale, savedIconScale > 0 {
            self.iconScale = savedIconScale
        } else {
            self.iconScale = 0.8
        }
        self.showAppNameBelowIcon = UserDefaults.standard.object(forKey: "showAppNameBelowIcon") as? Bool ?? true
        self.isGlobalPinchEnabled = UserDefaults.standard.bool(forKey: "isGlobalPinchEnabled")
        let savedMaterialOpacity = UserDefaults.standard.object(forKey: "materialOpacity") as? Double
        if let savedMaterialOpacity, savedMaterialOpacity > 0 {
            self.materialOpacity = savedMaterialOpacity
        }
        
        if let savedDefaults = UserDefaults.standard.array(forKey: "defaultApplicationSearchPaths") as? [String], !savedDefaults.isEmpty {
            self.defaultSearchPaths = savedDefaults
        } else {
            self.defaultSearchPaths = systemDefaultSearchPaths
        }
        if let savedCustom = UserDefaults.standard.array(forKey: "customApplicationSearchPaths") as? [String] {
            self.customSearchPaths = savedCustom
        }

        if let savedHidden = UserDefaults.standard.array(forKey: hiddenAppsDefaultsKey) as? [String] {
            self.hiddenAppPaths = Set(savedHidden)
        }
    }

    func resetDefaultSearchPaths() {
        self.defaultSearchPaths = systemDefaultSearchPaths
        self.customSearchPaths = []
    }

    @discardableResult
    func configure(modelContext: ModelContext) -> Bool {
        self.modelContext = modelContext
        // The layout writer owns this context. SwiftData must not autosave a partial import.
        modelContext.autosaveEnabled = false
        guard loadAllOrder() else { return false }
        self.isConfigured = true
        
        // 监听items变化，自动保存排序
        $items
            .debounce(for: .seconds(0.5), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self = self, !self.items.isEmpty else { return }
                // 延迟保存，避免频繁保存
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                    self.saveAllOrder()
                }
            }
            .store(in: &cancellables)
        
        Publishers.CombineLatest($apps, $folders)
            .receive(on: searchQueue)
            .sink { [weak self] apps, folders in
                self?.updateSearchIndex(apps: apps, folders: folders)
            }
            .store(in: &cancellables)
        
        Publishers.CombineLatest($items, $searchText)
            .debounce(for: .milliseconds(100), scheduler: DispatchQueue.main)
            .receive(on: searchQueue)
            .sink { [weak self] items, searchText in
                self?.rebuildFilteredItems(items: items, searchText: searchText)
            }
            .store(in: &cancellables)
        
        filteredItems = items
        applyHiddenApps()
        return true
    }

    // MARK: - Order Persistence
    func applyOrderAndFolders() {
        self.loadAllOrder()
    }

    // MARK: - Initial scan (once)
    func performInitialScanIfNeeded() {
        // 先尝试加载持久化数据，避免被扫描覆盖（不提前设置标记）
        guard hasAppliedOrderFromStore || loadAllOrder() else { return }
        
        // 然后进行扫描，但保持现有顺序
        hasPerformedInitialScan = true
        scanApplicationsWithOrderPreservation()
        
        // 扫描完成后生成缓存
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            self?.generateCacheAfterScan()
        }
    }

    func scanApplications(loadPersistedOrder: Bool = true) {
        DispatchQueue.global(qos: .userInitiated).async {
            var found: [AppInfo] = []
            var seenPaths = Set<String>()

            for path in self.effectiveApplicationSearchPaths() {
                let url = URL(fileURLWithPath: path)
                
                if let enumerator = FileManager.default.enumerator(
                    at: url,
                    includingPropertiesForKeys: [.isDirectoryKey],
                    options: [.skipsHiddenFiles, .skipsPackageDescendants]
                ) {
                    for case let item as URL in enumerator {
                        let resolved = item.resolvingSymlinksInPath()
                        guard resolved.pathExtension == "app",
                              self.isValidApp(at: resolved),
                              !self.isInsideAnotherApp(resolved) else { continue }
                        if !seenPaths.contains(resolved.path) {
                            seenPaths.insert(resolved.path)
                            found.append(self.appInfo(from: resolved))
                        }
                    }
                }
            }

            let sorted = found.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            DispatchQueue.main.async {
                self.apps = sorted
                if loadPersistedOrder {
                    self.rebuildItems()
                    self.loadAllOrder()
                } else {
                    self.items = sorted.map { .app($0) }
                    self.saveAllOrder()
                }
                
                // 扫描完成后生成缓存
                self.generateCacheAfterScan()
            }
        }
    }
    
    /// 只在后台扫描磁盘，合并时使用主线程上的最新布局。
    func scanApplicationsWithOrderPreservation() {
        scanGeneration += 1
        let generation = scanGeneration
        let unavailable = unavailableCustomRoots
        let paths = effectiveApplicationSearchPaths()
        DispatchQueue.global(qos: .userInitiated).async {
            var found: [AppInfo] = []

            // 使用并发队列加速扫描
            let scanQueue = DispatchQueue(label: "app.scan", attributes: .concurrent)
            let group = DispatchGroup()
            let lock = NSLock()
            
            // 扫描所有应用
            for path in paths {
                group.enter()
                scanQueue.async {
                    let url = URL(fileURLWithPath: path)
                    
                    if let enumerator = FileManager.default.enumerator(
                        at: url,
                        includingPropertiesForKeys: [.isDirectoryKey],
                        options: [.skipsHiddenFiles, .skipsPackageDescendants]
                    ) {
                        var localFound: [AppInfo] = []
                        var localSeenPaths = Set<String>()
                        
                        for case let item as URL in enumerator {
                            let resolved = item.resolvingSymlinksInPath()
                            guard resolved.pathExtension == "app",
                                  self.isValidApp(at: resolved),
                                  !self.isInsideAnotherApp(resolved) else { continue }
                            if !localSeenPaths.contains(resolved.path) {
                                localSeenPaths.insert(resolved.path)
                                localFound.append(self.appInfo(from: resolved))
                            }
                        }
                        
                        // 线程安全地合并结果
                        lock.lock()
                        found.append(contentsOf: localFound)
                        lock.unlock()
                    }
                    group.leave()
                }
            }
            
            group.wait()
            
            let scanned = found.uniqueByID().sorted {
                $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
            }
            DispatchQueue.main.async {
                guard self.scanGeneration == generation else { return }
                self.processScannedApplications(scanned, unavailableAtStart: unavailable)
                self.generateCacheAfterScan()
            }
        }
    }

    /// 手动触发完全重新扫描（用于设置中的手动刷新）
    func forceFullRescan() {
        // 清除缓存
        cacheManager.clearAllCaches()
        
        hasPerformedInitialScan = false
        scanApplicationsWithOrderPreservation()
    }
    
    /// 按旧清单顺序更新已有的应用，新增应用只合并一次。槽位顺序以当前网格为准。
    func processScannedApplications(_ scanned: [AppInfo], unavailableAtStart: Set<String> = []) {
        let unavailable = unavailableAtStart.union(unavailableCustomRoots)
        let byPath = scanned.firstByID
        let previous = apps.uniqueByID()
        let known = Set(previous.map(\.id))
        apps = previous.compactMap { app in
            byPath[app.id] ?? (Self.isUnavailable(app.id, in: unavailable) ? app : nil)
        } + scanned.filter { !known.contains($0.id) }

        // 文件夹可以包含扫描目录外的应用。仅移除已不存在的成员，保留名称和顺序。
        folders = folders.map { folder in
            var updated = folder
            updated.apps = folder.apps.uniqueByID().compactMap { app in
                if let current = byPath[app.id] { return current }
                return Self.isUnavailable(app.id, in: unavailable) || FileManager.default.fileExists(atPath: app.id) ? app : nil
            }
            return updated
        }
        FolderInfo.clearIconCache()
        rebuildItems(preferredPage: currentPage)
        saveAllOrder()
        triggerFolderUpdate()
        triggerGridRefresh()
    }

    deinit {
        stopAutoRescan()
    }

    // MARK: - FSEvents wiring
    func startAutoRescan() {
        guard fsEventStream == nil else { return }

        let pathsToWatch: [String] = effectiveApplicationSearchPaths()
        if pathsToWatch.isEmpty { return }

        var context = FSEventStreamContext(
            version: 0,
            info: UnsafeMutableRawPointer(Unmanaged.passUnretained(self).toOpaque()),
            retain: nil,
            release: nil,
            copyDescription: nil
        )

        let callback: FSEventStreamCallback = { (streamRef, clientInfo, numEvents, eventPaths, eventFlags, eventIds) in
            guard let info = clientInfo else { return }
            
            do {
                let appStore = Unmanaged<AppStore>.fromOpaque(info).takeUnretainedValue()

                guard numEvents > 0 else {
                    appStore.handleFSEvents(paths: [], flagsPointer: eventFlags, count: 0)
                    return
                }
                
                // With kFSEventStreamCreateFlagUseCFTypes, eventPaths is a CFArray of CFString
                let cfArray = Unmanaged<CFArray>.fromOpaque(eventPaths).takeUnretainedValue()
                let nsArray = cfArray as NSArray
                guard let pathsArray = nsArray as? [String] else { return }

                appStore.handleFSEvents(paths: pathsArray, flagsPointer: eventFlags, count: numEvents)
            }
        }

        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagUseCFTypes)
        let latency: CFTimeInterval = 0.0

        guard let stream = FSEventStreamCreate(
            kCFAllocatorDefault,
            callback,
            &context,
            pathsToWatch as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            latency,
            flags
        ) else {
            return
        }

        fsEventStream = stream
        FSEventStreamSetDispatchQueue(stream, fsEventsQueue)
        FSEventStreamStart(stream)
    }

    func stopAutoRescan() {
        guard let stream = fsEventStream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        fsEventStream = nil
    }

    func restartAutoRescan() {
        stopAutoRescan()
        startAutoRescan()
    }

    private func handleFSEvents(paths: [String], flagsPointer: UnsafePointer<FSEventStreamEventFlags>?, count: Int) {
        let maxCount = min(paths.count, count)
        var localForceFull = false
        var localChanged: Set<String> = []
        
        for i in 0..<maxCount {
            let rawPath = paths[i]
            let flags = flagsPointer?[i] ?? 0

            let created = (flags & FSEventStreamEventFlags(kFSEventStreamEventFlagItemCreated)) != 0
            let removed = (flags & FSEventStreamEventFlags(kFSEventStreamEventFlagItemRemoved)) != 0
            let renamed = (flags & FSEventStreamEventFlags(kFSEventStreamEventFlagItemRenamed)) != 0
            let modified = (flags & FSEventStreamEventFlags(kFSEventStreamEventFlagItemModified)) != 0
            let isDir = (flags & FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsDir)) != 0

            if isDir && (created || removed || renamed), effectiveApplicationSearchPaths().contains(where: { rawPath.hasPrefix($0) }) {
                localForceFull = true
                break
            }

            guard let appBundlePath = self.canonicalAppBundlePath(for: rawPath) else { continue }
            if created || removed || renamed || modified {
                localChanged.insert(appBundlePath)
            }
        }

        if localForceFull || !localChanged.isEmpty {
            fsEventsStateLock.lock()
            if localForceFull { pendingForceFullScan = true }
            if !localChanged.isEmpty { pendingChangedAppPaths.formUnion(localChanged) }
            fsEventsStateLock.unlock()
        }
        scheduleRescan()
    }

    private func scheduleRescan() {
        // 轻微防抖，避免频繁FSEvents触发造成主线程压力
        rescanWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.performImmediateRefresh() }
        rescanWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: work)
    }

    private func performImmediateRefresh() {
        var shouldFull = false
        var changed: Set<String> = []
        fsEventsStateLock.lock()
        shouldFull = pendingForceFullScan || pendingChangedAppPaths.count > fullRescanThreshold
        if shouldFull {
            pendingForceFullScan = false
            pendingChangedAppPaths.removeAll()
        } else {
            changed = pendingChangedAppPaths
            pendingChangedAppPaths.removeAll()
        }
        fsEventsStateLock.unlock()
        
        if shouldFull {
            scanApplicationsWithOrderPreservation()
            return
        }
        
        if !changed.isEmpty {
            applyIncrementalChanges(for: changed)
        }
    }


    private func applyIncrementalChanges(for changedPaths: Set<String>) {
        guard !changedPaths.isEmpty else { return }
        
        // 将磁盘与图标解析放到后台，主线程仅应用结果，减少卡顿
        let snapshotApps = self.apps
        refreshQueue.async { [weak self] in
            guard let self else { return }
            
            enum PendingChange {
                case insert(AppInfo)
                case update(AppInfo)
                case remove(String) // path
            }
            var changes: [PendingChange] = []
            var pathToIndex: [String: Int] = [:]
            for (idx, app) in snapshotApps.enumerated() { pathToIndex[app.url.path] = idx }
            
            for path in changedPaths {
                let url = URL(fileURLWithPath: path).resolvingSymlinksInPath()
                let exists = FileManager.default.fileExists(atPath: url.path)
                let valid = exists && self.isValidApp(at: url) && !self.isInsideAnotherApp(url)
                if valid {
                    let info = self.appInfo(from: url)
                    if pathToIndex[url.path] != nil {
                        changes.append(.update(info))
                    } else {
                        changes.append(.insert(info))
                    }
                } else {
                    changes.append(.remove(url.path))
                }
            }
            
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                
                // 应用删除
                if changes.contains(where: { if case .remove = $0 { return true } else { return false } }) {
                    var indicesToRemove = Set<Int>()
                    let unavailable = self.unavailableCustomRoots
                    var map: [String: Int] = [:]
                    for (idx, app) in self.apps.enumerated() { map[app.url.path] = idx }
                    for change in changes {
                        if case .remove(let path) = change, let idx = map[path],
                           !Self.isUnavailable(path, in: unavailable) {
                            indicesToRemove.insert(idx)
                        }
                    }
                    for idx in indicesToRemove.sorted(by: >) {
                        let removed = self.apps.remove(at: idx)
                        for fIdx in self.folders.indices { self.folders[fIdx].apps.removeAll { $0 == removed } }
                        if !self.items.isEmpty {
                            for i in 0..<self.items.count {
                                if case let .app(a) = self.items[i], a == removed { self.items[i] = .empty(UUID().uuidString) }
                            }
                        }
                    }
                    self.rebuildItems()
                }
                
                // 应用更新
                let updates: [AppInfo] = changes.compactMap { if case .update(let info) = $0 { return info } else { return nil } }
                if !updates.isEmpty {
                    var map: [String: Int] = [:]
                    for (idx, app) in self.apps.enumerated() { map[app.url.path] = idx }
                    for info in updates {
                        if let idx = map[info.url.path], self.apps.indices.contains(idx) { self.apps[idx] = info }
                        for fIdx in self.folders.indices {
                            for aIdx in self.folders[fIdx].apps.indices where self.folders[fIdx].apps[aIdx].url.path == info.url.path {
                                self.folders[fIdx].apps[aIdx] = info
                            }
                        }
                        for iIdx in self.items.indices {
                            if case .app(let a) = self.items[iIdx], a.url.path == info.url.path { self.items[iIdx] = .app(info) }
                        }
                    }
                    self.rebuildItems()
                }
                
                // 新增应用
                let inserts: [AppInfo] = changes.compactMap { if case .insert(let info) = $0 { return info } else { return nil } }
                if !inserts.isEmpty {
                    // 事件合并期间可能已有另一批扫描加入了同一路径。
                    self.apps = (self.apps + inserts).uniqueByID()
                    self.apps.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
                    self.rebuildItems()
                }
                
                // 刷新与持久化
                self.triggerFolderUpdate()
                self.triggerGridRefresh()
                self.saveAllOrder()
                self.pruneEmptyFolders()
                self.updateCacheAfterChanges()
            }
        }
    }

    private func canonicalAppBundlePath(for rawPath: String) -> String? {
        guard let range = rawPath.range(of: ".app") else { return nil }
        let end = rawPath.index(range.lowerBound, offsetBy: 4)
        let bundlePath = String(rawPath[..<end])
        return bundlePath
    }

    private func isInsideAnotherApp(_ url: URL) -> Bool {
        let appCount = url.pathComponents.filter { $0.hasSuffix(".app") }.count
        return appCount > 1
    }

    private func isValidApp(at url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path) &&
        NSWorkspace.shared.isFilePackage(atPath: url.path)
    }

    private func appInfo(from url: URL) -> AppInfo {
        let name = localizedAppName(for: url)
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        return AppInfo(name: name, icon: icon, url: url)
    }
    
    // MARK: - Search index & filtered items
    private func updateSearchIndex(apps: [AppInfo], folders: [FolderInfo]) {
        var appIndex: [String: String] = [:]
        appIndex.reserveCapacity(apps.count + folders.reduce(0) { $0 + $1.apps.count })
        for app in apps {
            appIndex[app.url.path] = app.searchableNames
        }
        for folder in folders {
            for app in folder.apps {
                if appIndex[app.url.path] == nil {
                    appIndex[app.url.path] = app.searchableNames
                }
            }
        }
        var folderIndex: [String: String] = [:]
        folderIndex.reserveCapacity(folders.count)
        for folder in folders {
            folderIndex[folder.id] = folder.name.lowercased()
        }
        searchIndexLock.lock()
        appNameIndex = appIndex
        folderNameIndex = folderIndex
        searchIndexLock.unlock()
    }
    
    private func rebuildFilteredItems(items: [LaunchpadItem], searchText: String) {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if query.isEmpty {
            applyFilteredItems(items)
            return
        }
        
        searchIndexLock.lock()
        let appIndex = appNameIndex
        let folderIndex = folderNameIndex
        searchIndexLock.unlock()
        
        var result: [LaunchpadItem] = []
        result.reserveCapacity(items.count)
        var searchedApps = Set<String>()
        
        for item in items {
            switch item {
            case .app(let app):
                if !searchedApps.contains(app.id), !isAppHidden(path: app.url.path),
                   let name = appIndex[app.url.path], name.contains(query) {
                    result.append(.app(app))
                    searchedApps.insert(app.url.path)
                }
            case .folder(let folder):
                if let name = folderIndex[folder.id], name.contains(query) {
                    result.append(.folder(folder))
                }
                for app in folder.apps {
                    if searchedApps.contains(app.url.path) { continue }
                    if !isAppHidden(path: app.url.path),
                       let name = appIndex[app.url.path], name.contains(query) {
                        result.append(.app(app))
                        searchedApps.insert(app.url.path)
                    }
                }
            case .empty:
                break
            }
        }
        
        applyFilteredItems(result)
    }

    private func applyFilteredItems(_ newItems: [LaunchpadItem]) {
        if Thread.isMainThread {
            filteredItems = newItems
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.filteredItems = newItems
            }
        }
    }

    private func refreshFilteredItemsImmediately() {
        rebuildFilteredItems(items: items, searchText: searchText)
    }

    private func syncFolderSnapshotsIntoItems() {
        guard !items.isEmpty else { return }
        let folderByID = folders.firstByID
        var didChange = false

        for idx in items.indices {
            if case .folder(let existingFolder) = items[idx] {
                if let updatedFolder = folderByID[existingFolder.id] {
                    if existingFolder.name != updatedFolder.name || existingFolder.apps.map(\.id) != updatedFolder.apps.map(\.id) {
                        items[idx] = .folder(updatedFolder)
                        didChange = true
                    }
                } else {
                    items[idx] = .empty(UUID().uuidString)
                    didChange = true
                }
            }
        }

        if didChange {
            refreshFilteredItemsImmediately()
        }
    }

    func updateFolderSnapshot(_ folder: FolderInfo) {
        if let idx = folders.firstIndex(where: { $0.id == folder.id }) {
            folders[idx] = folder
        } else {
            folders.append(folder)
        }
        syncFolderSnapshotsIntoItems()
        triggerFolderUpdate()
    }

    func reorderAppsInsideFolder(_ reorderedApps: [AppInfo], in folder: FolderInfo) {
        guard let folderIndex = folders.firstIndex(where: { $0.id == folder.id }) else { return }
        var updatedFolder = folders[folderIndex]
        updatedFolder.apps = reorderedApps
        folders[folderIndex] = updatedFolder
        syncFolderSnapshotsIntoItems()
        triggerFolderUpdate()
        refreshFilteredItemsImmediately()
        triggerGridRefresh()
        saveAllOrder()
    }
    
    // MARK: - 文件夹管理
    // 从搜索结果执行“移至文件夹”时，应用可能仍属于原文件夹。
    // 仅在确认目标后移出，不创建临时顶层副本，也不改变目标槽位的索引。
    private func detachFolderMember(_ app: AppInfo, except targetID: String? = nil) {
        guard let source = folders.firstIndex(where: { $0.id != targetID && $0.apps.contains(app) }) else { return }
        folders[source].apps.removeAll { $0.id == app.id }
        if folders[source].apps.isEmpty { folders.remove(at: source) }
        syncFolderSnapshotsIntoItems()
    }

    func createFolder(with apps: [AppInfo], name: String = NSLocalizedString("Untitled", comment: "Untitled")) -> FolderInfo {
        return createFolder(with: apps, name: name, insertAt: nil)
    }

    func createFolder(with apps: [AppInfo], name: String = NSLocalizedString("Untitled", comment: "Untitled"), insertAt insertIndex: Int?) -> FolderInfo {
        for app in apps { detachFolderMember(app) }
        let folder = FolderInfo(name: name, apps: apps.uniqueByID())
        folders.append(folder)

        // 从应用列表中移除已添加到文件夹的应用（顶层 apps）
        for app in apps {
            self.apps.removeAll { $0 == app }
        }

        // 在当前 items 中：将这些 app 的顶层条目替换为空槽，并在目标位置放置文件夹，保持总长度不变
        var newItems = self.items
        // 找出这些 app 的位置
        var indices: [Int] = []
        for (idx, item) in newItems.enumerated() {
            if case let .app(a) = item, apps.contains(a) { indices.append(idx) }
        }
        // 将涉及的 app 槽位先置空
        for idx in indices { newItems[idx] = .empty(UUID().uuidString) }
        // 选择放置文件夹的位置：优先 insertIndex，否则用最小索引；夹紧范围并用替换而非插入
        let baseIndex = indices.min() ?? min(newItems.count - 1, max(0, insertIndex ?? (newItems.count - 1)))
        let desiredIndex = insertIndex ?? baseIndex
        let safeIndex = min(max(0, desiredIndex), max(0, newItems.count - 1))
        if newItems.isEmpty {
            newItems = [.folder(folder)]
        } else {
            newItems[safeIndex] = .folder(folder)
        }
        
        // 动画事务：更新 items、压缩页面、触发刷新
        withAnimation(LNAnimations.easeInOut) {
            self.items = newItems
            // 单页内自动补位：将该页内的空槽移到页尾
            self.compactItemsWithinPages()
            // 触发网格视图刷新，确保界面立即更新
            self.triggerGridRefresh()
        }

        // 触发文件夹更新，通知所有相关视图刷新图标
        DispatchQueue.main.async { [weak self] in
            self?.triggerFolderUpdate()
        }
        refreshFilteredItemsImmediately()
        
        // 刷新缓存，确保搜索时能找到新创建文件夹内的应用
        refreshCacheAfterFolderOperation()

        saveAllOrder()
        return folder
    }
    
    func addAppToFolder(_ app: AppInfo, folder: FolderInfo) {
        guard folders.contains(folder) else { return }
        detachFolderMember(app, except: folder.id)
        guard let folderIndex = folders.firstIndex(of: folder) else { return }
        
        // 创建新的FolderInfo实例，确保SwiftUI能够检测到变化
        var updatedFolder = folders[folderIndex]
        if !updatedFolder.apps.contains(app) {
            updatedFolder.apps.append(app)
        }
        folders[folderIndex] = updatedFolder
        
        // 从应用列表中移除所有重复项
        apps.removeAll { $0 == app }
        
        // 顶层将该 app 槽位置为 empty（保持页独立）
        // 替换 items 中所有与该 app 匹配的条目为 empty，避免残留重复
        var newItems = items
        for i in newItems.indices {
            if case .app(let a) = newItems[i], a == app {
                newItems[i] = .empty(UUID().uuidString)
            }
        }
        
        // 同步更新 items 中的该文件夹条目，便于搜索立即可见
        for idx in newItems.indices {
            if case .folder(let f) = newItems[idx], f.id == updatedFolder.id {
                newItems[idx] = .folder(updatedFolder)
            }
        }
        
        // 动画事务：更新 items、压缩页面、触发刷新
        withAnimation(LNAnimations.easeInOut) {
            items = newItems
            // 单页内自动补位，确保页面结构合理
            compactItemsWithinPages()
            // 触发网格视图刷新，确保界面立即更新
            triggerGridRefresh()
        }
        
        // 立即触发文件夹更新，通知所有相关视图刷新图标和名称
        triggerFolderUpdate()
        refreshFilteredItemsImmediately()
        
        // 刷新缓存，确保搜索时能找到新添加的应用
        refreshCacheAfterFolderOperation()
        removeEmptyPages()
        saveAllOrder()
    }
    
    func removeAppFromFolder(_ app: AppInfo, folder: FolderInfo) {
        guard let folderIndex = folders.firstIndex(of: folder) else { return }
        
        // 创建新的FolderInfo实例，确保SwiftUI能够检测到变化
        var updatedFolder = folders[folderIndex]
        updatedFolder.apps.removeAll { $0 == app }
        
        // 如果文件夹空了，删除文件夹
        if updatedFolder.apps.isEmpty {
            folders.remove(at: folderIndex)
        } else {
            // 更新文件夹
            folders[folderIndex] = updatedFolder
        }
        
        // 同步更新 items 中的该文件夹条目，避免界面继续引用旧的文件夹内容
        for idx in items.indices {
            if case .folder(let f) = items[idx], f.id == folder.id {
                if updatedFolder.apps.isEmpty {
                    // 文件夹已空并被删除，则将该位置标记为空槽，等待后续补位
                    items[idx] = .empty(UUID().uuidString)
                } else {
                    items[idx] = .folder(updatedFolder)
                }
            }
        }
        
        // Detect if we're in the middle of a drag handoff out of the folder
        let currentEventType = NSApp?.currentEvent?.type
        let isDraggingNow = (currentEventType == .leftMouseDragged)
        let isHandoffDrag = isDraggingNow || handoffDraggingApp != nil || handoffDragScreenLocation != nil
        
        // 将应用重新添加到应用列表前，先移除所有潜在重复项
        apps.removeAll { $0 == app }
        apps.append(app)
        apps.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

        // 无论是否正在 handoff，都先清掉顶层里已有的同 app 残留，避免重复 id 破坏后续拖拽 diffing
        for idx in items.indices {
            if case .app(let existingApp) = items[idx], existingApp == app {
                items[idx] = .empty(UUID().uuidString)
            }
        }
        
        if isHandoffDrag {
            // 处于接力拖拽：将应用临时放回到网格中的一个空槽位，保证可见性
            handoffDraggingApp = app
            if let emptyIndex = items.firstIndex(where: { if case .empty = $0 { return true } else { return false } }) {
                items[emptyIndex] = .app(app)
            } else {
                // 没有空槽位时，追加到末尾一页
                items.append(.app(app))
            }
            // 不进行页面压缩，避免拖拽中槽位跳动
        } else {
            // 非拖拽场景：保持原有回填逻辑（动画包裹）
            withAnimation(LNAnimations.easeInOut) {
                if let emptyIndex = items.firstIndex(where: { if case .empty = $0 { return true } else { return false } }) {
                    items[emptyIndex] = .app(app)
                } else {
                    items.append(.app(app))
                }
                // 直接进行页面内压缩，保持页面完整性
                compactItemsWithinPages()
                triggerGridRefresh()
            }
        }
        
        // 立即触发文件夹更新，通知所有相关视图刷新图标和名称
        triggerFolderUpdate()
        refreshFilteredItemsImmediately()
        
        // 刷新缓存，确保搜索时能找到从文件夹移除的应用（在重建之后刷新）
        refreshCacheAfterFolderOperation()
        
        saveAllOrder()
    }
    
    func renameFolder(_ folder: FolderInfo, newName: String) {
        guard let index = folders.firstIndex(of: folder) else { return }
        
        
        // 创建新的FolderInfo实例，确保SwiftUI能够检测到变化
        var updatedFolder = folders[index]
        updatedFolder.name = newName
        folders[index] = updatedFolder
        
        // 同步更新 items 中的该文件夹条目，避免主网格继续显示旧名称
        for idx in items.indices {
            if case .folder(let f) = items[idx], f.id == updatedFolder.id {
                items[idx] = .folder(updatedFolder)
            }
        }
        
        // End any ongoing name editing once rename completes
        isFolderNameEditing = false
        
        // 立即触发文件夹更新，通知所有相关视图刷新
        triggerFolderUpdate()
        refreshFilteredItemsImmediately()
        
        // 触发网格视图刷新，确保界面立即更新
        triggerGridRefresh()
        
        // 刷新缓存，确保搜索功能正常工作
        refreshCacheAfterFolderOperation()
        
        rebuildItems()
        saveAllOrder()
    }
    
    // 一键重置布局：完全重新扫描应用，删除所有文件夹、排序和empty填充
    func resetLayout() {
        guard let modelContext, hasAppliedOrderFromStore else { return }
        do {
            try writeLayout([], to: modelContext)
            needsSaveRetry = false
            layoutError = nil
        } catch {
            reportLayoutError(NSLocalizedString("LayoutSaveFailed", value: "Cannot save the layout. Check disk space and permissions.", comment: ""), error)
            return
        }

        // 关闭打开的文件夹
        scanGeneration += 1
        openFolder = nil
        
        // 清空所有文件夹和排序数据
        folders.removeAll()
        
        // 清除缓存
        cacheManager.clearAllCaches()
        
        // 重置扫描标记，强制重新扫描
        hasPerformedInitialScan = false
        
        // 清空当前项目列表
        items.removeAll()
        
        // 重新扫描应用，不加载持久化数据
        scanApplications(loadPersistedOrder: false)
        
        // 重置到第一页
        currentPage = 0
        
        // 触发文件夹更新，通知所有相关视图刷新
        triggerFolderUpdate()
        
        // 触发网格视图刷新，确保界面立即更新
        triggerGridRefresh()
        
        // 扫描完成后刷新缓存
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            self?.refreshCacheAfterFolderOperation()
        }
    }
    
    func compactItemsWithinPages() {
        items = GridLayout.compacted(items)
        refreshFilteredItemsImmediately()
    }

    /// 预览快照不写回。落地时按 ID 在最新布局内移动，避免覆盖拖动期间的扫描或文件夹更新。
    @discardableResult
    func moveItem(_ item: LaunchpadItem, to target: Int) -> Int? {
        // 拖动中可以经过多张临时空页，落地时只需保留实际用到的那一页。
        let base = target >= items.count ? GridLayout.appendingPage(to: items) : items
        guard let moved = GridLayout.moving(item, to: min(target, base.count - 1), in: base) else { return nil }
        items = moved
        removeEmptyPages()
        let destination = items.firstIndex(of: item)
        if let destination { currentPage = destination / itemsPerPage }
        refreshFilteredItemsImmediately()
        triggerGridRefresh()
        saveAllOrder()
        return destination
    }

    func rebuildItems(preferredPage: Int? = nil) {
        items = GridLayout.rebuilding(items, apps: apps, folders: folders,
                                      hiddenPaths: hiddenAppPaths, preferredPage: preferredPage)
        refreshFilteredItemsImmediately()
    }

    // MARK: - 持久化：每页独立排序（新）+ 兼容旧版
    private struct LayoutSnapshot {
        let items: [LaunchpadItem]
        let folders: [FolderInfo]
    }

    private enum LayoutFailure: LocalizedError {
        case invalid

        var errorDescription: String? {
            NSLocalizedString("LayoutInvalid", value: "The layout is empty, damaged or incompatible.", comment: "")
        }
    }

    private func reportLayoutError(_ operation: String, _ error: Error) {
        let detail = error is LayoutFailure ? error.localizedDescription : InterfaceText.errorDetail(error)
        let message = operation + "\n" + detail
        if layoutError != message { layoutError = message }
    }

    @discardableResult
    func loadAllOrder() -> Bool {
        guard let modelContext else { return false }
        // An unsuccessful save leaves the latest arrangement in memory. Never replace it
        // with an older disk snapshot when the window is shown again.
        guard !needsSaveRetry || saveAllOrder() else { return false }
        do {
            let snapshot = try readLayout(from: modelContext)
            hasAppliedOrderFromStore = true
            if let snapshot { applyLoadedOrder(snapshot) }
            if layoutError != nil { layoutError = nil }
            return true
        } catch {
            // A read error is different from a successful fetch of a brand-new empty store.
            // The scan, window-hide and debounce paths all pass through saveAllOrder.
            hasAppliedOrderFromStore = false
            reportLayoutError(NSLocalizedString("LayoutReadFailed", value: "Cannot read the layout. Saving is paused.", comment: ""), error)
            return false
        }
    }

    /// Materialize values only. A backup's SwiftData objects never enter the live context.
    private func readLayout(from context: ModelContext, importing: Bool = false) throws -> LayoutSnapshot? {
        let pages = try context.fetch(FetchDescriptor<PageEntryData>(
            sortBy: [SortDescriptor(\.pageIndex), SortDescriptor(\.position)]
        ))
        let knownApps = (apps + folders.flatMap(\.apps)).firstByID
        let unavailable = importing ? Set<String>() : unavailableCustomRoots
        var slots: [LaunchpadItem] = []
        var loadedFolders: [FolderInfo] = []
        var folderIDs = Set<String>()

        func resolve(_ path: String) -> AppInfo? {
            guard !isAppHidden(path: path) else { return nil }
            if let known = knownApps[path] { return known }
            let url = URL(fileURLWithPath: path)
            guard Self.isUnavailable(url.path, in: unavailable) || FileManager.default.fileExists(atPath: url.path) else { return nil }
            return appInfo(from: url)
        }

        func append(kind: String, slot: String, path: String?, folderID: String?, name: String?,
                    members: [String], created: Date) throws {
            switch kind {
            case "app":
                guard let path, path.hasPrefix("/") else { throw LayoutFailure.invalid }
                slots.append(resolve(path).map(LaunchpadItem.app) ?? .empty(slot))
            case "folder":
                guard let folderID, !folderID.isEmpty, members.allSatisfy({ $0.hasPrefix("/") }) else {
                    throw LayoutFailure.invalid
                }
                guard folderIDs.insert(folderID).inserted else {
                    slots.append(.empty(slot))
                    return
                }
                let folder = FolderInfo(id: folderID, name: name ?? NSLocalizedString("Untitled", comment: "Untitled"),
                                        apps: members.compactMap(resolve).uniqueByID(), createdAt: created)
                loadedFolders.append(folder)
                slots.append(.folder(folder))
            case "empty":
                slots.append(.empty(slot))
            default:
                throw LayoutFailure.invalid
            }
        }

        if pages.isEmpty {
            // Only an empty page table may fall back to the legacy global order.
            let legacy = try context.fetch(FetchDescriptor<TopItemData>(sortBy: [SortDescriptor(\.orderIndex)]))
            guard !legacy.isEmpty else { return nil }
            for row in legacy {
                try append(kind: row.kind, slot: row.id, path: row.appPath, folderID: row.id,
                           name: row.folderName, members: row.appPaths, created: row.createdAt)
            }
            if !importing {
                let placed = Set(loadedFolders.flatMap(\.apps) + slots.compactMap(\.appInfoIfApp))
                slots += apps.filter { !placed.contains($0) && !isAppHidden(path: $0.id) }.map(LaunchpadItem.app)
            }
        } else {
            for (index, row) in pages.enumerated() {
                guard row.pageIndex == index / itemsPerPage, row.position == index % itemsPerPage else {
                    throw LayoutFailure.invalid
                }
                try append(kind: row.kind, slot: row.slotId, path: row.appPath, folderID: row.folderId,
                           name: row.folderName, members: row.appPaths, created: row.createdAt)
            }
        }
        return LayoutSnapshot(items: GridLayout.compacted(GridLayout.uniqueSlots(slots)), folders: loadedFolders)
    }

    private func applyLoadedOrder(_ snapshot: LayoutSnapshot) {
        folders = snapshot.folders
        items = snapshot.items
        if apps.isEmpty { apps = snapshot.items.compactMap(\.appInfoIfApp) }
        refreshFilteredItemsImmediately()
    }

    /// Import into the open store in one save. The visible layout changes only after
    /// success, leaving both the original backup and the current store intact on error.
    @discardableResult
    func importLayout(from source: ModelContext) -> Bool {
        guard let modelContext, hasAppliedOrderFromStore else { return false }
        do {
            guard source !== modelContext, let snapshot = try readLayout(from: source, importing: true),
                  snapshot.items.contains(where: { $0.appInfoIfApp != nil }) ||
                  snapshot.folders.contains(where: { !$0.apps.isEmpty }) else { throw LayoutFailure.invalid }
            let inventory = (apps + folders.flatMap(\.apps) + snapshot.items.compactMap(\.appInfoIfApp)).uniqueByID()
            let imported = GridLayout.rebuilding(snapshot.items, apps: inventory, folders: snapshot.folders,
                                                  hiddenPaths: hiddenAppPaths)
            try writeLayout(imported, to: modelContext)
            needsSaveRetry = false
            layoutError = nil
            apps = inventory
            openFolder = nil
            searchText = ""
            currentPage = 0
            applyLoadedOrder(LayoutSnapshot(items: imported, folders: snapshot.folders))
            triggerFolderUpdate()
            triggerGridRefresh()
            return true
        } catch {
            reportLayoutError(NSLocalizedString("LayoutImportFailed", value: "Import failed. The current layout is unchanged.", comment: ""), error)
            return false
        }
    }

    @discardableResult
    func saveAllOrder() -> Bool {
        guard let modelContext, hasAppliedOrderFromStore else { return false }
        guard !items.isEmpty else { return !needsSaveRetry }
        do {
            let folderByID = folders.firstByID
            let slots = items.map { item -> LaunchpadItem in
                if case .folder(let folder) = item, let current = folderByID[folder.id] {
                    return .folder(current)
                }
                return item
            }
            try writeLayout(slots, to: modelContext)
            needsSaveRetry = false
            if layoutError != nil { layoutError = nil }
            return true
        } catch {
            needsSaveRetry = true
            reportLayoutError(NSLocalizedString("LayoutSaveFailed", value: "Cannot save the layout. Check disk space and permissions.", comment: ""), error)
            return false
        }
    }

    private func writeLayout(_ slots: [LaunchpadItem], to context: ModelContext) throws {
        do {
            let existing = try context.fetch(FetchDescriptor<PageEntryData>())
            var bySlot = Dictionary(existing.map { ($0.slotId, $0) }, uniquingKeysWith: { first, _ in first })
            // Reuse slot keys. Migrate the legacy rows in the same atomic save as the new layout.
            for (index, item) in GridLayout.uniqueSlots(slots).enumerated() {
                let pageIndex = index / itemsPerPage
                let position = index % itemsPerPage
                let slotID = "page-\(pageIndex)-pos-\(position)"
                let row: PageEntryData
                if let existingRow = bySlot.removeValue(forKey: slotID) {
                    row = existingRow
                } else {
                    row = PageEntryData(slotId: slotID, pageIndex: pageIndex, position: position, kind: "empty")
                    context.insert(row)
                }
                row.update(item, pageIndex: pageIndex, position: position)
            }
            for row in bySlot.values { context.delete(row) }
            for row in try context.fetch(FetchDescriptor<TopItemData>()) { context.delete(row) }
            if context.hasChanges { try context.save() }
        } catch {
            context.rollback()
            throw error
        }
    }

    // 触发文件夹更新，通知所有相关视图刷新图标
    // 使用 DispatchWorkItem 去抖，合并短时间内多次调用为一次更新
    func triggerFolderUpdate() {
        folderUpdateWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.folderUpdateTrigger = UUID()
        }
        folderUpdateWorkItem = work
        DispatchQueue.main.async(execute: work)
    }
    
    // 触发网格视图刷新，用于拖拽操作后的界面更新
    // 使用 DispatchWorkItem 去抖，合并短时间内多次调用为一次更新
    func triggerGridRefresh() {
        gridRefreshWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.gridRefreshTrigger = UUID()
        }
        gridRefreshWorkItem = work
        DispatchQueue.main.async(execute: work)
    }
    
    // MARK: - 自动删除空白页面
    /// 自动删除空白页面：删除全部都是empty填充的页面
    func removeEmptyPages() {
        guard !items.isEmpty else { return }
        let itemsPerPage = self.itemsPerPage
        
        var newItems: [LaunchpadItem] = []
        var index = 0
        
        while index < items.count {
            let end = min(index + itemsPerPage, items.count)
            let pageSlice = Array(items[index..<end])
            
            // 检查当前页是否全部都是empty
            let isEmptyPage = pageSlice.allSatisfy { item in
                if case .empty = item { return true } else { return false }
            }
            
            // 如果不是空白页面，保留该页内容
            if !isEmptyPage {
                newItems.append(contentsOf: pageSlice)
            }
            // 如果是空白页面，跳过不添加
            
            index = end
        }
        
        // 只有在实际删除了空白页面时才更新items
        if newItems.count != items.count {
            items = newItems
            refreshFilteredItemsImmediately()
            
            // 删除空白页面后，确保当前页索引在有效范围内
            let maxPageIndex = max(0, (items.count - 1) / itemsPerPage)
            if currentPage > maxPageIndex {
                currentPage = maxPageIndex
            }
            
            // 触发网格视图刷新
            triggerGridRefresh()
        }
    }
    
    /// 清理空文件夹：移除没有任何应用的文件夹，并同步更新 items
    func pruneEmptyFolders() {
        // 在拖拽接力过程中避免改动布局，防止外部网格位置异常
        let currentEventType = NSApp?.currentEvent?.type
        let isDraggingNow = (currentEventType == .leftMouseDragged)
        let isHandoffDrag = isDraggingNow || handoffDraggingApp != nil || handoffDragScreenLocation != nil
        if isHandoffDrag { return }

        // 收集空文件夹ID
        let emptyFolderIds: Set<String> = Set(folders.filter { $0.apps.isEmpty }.map { $0.id })
        guard !emptyFolderIds.isEmpty else { return }

        // 从文件夹列表中移除空文件夹
        folders.removeAll { emptyFolderIds.contains($0.id) }

        // 将 items 中引用这些空文件夹的位置替换为 empty 槽位
        if !items.isEmpty {
            for idx in items.indices {
                if case .folder(let f) = items[idx], emptyFolderIds.contains(f.id) {
                    items[idx] = .empty(UUID().uuidString)
                }
            }
        }

        // 页面内压缩，将 empty 槽位移动到每页末尾
        compactItemsWithinPages()

        // 触发界面刷新并保存
        triggerFolderUpdate()
        triggerGridRefresh()
        saveAllOrder()
    }
    
    // MARK: - 导出应用排序功能
    /// 导出应用排序为JSON格式
    func exportAppOrderAsJSON() -> String? {
        let exportData = buildExportData()
        
        do {
            let jsonData = try JSONSerialization.data(withJSONObject: exportData, options: [.prettyPrinted, .sortedKeys])
            return String(data: jsonData, encoding: .utf8)
        } catch {
            return nil
        }
    }
    
    /// 构建导出数据
    private func buildExportData() -> [String: Any] {
        var pages: [[String: Any]] = []
        let itemsPerPage = self.itemsPerPage
        
        for (index, item) in items.enumerated() {
            let pageIndex = index / itemsPerPage
            let position = index % itemsPerPage
            
            var itemData: [String: Any] = [
                "pageIndex": pageIndex,
                "position": position,
                "kind": itemKind(for: item),
                "name": item.name,
                "path": itemPath(for: item),
                "folderApps": []
            ]
            
            // 如果是文件夹，添加文件夹内的应用信息
            if case let .folder(folder) = item {
                itemData["folderApps"] = folder.apps.map { $0.name }
                itemData["folderAppPaths"] = folder.apps.map { $0.url.path }
            }
            
            pages.append(itemData)
        }
        
        return [
            "exportDate": ISO8601DateFormatter().string(from: Date()),
            "totalPages": (items.count + itemsPerPage - 1) / itemsPerPage,
            "totalItems": items.count,
            "fullscreenMode": isFullscreenMode,
            "pages": pages
        ]
    }
    
    /// 获取项目类型描述
    private func itemKind(for item: LaunchpadItem) -> String {
        switch item {
        case .app:
            return "应用"
        case .folder:
            return "文件夹"
        case .empty:
            return "空槽位"
        }
    }
    
    /// 获取项目路径
    private func itemPath(for item: LaunchpadItem) -> String {
        switch item {
        case let .app(app):
            return app.url.path
        case let .folder(folder):
            return "文件夹: \(folder.name)"
        case .empty:
            return "空槽位"
        }
    }
    
    /// 使用系统文件保存对话框保存导出文件
    func saveExportFileWithDialog(content: String, filename: String, fileExtension: String, fileType: String) -> Bool {
        let savePanel = NSSavePanel()
        savePanel.title = "保存导出文件"
        savePanel.nameFieldStringValue = filename
        savePanel.allowedContentTypes = [UTType(filenameExtension: fileExtension) ?? .plainText]
        savePanel.canCreateDirectories = true
        savePanel.isExtensionHidden = false
        
        // 设置默认保存位置为桌面
        if let desktopURL = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first {
            savePanel.directoryURL = desktopURL
        }
        
        let response = savePanel.runModal()
        if response == .OK, let url = savePanel.url {
            do {
                try content.write(to: url, atomically: true, encoding: .utf8)
                return true
            } catch {
                return false
            }
        }
        return false
    }
    
    // MARK: - 缓存管理
    
    /// 扫描完成后生成缓存
    private func generateCacheAfterScan() {
        
        // 检查缓存是否有效
        if !cacheManager.isCacheValid {
            // 生成新的缓存
            cacheManager.generateCache(from: apps, items: items)
        } else {
            // 缓存有效，但可以预加载图标
            let appPaths = apps.map { $0.url.path }
            cacheManager.preloadIcons(for: appPaths)
        }
    }
    
    /// 手动刷新（模拟全新启动的完整流程）
    func refresh() {
        // 清除缓存，确保图标与搜索索引重新生成
        cacheManager.clearAllCaches()
        FolderInfo.clearIconCache()

        // 重置界面与状态，使之接近"首次启动"
        openFolder = nil
        currentPage = 0
        if !searchText.isEmpty { searchText = "" }

        // 不要重置 hasAppliedOrderFromStore，保持布局数据
        hasPerformedInitialScan = true

        // 执行与首次启动相同的扫描路径（保持现有顺序，新增在末尾）
        scanApplicationsWithOrderPreservation()

        // 强制界面刷新
        triggerFolderUpdate()
        triggerGridRefresh()
        pruneEmptyFolders()
        removeEmptyPages()
    }
    
    /// 清除缓存
    func clearCache() {
        cacheManager.clearAllCaches()
    }
    
    /// 增量更新后更新缓存
    private func updateCacheAfterChanges() {
        // 检查缓存是否需要更新
        if !cacheManager.isCacheValid {
            // 缓存无效，重新生成
            cacheManager.generateCache(from: apps, items: items)
        } else {
            // 缓存有效，只更新变化的部分
            let changedAppPaths = apps.map { $0.url.path }
            cacheManager.preloadIcons(for: changedAppPaths)
        }
    }
    
    /// 文件夹操作后刷新缓存，确保搜索功能正常工作
    private func refreshCacheAfterFolderOperation() {
        // 直接刷新缓存，确保包含所有应用（包括文件夹内的应用）
        cacheManager.refreshCache(from: apps, items: items)
        
        // 清空搜索文本，确保搜索状态重置
        // 这样可以避免搜索时显示过时的结果
        if !searchText.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                self?.searchText = ""
            }
        }
    }
    
    // MARK: - 导入应用排序功能
    /// 从JSON数据导入应用排序
    func importAppOrderFromJSON(_ jsonData: Data) -> Bool {
        do {
            let importData = try JSONSerialization.jsonObject(with: jsonData, options: [])
            return processImportedData(importData)
        } catch {
            return false
        }
    }
    
    /// 处理导入的数据并重建应用布局
    private func processImportedData(_ importData: Any) -> Bool {
        guard let data = importData as? [String: Any],
              let pagesData = data["pages"] as? [[String: Any]] else {
            return false
        }
        
        // 构建应用路径到应用对象的映射
        let appPathMap = apps.firstByID
        
        // 重建items数组
        var newItems: [LaunchpadItem] = []
        var importedFolders: [FolderInfo] = []
        
        // 处理每一页的数据
        for pageData in pagesData {
            guard let kind = pageData["kind"] as? String,
                  let name = pageData["name"] as? String else { continue }
            
            switch kind {
            case "应用":
                if let path = pageData["path"] as? String, !isAppHidden(path: path),
                   let app = appPathMap[path] {
                    newItems.append(.app(app))
                } else {
                    // 应用缺失，添加空槽位
                    newItems.append(.empty(UUID().uuidString))
                }
                
            case "文件夹":
                if let folderApps = pageData["folderApps"] as? [String],
                   let folderAppPaths = pageData["folderAppPaths"] as? [String] {
                    // 重建文件夹 - 优先使用应用路径来匹配，确保准确性
                    let folderAppsList: [AppInfo] = folderAppPaths.compactMap { appPath -> AppInfo? in
                        if isAppHidden(path: appPath) { return nil }
                        // 通过应用路径匹配，这是最准确的方式
                        if let app = apps.first(where: { $0.url.path == appPath }) {
                            return app
                        }
                        // 如果路径匹配失败，尝试通过名称匹配（备用方案）
                        if let appName = folderApps.first,
                           let app = apps.first(where: { $0.name == appName }) {
                            return app
                        }
                        return nil
                    }.uniqueByID()

                    if !folderAppsList.isEmpty {
                        // 尝试从现有文件夹中查找匹配的，保持ID一致
                        let existingFolder = self.folders.first { existingFolder in
                            existingFolder.name == name &&
                            existingFolder.apps.count == folderAppsList.count &&
                            existingFolder.apps.allSatisfy { app in
                                folderAppsList.contains { $0.id == app.id }
                            }
                        }
                        
                        if let existing = existingFolder {
                            // 使用现有文件夹，保持ID一致
                            importedFolders.append(existing)
                            newItems.append(.folder(existing))
                        } else {
                            // 创建新文件夹
                            let folder = FolderInfo(name: name, apps: folderAppsList)
                            importedFolders.append(folder)
                            newItems.append(.folder(folder))
                        }
                    } else {
                        // 文件夹为空，添加空槽位
                        newItems.append(.empty(UUID().uuidString))
                    }
                } else if let folderApps = pageData["folderApps"] as? [String] {
                    // 兼容旧版本：只有应用名称，没有路径信息
                    let folderAppsList = folderApps.compactMap { appName in
                        apps.first { $0.name == appName }
                    }.uniqueByID()

                    if !folderAppsList.isEmpty {
                        // 尝试从现有文件夹中查找匹配的，保持ID一致
                        let existingFolder = self.folders.first { existingFolder in
                            existingFolder.name == name &&
                            existingFolder.apps.count == folderAppsList.count &&
                            existingFolder.apps.allSatisfy { app in
                                folderAppsList.contains { $0.id == app.id }
                            }
                        }
                        
                        if let existing = existingFolder {
                            // 使用现有文件夹，保持ID一致
                            importedFolders.append(existing)
                            newItems.append(.folder(existing))
                        } else {
                            // 创建新文件夹
                            let folder = FolderInfo(name: name, apps: folderAppsList)
                            importedFolders.append(folder)
                            newItems.append(.folder(folder))
                        }
                    } else {
                        // 文件夹为空，添加空槽位
                        newItems.append(.empty(UUID().uuidString))
                    }
                } else {
                    // 文件夹数据无效，添加空槽位
                    newItems.append(.empty(UUID().uuidString))
                }
                
            case "空槽位":
                newItems.append(.empty(UUID().uuidString))
                
            default:
                // 未知类型，添加空槽位
                newItems.append(.empty(UUID().uuidString))
            }
        }
        
        // 处理多出来的应用（放到最后一页）
        let usedApps = Set(newItems.compactMap { item in
            if case let .app(app) = item { return app }
            return nil
        })
        
        let usedAppsInFolders = Set(importedFolders.flatMap { $0.apps })
        let allUsedApps = usedApps.union(usedAppsInFolders)
        
        let unusedApps = apps.filter { !allUsedApps.contains($0) && !isAppHidden(path: $0.url.path) }
        
        if !unusedApps.isEmpty {
            // 计算需要添加的空槽位数量
            let itemsPerPage = self.itemsPerPage
            let currentPages = (newItems.count + itemsPerPage - 1) / itemsPerPage
            let lastPageStart = currentPages * itemsPerPage
            let lastPageEnd = lastPageStart + itemsPerPage
            
            // 确保最后一页有足够的空间
            while newItems.count < lastPageEnd {
                newItems.append(.empty(UUID().uuidString))
            }
            
            // 将未使用的应用添加到最后一页
            for (index, app) in unusedApps.enumerated() {
                let insertIndex = lastPageStart + index
                if insertIndex < newItems.count {
                    newItems[insertIndex] = .app(app)
                } else {
                    newItems.append(.app(app))
                }
            }
            
            // 确保最后一页也是完整的
            let finalPageCount = newItems.count
            let finalPages = (finalPageCount + itemsPerPage - 1) / itemsPerPage
            let finalLastPageStart = (finalPages - 1) * itemsPerPage
            let finalLastPageEnd = finalLastPageStart + itemsPerPage
            
            // 如果最后一页不完整，添加空槽位
            while newItems.count < finalLastPageEnd {
                newItems.append(.empty(UUID().uuidString))
            }
        }
        
        // 验证导入的数据结构
        
        // 更新应用状态
        DispatchQueue.main.async {
            
            // 设置新的数据
            self.folders = importedFolders.uniqueByID()
            self.items = GridLayout.uniqueSlots(newItems)
            self.refreshFilteredItemsImmediately()
            
            
            // 强制触发界面更新
            self.triggerFolderUpdate()
            self.triggerGridRefresh()
            
            // 保存新的布局
            self.saveAllOrder()
            
            
            // 暂时不调用页面补齐，保持导入的原始顺序
            // 如果需要补齐，可以在用户手动操作后触发
        }
        
        return true
    }
    
    /// 验证导入数据的完整性
    func validateImportData(_ jsonData: Data) -> (isValid: Bool, message: String) {
        do {
            let importData = try JSONSerialization.jsonObject(with: jsonData, options: [])
            guard let data = importData as? [String: Any] else {
                return (false, "数据格式无效")
            }
            
            guard let pagesData = data["pages"] as? [[String: Any]] else {
                return (false, "缺少页面数据")
            }
            
            let totalPages = data["totalPages"] as? Int ?? 0
            let totalItems = data["totalItems"] as? Int ?? 0
            
            if pagesData.isEmpty {
                return (false, "没有找到应用数据")
            }
            
            return (true, "数据验证通过，共\(totalPages)页，\(totalItems)个项目")
        } catch {
            return (false, "JSON解析失败: \(error.localizedDescription)")
        }
    }
}
