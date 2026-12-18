import SwiftUI
import AppKit
import Combine

// MARK: - LaunchpadItem extension
extension LaunchpadItem {
    var isFolder: Bool {
        if case .folder = self { return true }
        return false
    }
}

// MARK: - 简化的翻页管理器
private final class PageFlipManager: ObservableObject {
    @Published var isCooldown: Bool = false
    private var lastFlipTime: Date?
    var autoFlipInterval: TimeInterval = 0.8
    
    func canFlip() -> Bool {
        guard !isCooldown else { return false }
        guard let lastTime = lastFlipTime else { return true }
        return Date().timeIntervalSince(lastTime) >= autoFlipInterval
    }
    
    func recordFlip() {
        lastFlipTime = Date()
        isCooldown = true
        DispatchQueue.main.asyncAfter(deadline: .now() + autoFlipInterval) {
            self.isCooldown = false
        }
    }

    func reset() {
        lastFlipTime = nil
        isCooldown = false
    }
}

private final class ScrollInteractionCoordinator: ObservableObject {
    @Published private(set) var renderedOffset: CGFloat = 0

    var accumulatedScrollX: CGFloat = 0

    private var pendingOffset: CGFloat = 0
    private var isInteractive = false
    private var hasPendingUpdate = false

    private let publishEpsilon: CGFloat = 0.1

    func beginInteractiveGesture() {
        accumulatedScrollX = 0
        isInteractive = true
        pendingOffset = 0
        hasPendingUpdate = false
        publishImmediately(0)
    }

    func updateInteractiveOffset(_ offset: CGFloat) {
        pendingOffset = offset
        coalescedPublish()
    }

    func finishInteractiveGesture() {
        accumulatedScrollX = 0
        isInteractive = false
        hasPendingUpdate = false
    }

    func publishImmediately(_ offset: CGFloat) {
        pendingOffset = offset
        if abs(renderedOffset - offset) > publishEpsilon {
            renderedOffset = offset
        } else if renderedOffset != offset {
            renderedOffset = offset
        }
    }

    private func coalescedPublish() {
        guard !hasPendingUpdate else { return }
        hasPendingUpdate = true
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isInteractive else { return }
            self.hasPendingUpdate = false
            if abs(self.renderedOffset - self.pendingOffset) > self.publishEpsilon {
                self.renderedOffset = self.pendingOffset
            } else if self.renderedOffset != self.pendingOffset {
                self.renderedOffset = self.pendingOffset
            }
        }
    }
}

struct LaunchpadView: View {
    @ObservedObject var appStore: AppStore
    @State private var keyMonitor: Any?
    @State private var windowObserver: NSObjectProtocol?
    @State private var focusObserver: NSObjectProtocol?
    @State private var windowHiddenObserver: NSObjectProtocol?
    @State private var draggingItem: LaunchpadItem?
    @State private var dragPreviewPosition: CGPoint = .zero
    @State private var dropTravel: CGSize = .zero
    @State private var dragPreviewScale: CGFloat = 1.2
    @State private var folderLanding: FolderLanding?
    @State private var isSettlingDrop: Bool = false
    @State private var dropPreview: (index: Int, slots: [LaunchpadItem])?
    @StateObject private var pageFlipManager = PageFlipManager()
    @State private var dragHover: GridDragHover = .none
    @State private var selectedIndex: Int? = nil
    @State private var isKeyboardNavigationActive: Bool = false
    @FocusState private var isSearchFieldFocused: Bool
    @Namespace private var reorderNamespace
    @State private var handoffEventMonitor: Any? = nil
    @State private var dragEventMonitor: Any? = nil
    @State private var dragMouseDownItem: LaunchpadItem? = nil
    @State private var dragMouseDownLocation: CGPoint = .zero
    @State private var globalMouseUpMonitor: Any? = nil
    @State private var gridOriginInWindow: CGPoint = .zero
    @State private var currentContainerSize: CGSize = .zero
    @State private var currentColumnWidth: CGFloat = 0
    @State private var currentAppHeight: CGFloat = 0
    @State private var currentIconSize: CGFloat = 0
    
    @State private var dragSourceItems: [LaunchpadItem]? = nil
    @State private var flagsMonitor: Any? = nil
    
    @State private var isHandoffDragging: Bool = false
    @State private var isUserSwiping: Bool = false
    @State private var isSwipeSettling: Bool = false
    @State private var wheelAccumulatedSinceFlip: CGFloat = 0
    @State private var wheelLastDirection: Int = 0
    @State private var wheelLastFlipAt: Date? = nil
    private let wheelFlipCooldown: TimeInterval = 0.15
    // Guards async settle completion to prevent stale page commits during rapid swipes.
    @State private var activeScrollSettleToken: UUID = UUID()
    @State private var isPageTransitioning: Bool = false
    @State private var isDragEdgeFlipping: Bool = false
    @StateObject private var scrollCoordinator = ScrollInteractionCoordinator()

    // Performance: cache pages array to avoid recomputing on every interactive scroll offset update
    @State private var cachedPages: [[LaunchpadItem]] = []
    @State private var isFolderContentReady: Bool = false
    @State private var folderContentToken: UUID = UUID()

    @State private var proportionalScaleFactor: CGFloat = 1.0
    
    private var isFolderOpen: Bool { appStore.openFolder != nil }
    private var isPagingInteractionActive: Bool {
        isUserSwiping || isSwipeSettling || scrollCoordinator.renderedOffset != 0 || isPageTransitioning
    }
    
    private var config: GridConfig {
        GridConfig(isFullscreen: appStore.isFullscreenMode)
    }
    
    var filteredItems: [LaunchpadItem] {
        appStore.filteredItems
    }
    
    var pages: [[LaunchpadItem]] {
        // During drag: recompute from visualItems in real time; otherwise use cache to avoid array allocation on every swipe frame
        draggingItem != nil ? makePages(from: visualItems) : (cachedPages.isEmpty ? makePages(from: filteredItems) : cachedPages)
    }

    private func rebuildPages() {
        cachedPages = makePages(from: filteredItems)
    }
    
    // 仅在页内按稳定 ID 补位。松手、取消预览也要动画，跨页浮层仍然只绘制一份。
    private var reorderAnimation: Animation? {
        guard draggingItem != nil, !isPagingInteractionActive else { return nil }
        return folderLanding == nil ? LNAnimations.drag(speed: appStore.dragAnimationSpeed)
                                    : LNAnimations.absorb(speed: appStore.dragAnimationSpeed)
    }

    private var isOverFolderTarget: Bool {
        if case .folder = dragHover { return true }
        return false
    }

    private var currentItems: [LaunchpadItem] {
        draggingItem != nil ? visualItems : filteredItems
    }
    
    private var visualItems: [LaunchpadItem] {
        // 松手后立即显示提交结果，避免淡出期间旧快照的源图标再次出现。
        if isSettlingDrop { return folderLanding?.visibleSlots(in: appStore.items) ?? appStore.items }
        return dropPreview?.slots ?? dragSourceItems ?? appStore.items
    }

    // 只在落点改变时生成一次预览，避免每个网格单元都重新执行级联。
    private func setHover(_ next: GridDragHover) {
        guard next != dragHover else { return }
        dragHover = next
        guard case .reorder(let index) = next, let draggingItem, let dragSourceItems,
              let preview = GridLayout.preview(draggingItem, to: index, in: dragSourceItems) else {
            if dropPreview != nil { dropPreview = nil }
            return
        }
        dropPreview = (index, preview)
    }

    private func makePages(from items: [LaunchpadItem]) -> [[LaunchpadItem]] {
        guard !items.isEmpty else { return [] }
        let itemsPerPage = config.itemsPerPage
        let totalPages = (items.count + itemsPerPage - 1) / itemsPerPage
        var result = [[LaunchpadItem]]()
        result.reserveCapacity(totalPages)
        for pageIndex in 0..<totalPages {
            let start = pageIndex * itemsPerPage
            let end = min(start + itemsPerPage, items.count)
            result.append(Array(items[start..<end]))
        }
        return result
    }
    
    var body: some View {
        GeometryReader { geo in
            let visiblePages = pages
            let actualTopPadding = config.isFullscreen ? geo.size.height * config.topPadding : 0
            let actualBottomPadding = config.isFullscreen ? geo.size.height * config.bottomPadding : 0
            let actualHorizontalPadding = config.isFullscreen ? geo.size.width * config.horizontalPadding : 0
            
            VStack {
                // 在顶部添加动态padding（全屏模式）
                if config.isFullscreen {
                    Spacer()
                        .frame(height: actualTopPadding)
                }
                HStack(spacing: 8) {
                    TextField(NSLocalizedString("Search", comment: "Search"), text: $appStore.searchText)
                    .disabled(isFolderOpen)
                    .onChange(of: appStore.searchText) {
                        guard !isFolderOpen, !isSettlingDrop else { return }
                        appStore.currentPage = 0
                        selectedIndex = filteredItems.isEmpty ? nil : 0
                        isKeyboardNavigationActive = false
                        clampSelection()
                        let maxPageIndex = max(pages.count - 1, 0)
                        if appStore.currentPage > maxPageIndex {
                            appStore.currentPage = maxPageIndex
                        }
                    }
                    .focused($isSearchFieldFocused)
                    .font(.title)
                    .textFieldStyle(.plain)
                    
                    Spacer()
                    
                    Button {
                        appStore.isSetting = true
                    } label: {
                        Image(systemName: "ellipsis.circle")

                            .font(.title)
                            .foregroundStyle(.placeholder.opacity(0.6))
                    }
                    .buttonStyle(.plain)
                    .sheet(isPresented: $appStore.isSetting) {
                        SettingsView(appStore: appStore)
                    }
                }
                .padding(.top)
                .padding(.horizontal)
                .opacity(isFolderOpen ? 0.1 : 1)
                .allowsHitTesting(!isFolderOpen)
                
                Divider()
                    .foregroundStyle(.placeholder)
                    .padding()
                    .opacity(isFolderOpen ? 0.1 : 1)
                
                GeometryReader { geo in
                    let appCountPerRow = config.columns
                    let maxRowsPerPage = Int(ceil(Double(config.itemsPerPage) / Double(appCountPerRow)))
                    let availableWidth = geo.size.width
                    let availableHeight = geo.size.height - (actualTopPadding + actualBottomPadding)
                    
                    let appHeight: CGFloat = {
                        let totalRowSpacing = config.rowSpacing * CGFloat(maxRowsPerPage - 1)
                        let height = (availableHeight - totalRowSpacing) / CGFloat(maxRowsPerPage)
                        return max(56, height)
                    }()

                    let columnWidth: CGFloat = {
                        let totalColumnSpacing = config.columnSpacing * CGFloat(appCountPerRow - 1)
                        let width = (availableWidth - totalColumnSpacing) / CGFloat(appCountPerRow)
                        return max(40, width)
                    }()

                    let iconSize: CGFloat = min(columnWidth, appHeight) * CGFloat(max(0.4, min(appStore.iconScale, 1.6)))

                    let effectivePageWidth = geo.size.width + config.pageSpacing

                    if filteredItems.isEmpty && !appStore.searchText.isEmpty {
                        VStack(spacing: 20) {
                            Image(systemName: "magnifyingglass")
                                .font(.largeTitle)
                                .foregroundStyle(.placeholder)
                            Text(NSLocalizedString("NoAppsFound", comment: "No apps found"))
                                .font(.title)
                                .foregroundStyle(.placeholder)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        let hStackOffset = -CGFloat(appStore.currentPage) * effectivePageWidth + scrollCoordinator.renderedOffset
                        ZStack(alignment: .topLeading) {
                            Color.clear
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    guard appStore.isFullscreenMode,
                                          appStore.openFolder == nil,
                                          !appStore.isFolderNameEditing else { return }
                                    AppDelegate.shared?.requestHideWindow()
                                }
                            // 内容
                            HStack(spacing: config.pageSpacing) {
                                ForEach(visiblePages.indices, id: \.self) { index in
                                    let pageItems = visiblePages[index]
                                    VStack(alignment: .leading, spacing: 0) {
                                        // 在网格上方添加动态padding
                                        if config.isFullscreen {
                                            Spacer()
                                                .frame(height: actualTopPadding)
                                        }
                                        if shouldRenderPage(index) {
                                            LazyVGrid(columns: config.gridItems, spacing: config.rowSpacing) {
                                                ForEach(Array(pageItems.enumerated()), id: \.element.id) { localOffset, item in
                                                    let globalIndex = index * config.itemsPerPage + localOffset
                                                    itemDraggable(
                                                        item: item,
                                                        globalIndex: globalIndex,
                                                        pageIndex: index,
                                                        containerSize: geo.size,
                                                        columnWidth: columnWidth,
                                                        iconSize: iconSize,
                                                        appHeight: appHeight,
                                                        labelWidth: columnWidth * 0.9,
                                                        isSelected: (!isFolderOpen && isKeyboardNavigationActive && selectedIndex == globalIndex)
                                                    )
                                                    .modifier(GridRowWrap(
                                                        row: CGFloat(localOffset / config.columns),
                                                        rowWidth: CGFloat(config.columns) * (columnWidth + config.columnSpacing),
                                                        rowHeight: appHeight + config.rowSpacing
                                                    ))
                                                    .transition(.identity)
                                                }
                                            }
                                            .frame(maxHeight: .infinity, alignment: .top)
                                            .animation(reorderAnimation, value: pageItems.map(\.id))
                                        } else {
                                            Color.clear
                                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                                        }
                                    }
                                    .frame(width: geo.size.width, height: geo.size.height)
                                }
                            }
                            .offset(x: hStackOffset)
                            .opacity(isFolderOpen ? 0.1 : 1)
                            .allowsHitTesting(!isFolderOpen)
                            

                            // 将预览提升到外层坐标空间，避免受到 offset 影响
                            if let draggingItem {
                                DragPreviewItem(item: draggingItem, iconSize: iconSize, labelWidth: columnWidth * 0.9,
                                                scale: dragPreviewScale, showAppNameBelowIcon: appStore.showAppNameBelowIcon,
                                                isOverFolder: isOverFolderTarget, landing: folderLanding,
                                                speed: appStore.dragAnimationSpeed)
                                    .frame(height: appHeight)
                                    .modifier(DragPlacement(pointer: dragPreviewPosition, travel: dropTravel))
                                    .transition(.identity)
                                    .transaction { transaction in
                                        // 翻页时只移动页面，浮层直接跟随指针。
                                        if !isSettlingDrop {
                                            transaction.animation = nil
                                        }
                                    }
                                    .zIndex(100)
                                    .allowsHitTesting(false)
                            }
                        }
                        
                        .coordinateSpace(name: "grid")
                        .onTapGesture {
                            NSApp.keyWindow?.makeFirstResponder(nil)
                        }
                        .onAppear {
                            rebuildPages()
                            // Pre-warm icon cache for adjacent pages so first swipe is instant
                            AppCacheManager.shared.smartPreloadIcons(
                                for: appStore.items,
                                currentPage: appStore.currentPage,
                                itemsPerPage: config.itemsPerPage
                            )
                        }
                        .onChange(of: appStore.filteredItems) { rebuildPages() }
                        .onChange(of: appStore.gridRefreshTrigger) {
                            // Soft refresh only: update cached page slices without rebuilding grid identity.
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                                rebuildPages()
                            }
                        }
                        .onChange(of: appStore.handoffDraggingApp) {
                            if appStore.openFolder == nil, appStore.handoffDraggingApp != nil {
                                startHandoffDragIfNeeded(geo: geo, columnWidth: columnWidth, appHeight: appHeight, iconSize: iconSize)
                            }
                        }
                        .onChange(of: appStore.openFolder) {
                            if let openFolder = appStore.openFolder {
                                scheduleFolderContentReveal(for: openFolder)
                            } else {
                                isFolderContentReady = false
                            }
                            if appStore.openFolder == nil, appStore.handoffDraggingApp != nil {
                                startHandoffDragIfNeeded(geo: geo, columnWidth: columnWidth, appHeight: appHeight, iconSize: iconSize)
                            }
                        }
                        .onChange(of: appStore.currentPage) {
                            if let index = dragHover.index, pageOf(index: index) != appStore.currentPage {
                                setHover(.none)
                            }
                            DispatchQueue.main.async {
                                captureGridGeometry(geo, columnWidth: columnWidth, appHeight: appHeight, iconSize: iconSize)
                                
                                // 智能预加载当前页面和相邻页面的图标
                                if draggingItem == nil {
                                    AppCacheManager.shared.smartPreloadIcons(
                                        for: appStore.items,
                                        currentPage: appStore.currentPage,
                                        itemsPerPage: config.itemsPerPage
                                    )
                                }
                            }
                            isPageTransitioning = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                                isPageTransitioning = false
                            }
                        }
                        .onChange(of: geo.size) {
                            DispatchQueue.main.async {
                                captureGridGeometry(geo, columnWidth: columnWidth, appHeight: appHeight, iconSize: iconSize)
                            }
                        }
                        .task {
                            await MainActor.run {
                                captureGridGeometry(geo, columnWidth: columnWidth, appHeight: appHeight, iconSize: iconSize)
                            }
                        }
                        // 新增：当图标缩放改变时，立刻重算 currentIconSize，推动文件夹内部图标即时刷新
                        .onChange(of: appStore.iconScale) {
                            let newSize = min(currentColumnWidth, currentAppHeight) * CGFloat(max(0.4, min(appStore.iconScale, 1.6)))
                            if newSize > 0 {
                                currentIconSize = newSize
                            }
                        }
                    }
                }
                
                // Merged PageIndicator - add tap to jump to page
                if visiblePages.count > 1 {
                    HStack(spacing: 8) {
                        ForEach(0..<visiblePages.count, id: \.self) { index in
                            Circle()
                                .fill(appStore.currentPage == index ? Color.gray : Color.gray.opacity(0.3))
                                .frame(width: 8, height: 8)
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    navigateToPage(index)
                                }
                        }
                    }
                    .opacity(isFolderOpen ? 0.1 : 1)
                    .allowsHitTesting(!isFolderOpen)
                }
                
                // 在页面指示圆点下方添加动态padding
                if config.isFullscreen {
                    Spacer()
                        .frame(height: actualBottomPadding)
                }

            }
            .padding(.horizontal, actualHorizontalPadding)
            .onAppear {
                if appStore.referenceContentSize == .zero {
                    appStore.referenceContentSize = geo.size
                }
            }
            .onChange(of: geo.size) {
                if appStore.referenceContentSize == .zero {
                    appStore.referenceContentSize = geo.size
                }
            }
        }
        .padding()
        .background {
            Color.clear.background(.ultraThinMaterial.opacity(appStore.materialOpacity), in: RoundedRectangle(cornerRadius: appStore.isFullscreenMode ? 0 : 30))
            Color.clear.glassEffect(.clear, in: RoundedRectangle(cornerRadius: appStore.isFullscreenMode ? 0 : 30))
        }
        .ignoresSafeArea()
        .overlay(
            ZStack {
                // 全窗口滚动捕获层（不拦截点击，仅监听滚动）
                ScrollEventCatcher { deltaX, deltaY, phase, isMomentum, isPrecise in
                    let pageWidth = currentContainerSize.width + config.pageSpacing
                    handleScroll(deltaX: deltaX,
                                 deltaY: deltaY,
                                 phase: phase,
                                 isMomentum: isMomentum,
                                 isPrecise: isPrecise,
                                 pageWidth: pageWidth)
                }
                .ignoresSafeArea()
                .allowsHitTesting(false)

                // 半透明背景：常驻，基于状态控制可点击性，避免动画退场期间拦截点击
                Color.black
                    .opacity(isFolderOpen ? 0.1 : 0)
                    .ignoresSafeArea()
                    .allowsHitTesting(isFolderOpen)
                    .onTapGesture {
                        // 如果正在编辑文件夹名称，不关闭文件夹
                        if !appStore.isFolderNameEditing {
                            let closingFolder = appStore.openFolder
                            withAnimation(LNAnimations.folder) {
                                appStore.openFolder = nil
                            }
                            // 关闭后将键盘导航选中项切换到该文件夹
                            if let folder = closingFolder,
                               let idx = filteredItems.firstIndex(of: .folder(folder)) {
                                isKeyboardNavigationActive = true
                                selectedIndex = idx
                                let targetPage = idx / config.itemsPerPage
                                if targetPage != appStore.currentPage {
                                    appStore.currentPage = targetPage
                                }
                            }
                            // 关闭文件夹后恢复搜索框焦点
                            isSearchFieldFocused = true
                        }
                    }

                if let openFolder = appStore.openFolder {
                    Group {
                        GeometryReader { proxy in
                            let isScaledFolder = !config.isFullscreen && appStore.referenceContentSize.width > 0
                            let folderScale: CGFloat = isScaledFolder ? min(proxy.size.width / appStore.referenceContentSize.width, proxy.size.height / appStore.referenceContentSize.height, 1.0) : 1.0
                            let targetWidth = max(100, proxy.size.width * 0.7)
                            let targetHeight = max(100, proxy.size.height * 0.7)
                            let folderId = openFolder.id
                            
                            ZStack {
                                if isFolderContentReady {
                                    // 使用计算属性来确保绑定能够正确响应folderUpdateTrigger的变化
                                    let folderBinding = Binding<FolderInfo>(
                                        get: {
                                            // 每次访问都重新查找文件夹，确保获取最新状态
                                            if let idx = appStore.folders.firstIndex(where: { $0.id == folderId }) {
                                                return appStore.folders[idx]
                                            }
                                            return openFolder
                                        },
                                        set: { newValue in
                                            appStore.updateFolderSnapshot(newValue)
                                        }
                                    )
                                    
                                    FolderView(
                                        appStore: appStore,
                                        folder: folderBinding,
                                        preferredIconSize: currentIconSize,
                                        deferGridUntilOpened: false, // 图标已加载完成，立即显示网格
                                        onClose: {
                                            let closingFolder = appStore.openFolder
                                            withAnimation(LNAnimations.folder) {
                                                appStore.openFolder = nil
                                            }
                                            // 关闭后将键盘导航选中项切换到该文件夹
                                            if let folder = closingFolder,
                                               let idx = filteredItems.firstIndex(of: .folder(folder)) {
                                                isKeyboardNavigationActive = true
                                                selectedIndex = idx
                                                let targetPage = idx / config.itemsPerPage
                                                if targetPage != appStore.currentPage {
                                                    appStore.currentPage = targetPage
                                                }
                                            }
                                            // 关闭文件夹后恢复搜索框焦点
                                            isSearchFieldFocused = true
                                        },
                                        onLaunchApp: { app in
                                            launchApp(app)
                                        }
                                    )
                                    .transition(.opacity)
                                } else {
                                    FolderShellView(name: openFolder.name)
                                }
                            }
                            .environmentObject(appStore)
                            .frame(width: targetWidth * folderScale, height: targetHeight * folderScale)
                            .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
                            .id("folder_\(folderId)")
                            
                        }
                    }
                    .transition(.scaleWithEarlyOpacity)
                }
            }
        )
        // 换格、继续移动、进入中心或结束拖动时，SwiftUI 会取消旧的等待。
        .task(id: dragHover) { [hover = dragHover] in
            guard case .waiting(let index, _) = hover else { return }
            do {
                try await Task.sleep(for: .seconds(DragSettings.delay(appStore.reorderDelay)))
            } catch { return }
            guard !Task.isCancelled, dragHover == hover, draggingItem != nil,
                  !isSettlingDrop, !appStore.isOptionFolderMode,
                  pageOf(index: index) == appStore.currentPage else { return }
            setHover(.reorder(index: index))
        }
        .onChange(of: appStore.items) {
            guard draggingItem == nil else { return }
            clampSelection()
            let maxPageIndex = max(pages.count - 1, 0)
            if appStore.currentPage > maxPageIndex {
                appStore.currentPage = maxPageIndex
            }
         }
         .onChange(of: isSearchFieldFocused) { _, focused in
            if focused { isKeyboardNavigationActive = false }
         }
         .onAppear {
             setupKeyHandlers()
             setupInitialSelection()
             setupWindowShownObserver()
             setupFocusObserver()
             setupWindowHiddenObserver()
              // 统一拖拽事件监听（持久化，覆盖完整生命周期）
              if let existing = dragEventMonitor { NSEvent.removeMonitor(existing) }
              dragEventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { event in
                  guard !isHandoffDragging, !isSettlingDrop, !isFolderOpen, !appStore.isSetting else { return event }
                  switch event.type {
                  case .leftMouseDown:
                      guard draggingItem == nil else { return event }
                      dragMouseDownItem = nil
                      let localPoint = gridPoint(for: event)
                      if let idx = indexAt(point: localPoint, in: currentContainerSize,
                                           pageIndex: appStore.currentPage,
                                           columnWidth: currentColumnWidth,
                                           appHeight: currentAppHeight),
                         currentItems.indices.contains(idx) {
                          let item = currentItems[idx]
                          if case .empty = item { /* 空格子不拖拽 */ } else {
                              dragMouseDownItem = item
                              dragMouseDownLocation = localPoint
                          }
                      }
                      return event
                  case .leftMouseDragged:
                      if draggingItem != nil {
                          let localPoint = gridPoint(for: event)
                          applyDragUpdate(at: localPoint)
                          return nil
                      }
                      if let candidate = dragMouseDownItem {
                          let localPoint = gridPoint(for: event)
                          let dist = hypot(localPoint.x - dragMouseDownLocation.x, localPoint.y - dragMouseDownLocation.y)
                          if dist >= 2.0 {
                              var tx = Transaction(); tx.disablesAnimations = true
                              withTransaction(tx) {
                                  draggingItem = candidate
                                  dragSourceItems = appStore.items
                              }
                              dragPreviewScale = 1.2
                              isKeyboardNavigationActive = false
                              setHover(.none)
                              dragPreviewPosition = dragMouseDownLocation
                              dragMouseDownItem = nil
                              applyDragUpdate(at: localPoint)
                              return nil
                          }
                      }
                      return event
                  case .leftMouseUp:
                      dragMouseDownItem = nil
                      if draggingItem != nil {
                          updateHover(at: gridPoint(for: event))
                          finalizeDragOperation(containerSize: currentContainerSize,
                                                columnWidth: currentColumnWidth,
                                                appHeight: currentAppHeight)
                      }
                      return event
                  default:
                      return event
                  }
              }
              // 监听全局鼠标抬起，确保拖拽状态被正确清理（窗口外释放时）
              if let existing = globalMouseUpMonitor { NSEvent.removeMonitor(existing) }
              globalMouseUpMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseUp]) { _ in
                  if handoffEventMonitor != nil {
                      finalizeHandoffDrag()
                  } else if draggingItem != nil {
                      finalizeDragOperation(containerSize: currentContainerSize,
                                            columnWidth: currentColumnWidth,
                                            appHeight: currentAppHeight)
                  }
               }
               // 监听按键修饰符变化（Option 模式）
               if let existing = flagsMonitor { NSEvent.removeMonitor(existing) }
               flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged]) { event in
                   let isOptionDown = event.modifierFlags.contains(.option)
                   if appStore.isOptionFolderMode != isOptionDown {
                       appStore.isOptionFolderMode = isOptionDown
                       if draggingItem != nil, !isSettlingDrop {
                           updateHover(at: dragPreviewPosition)
                       }
                   }
                   return event
               }
              isKeyboardNavigationActive = false
              clampSelection()
              
              // 检查缓存状态
              checkCacheStatus()
          }
        .onDisappear {
            setHover(.none)
            [keyMonitor, handoffEventMonitor, dragEventMonitor].forEach { monitor in
                if let monitor = monitor { NSEvent.removeMonitor(monitor) }
            }
            if let monitor = globalMouseUpMonitor { NSEvent.removeMonitor(monitor) }
            [windowObserver, windowHiddenObserver, focusObserver].forEach { observer in
                if let observer = observer { NotificationCenter.default.removeObserver(observer) }
            }
            if let monitor = flagsMonitor { NSEvent.removeMonitor(monitor) }
            flagsMonitor = nil
            keyMonitor = nil
            handoffEventMonitor = nil
            dragEventMonitor = nil
            globalMouseUpMonitor = nil
            windowObserver = nil
            focusObserver = nil
            windowHiddenObserver = nil
        }
    }
    
    private func launchApp(_ app: AppInfo) {
        AppDelegate.shared?.requestHideWindow {
            NSWorkspace.shared.open(app.url)
        }
    }
    
    private func handleItemTap(_ item: LaunchpadItem) {
        guard draggingItem == nil else { return }
        switch item {
        case .app(let app):
            launchApp(app)
        case .folder(let folder):
            withAnimation(LNAnimations.folder) {
                appStore.openFolder = folder
            }
        case .empty:
            break
        }
    }

    private func scheduleFolderContentReveal(for folder: FolderInfo) {
        let token = UUID()
        folderContentToken = token
        isFolderContentReady = false

        let appPaths = folder.apps.map(\.url.path)
        let reveal: () -> Void = {
            guard folderContentToken == token else { return }
            withAnimation(LNAnimations.folder) {
                isFolderContentReady = true
            }
        }

        guard !appPaths.isEmpty else {
            DispatchQueue.main.async(execute: reveal)
            return
        }

        if AppCacheManager.shared.areIconsCached(for: appPaths) {
            // 图标已缓存，立即显示
            DispatchQueue.main.async(execute: reveal)
            return
        }

        // 图标未缓存，在后台线程预加载，完成后在主线程显示
        AppCacheManager.shared.preloadIcons(for: appPaths) {
            reveal()
        }
    }
    
    

    // MARK: - Handoff drag from folder
    private func startHandoffDragIfNeeded(geo: GeometryProxy, columnWidth: CGFloat, appHeight: CGFloat, iconSize: CGFloat) {
        guard draggingItem == nil, let app = appStore.handoffDraggingApp else { return }
        // 更新几何上下文
        captureGridGeometry(geo, columnWidth: columnWidth, appHeight: appHeight, iconSize: iconSize)
        resetDragPagingState()

        // 初始位置：屏幕 -> 网格局部
        let screenPoint = appStore.handoffDragScreenLocation ?? NSEvent.mouseLocation
        let localPoint = convertScreenToGrid(screenPoint)

        var tx = Transaction(); tx.disablesAnimations = true
        withTransaction(tx) {
            draggingItem = .app(app)
            dragSourceItems = appStore.items
        }
        isKeyboardNavigationActive = false
        setHover(.none)
        dragPreviewScale = 1.2
        dragPreviewPosition = localPoint
        isHandoffDragging = true

        // 智能跳页：根据拖拽位置决定是否跳转到合适的页面
        if let targetIndex = indexAt(point: localPoint,
                                     in: currentContainerSize,
                                     pageIndex: appStore.currentPage,
                                     columnWidth: columnWidth,
                                     appHeight: appHeight),
           currentItems.indices.contains(targetIndex) {
            let targetPage = targetIndex / config.itemsPerPage
            if targetPage != appStore.currentPage && targetPage < pages.count {
                appStore.currentPage = targetPage
            }
        }

        if let existing = handoffEventMonitor { NSEvent.removeMonitor(existing) }
        handoffEventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDragged, .leftMouseUp]) { event in
            switch event.type {
            case .leftMouseDragged:
                let lp = gridPoint(for: event)
                // 复用与普通拖拽相同的核心更新逻辑
                applyDragUpdate(at: lp)
                return nil
            case .leftMouseUp:
                updateHover(at: gridPoint(for: event))
                finalizeHandoffDrag()
                return nil
            default:
                return event
            }
        }

        appStore.handoffDraggingApp = nil
        appStore.handoffDragScreenLocation = nil
    }

    // 使用与按下、移动事件对应的位置。快速拖动时，全局指针可能已越过多个格子。
    private func gridPoint(for event: NSEvent) -> CGPoint {
        guard let window = event.window else { return convertScreenToGrid(NSEvent.mouseLocation) }
        // 设置面板关闭或窗口刚激活时，keyWindow 可能尚未切回网格。
        return convertWindowToGrid(event.locationInWindow, in: window)
    }

    private func convertScreenToGrid(_ screenPoint: CGPoint) -> CGPoint {
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow else { return screenPoint }
        return convertWindowToGrid(window.convertPoint(fromScreen: screenPoint), in: window)
    }

    private func convertWindowToGrid(_ windowPoint: CGPoint, in window: NSWindow) -> CGPoint {
        // SwiftUI 的 .global 顶部为原点，AppKit 窗口坐标底部为原点，需要翻转 y
        let windowHeight = window.contentView?.bounds.height ?? window.frame.size.height
        let x = windowPoint.x - gridOriginInWindow.x
        let yFromTop = windowHeight - windowPoint.y
        let y = yFromTop - gridOriginInWindow.y
        // 等比缩放模式下，需要将坐标除以缩放因子，转换到内容坐标系
        let isScaled = !config.isFullscreen && proportionalScaleFactor > 0 && proportionalScaleFactor < 1.0
        if isScaled {
            return CGPoint(x: x / proportionalScaleFactor, y: y / proportionalScaleFactor)
        }
        return CGPoint(x: x, y: y)
    }

    private func finalizeHandoffDrag() {
        guard !isSettlingDrop else { return }
        guard draggingItem != nil else { return }
        // 与普通拖拽共用落点解析，避免提前插入占位符盖住目标文件夹。
        finalizeDragOperation(containerSize: currentContainerSize, columnWidth: currentColumnWidth, appHeight: currentAppHeight)

        if let monitor = handoffEventMonitor { NSEvent.removeMonitor(monitor); handoffEventMonitor = nil }
    }

    private func navigateToPage(_ targetPage: Int, animated: Bool = true) {
        let sourceItemCount: Int
        if appStore.searchText.isEmpty {
            if draggingItem != nil {
                sourceItemCount = max(dragSourceItems?.count ?? 0, appStore.items.count)
            } else {
                sourceItemCount = max(filteredItems.count, appStore.items.count)
            }
        } else {
            sourceItemCount = filteredItems.count
        }
        let maxPageIndex = max(0, (max(sourceItemCount, 1) - 1) / config.itemsPerPage)
        guard targetPage >= 0 && targetPage <= maxPageIndex else { return }
        if animated {
            withAnimation(LNAnimations.smooth) {
                appStore.currentPage = targetPage
            }
        } else {
            appStore.currentPage = targetPage
        }
        
        if isKeyboardNavigationActive, selectedIndex != nil,
           let target = desiredIndexForPageKeepingPosition(targetPage: targetPage) {
            selectedIndex = target
        }
    }

    private func navigateToNextPage() {
        navigateToPage(appStore.currentPage + 1)
    }
    
    private func navigateToPreviousPage() {
        navigateToPage(appStore.currentPage - 1)
    }

    // Use the same settle model as normal precise scroll so drag edge-flip looks identical.
    private func performSmoothPageFlipDuringDrag(to targetPage: Int, pageWidth: CGFloat) -> Bool {
        let sourcePage = appStore.currentPage
        guard targetPage != sourcePage else { return false }

        isDragEdgeFlipping = true
        let settleToken = UUID()
        activeScrollSettleToken = settleToken

        isUserSwiping = false
        isSwipeSettling = true
        scrollCoordinator.finishInteractiveGesture()
        // 一旦确认翻页，立即更新当前页；用过渡偏移保持视觉连续。
        let transitionalOffset = CGFloat(targetPage - sourcePage) * pageWidth
        var t = Transaction(animation: nil)
        t.disablesAnimations = true
        withTransaction(t) {
            appStore.currentPage = targetPage
            scrollCoordinator.publishImmediately(transitionalOffset)
        }

        withAnimation(LNAnimations.smooth, completionCriteria: .removed) {
            scrollCoordinator.publishImmediately(0)
        } completion: {
            guard activeScrollSettleToken == settleToken else {
                isSwipeSettling = false
                isDragEdgeFlipping = false
                return
            }
            guard appStore.currentPage == targetPage else {
                isSwipeSettling = false
                isDragEdgeFlipping = false
                return
            }
            isSwipeSettling = false
            isDragEdgeFlipping = false
        }
        return true
    }
    
}

// MARK: - Keyboard Navigation
extension LaunchpadView {
    private func setupWindowShownObserver() {
        if let observer = windowObserver {
            NotificationCenter.default.removeObserver(observer)
            windowObserver = nil
        }
        windowObserver = NotificationCenter.default.addObserver(forName: .launchpadWindowShown, object: nil, queue: .main) { _ in
            isKeyboardNavigationActive = false
            selectedIndex = 0
            if !appStore.apps.isEmpty {
                appStore.applyOrderAndFolders()
            }
        }
    }

    private func setupFocusObserver() {
        if let observer = focusObserver {
            NotificationCenter.default.removeObserver(observer)
            focusObserver = nil
        }
        focusObserver = NotificationCenter.default.addObserver(forName: .launchpadFocusSearchField, object: nil, queue: .main) { _ in
            self.isSearchFieldFocused = true
        }
    }

    private func setupWindowHiddenObserver() {
        if let observer = windowHiddenObserver {
            NotificationCenter.default.removeObserver(observer)
            windowHiddenObserver = nil
        }
        windowHiddenObserver = NotificationCenter.default.addObserver(forName: .launchpadWindowHidden, object: nil, queue: .main) { _ in
            setHover(.none)
            selectedIndex = 0
        }
    }
    
    private func setupInitialSelection() {
        if selectedIndex == nil, let firstIndex = filteredItems.indices.first {
            selectedIndex = firstIndex
        }
    }

    private func setupKeyHandlers() {
        if let monitor = keyMonitor { NSEvent.removeMonitor(monitor) }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { event in
            handleKeyEvent(event)
        }
    }

    private func handleKeyEvent(_ event: NSEvent) -> NSEvent? {
        if isFolderOpen {
            if event.keyCode == 53 { // esc
                let closingFolder = appStore.openFolder
                withAnimation(LNAnimations.folder) {
                    appStore.openFolder = nil
                }
                if let folder = closingFolder,
                   let idx = filteredItems.firstIndex(of: .folder(folder)) {
                    isKeyboardNavigationActive = true
                    selectedIndex = idx
                    let targetPage = idx / config.itemsPerPage
                    if targetPage != appStore.currentPage {
                        appStore.currentPage = targetPage
                    }
                }
                // 关闭文件夹后恢复搜索框焦点
                isSearchFieldFocused = true
                return nil
            }
            return event
        }
        
        guard !filteredItems.isEmpty else { return event }
        let code = event.keyCode

        if draggingItem != nil {
            switch code {
            case 123, 124, 125, 126, 48, 36: return nil
            default: return event
            }
        }

        if code == 53 { // esc
            AppDelegate.shared?.requestHideWindow()
            return nil
        }

        if code == 36 { // return
            if isSearchFieldFocused, isIMEComposing() { return event }
            if !isKeyboardNavigationActive {
                isKeyboardNavigationActive = true
                setSelectionToPageStart(appStore.currentPage)
                clampSelection()
                return nil
            }

            if let idx = selectedIndex, filteredItems.indices.contains(idx) {
                let sel = filteredItems[idx]
                if case .folder = sel {
                    appStore.openFolderActivatedByKeyboard = true
                }
                handleItemTap(sel)
                return nil
            }
            return event
        }

        if code == 48 { // tab
            if !isKeyboardNavigationActive {
                isKeyboardNavigationActive = true
                setSelectionToPageStart(appStore.currentPage)
                clampSelection()
                return nil
            }
            // 已激活时保留原有翻页行为（Shift 反向）
            let backward = event.modifierFlags.contains(.shift)
            if backward {
                navigateToPreviousPage()
            } else {
                navigateToNextPage()
            }
            setSelectionToPageStart(appStore.currentPage)
            return nil
        }

        // Shift + 方向键翻页
        if event.modifierFlags.contains(.shift) {
            switch code {
            case 123: // left arrow - 向前翻页
                guard isKeyboardNavigationActive else { return event }
                navigateToPreviousPage()
                setSelectionToPageStart(appStore.currentPage)
                return nil
            case 124: // right arrow - 向后翻页
                guard isKeyboardNavigationActive else { return event }
                navigateToNextPage()
                setSelectionToPageStart(appStore.currentPage)
                return nil
            default:
                break
            }
        }

        if code == 125 { // down arrow activates navigation first
            if isSearchFieldFocused, isIMEComposing() { return event }
            if !isKeyboardNavigationActive {
                isKeyboardNavigationActive = true
                setSelectionToPageStart(appStore.currentPage)
                clampSelection()
                return nil
            }
            moveSelection(dx: 0, dy: 1)
            return nil
        }

        if code == 126 { // up arrow
            guard isKeyboardNavigationActive else { return event }
            if let idx = selectedIndex {
                let columns = config.columns
                let itemsPerPage = config.itemsPerPage
                let rowInPage = (idx % itemsPerPage) / columns
                if rowInPage == 0 {
                    isKeyboardNavigationActive = false
                    selectedIndex = nil
                    return nil
                }
            }
            moveSelection(dx: 0, dy: -1)
            return nil
        }

        // 普通方向键导航（仅在非Shift状态下）
        if !event.modifierFlags.contains(.shift), let (dx, dy) = arrowDelta(for: code) {
            guard isKeyboardNavigationActive else { return event }
            moveSelection(dx: dx, dy: dy)
            return nil
        }

        return event
    }

    private func moveSelection(dx: Int, dy: Int) {
        guard let current = selectedIndex else { return }
        let columns = config.columns
        let newIndex: Int = dy == 0 ? current + dx : current + dy * columns
        guard filteredItems.indices.contains(newIndex) else { return }
        selectedIndex = newIndex
        
        let page = newIndex / config.itemsPerPage
        if page != appStore.currentPage {
            navigateToPage(page, animated: true)
        }
    }

    private func setSelectionToPageStart(_ page: Int) {
        let startIndex = page * config.itemsPerPage
        if filteredItems.indices.contains(startIndex) {
            selectedIndex = startIndex
        } else if let last = filteredItems.indices.last {
            selectedIndex = last
        } else {
            selectedIndex = nil
        }
    }

    private func desiredIndexForPageKeepingPosition(targetPage: Int) -> Int? {
        guard let current = selectedIndex else { return nil }
        let columns = config.columns
        let itemsPerPage = config.itemsPerPage
        let currentOffsetInPage = current % itemsPerPage
        let currentRow = currentOffsetInPage / columns
        let currentCol = currentOffsetInPage % columns
        let targetOffset = currentRow * columns + currentCol
        let candidate = targetPage * itemsPerPage + targetOffset

        if filteredItems.indices.contains(candidate) {
            return candidate
        }

        let startOfPage = targetPage * itemsPerPage
        let endExclusive = min((targetPage + 1) * itemsPerPage, filteredItems.count)
        let lastIndexInPage = endExclusive - 1
        return lastIndexInPage >= startOfPage ? lastIndexInPage : nil
    }
}

// MARK: - Key mapping helpers
extension LaunchpadView {
    private func isIMEComposing() -> Bool {
        guard let editor = NSApp.keyWindow?.firstResponder as? NSTextView else { return false }
        return editor.hasMarkedText()
    }
}

// MARK: - View builders
extension LaunchpadView {
    private func shouldRenderPage(_ index: Int) -> Bool {
        // Current page is always rendered
        if index == appStore.currentPage { return true }
        // Adjacent pages are rendered only while swiping or transitioning,
        // so they are ready the moment they slide into view.
        // isPageTransitioning stays true for 0.25s after navigation,
        // keeping them alive for rapid consecutive swipes.
        return isPagingInteractionActive && abs(index - appStore.currentPage) <= 1
    }

    @ViewBuilder
    private func withMatchedGeometry(_ content: some View, id: String) -> some View {
        if draggingItem == nil {
            content.matchedGeometryEffect(id: id, in: reorderNamespace)
        } else {
            content
        }
    }

    @ViewBuilder
    private func itemDraggable(item: LaunchpadItem,
                               globalIndex: Int,
                               pageIndex: Int,
                               containerSize: CGSize,
                               columnWidth: CGFloat,
                               iconSize: CGFloat,
                               appHeight: CGFloat,
                               labelWidth: CGFloat,
                               isSelected: Bool) -> some View {
        if case .empty = item {
            Rectangle().fill(Color.clear)
                .frame(height: appHeight)
        } else {
            let shouldAllowHover = draggingItem == nil && !isPagingInteractionActive

            let base = LaunchpadItemButton(
                item: item,
                iconSize: iconSize,
                labelWidth: labelWidth,
                isSelected: isSelected,
                showAppNameBelowIcon: appStore.showAppNameBelowIcon,
                shouldAllowHover: shouldAllowHover,
                isFolderDropTarget: dragHover == .folder(index: globalIndex) && !isSettlingDrop,
                landingTitle: folderLanding?.target == item ? folderLanding?.folder.name : nil,
                dragAnimationSpeed: appStore.dragAnimationSpeed,
                onTap: { if draggingItem == nil { handleItemTap(item) } }
            )
            .equatable()
            .frame(height: appHeight)
            // 保持稳定的视图身份，避免在文件夹更新后中断拖拽手势
            .id(item.id)
            .contextMenu {
                if case .app(let app) = item, !appStore.folders.isEmpty {
                    Menu(NSLocalizedString("MoveToFolder", comment: "Move to folder")) {
                        ForEach(appStore.folders) { folder in
                            Button(action: {
                                appStore.addAppToFolder(app, folder: folder)
                            }) {
                                Label(folder.name, systemImage: "folder")
                            }
                        }
                    }
                }
            }

            let isDraggingThisTile = draggingItem == item
            withMatchedGeometry(base, id: item.id)
                // 拖动浮层移除后再显示落点，避免松手时同时绘制两份图标。
                .opacity(isDraggingThisTile ? 0 : 1)
                .allowsHitTesting(!isDraggingThisTile)
        }
    }
}


// MARK: - Drag math helpers
extension LaunchpadView {
    private func pageOf(index: Int) -> Int { index / config.itemsPerPage }

    private func cellCenter(for globalIndex: Int,
                            in containerSize: CGSize,
                            pageIndex: Int,
                            columnWidth: CGFloat,
                            appHeight: CGFloat) -> CGPoint {
        // 中心点与当前页偏移有关，翻页时不可复用上一帧的屏幕坐标。
        let center = GeometryUtils.cellCenter(for: globalIndex % config.itemsPerPage,
                                              containerSize: containerSize,
                                              pageIndex: pageIndex,
                                              columnWidth: columnWidth,
                                              appHeight: appHeight,
                                              columns: config.columns,
                                              columnSpacing: config.columnSpacing,
                                              rowSpacing: config.rowSpacing,
                                              pageSpacing: config.pageSpacing,
                                              currentPage: appStore.currentPage)
        let top = config.isFullscreen ? currentContainerSize.height * config.topPadding : 0
        return CGPoint(x: center.x, y: center.y + top)
    }

    private func indexAt(point: CGPoint,
                         in containerSize: CGSize,
                         pageIndex: Int,
                         columnWidth: CGFloat,
                         appHeight: CGFloat) -> Int? {
        guard pageIndex >= 0 else { return nil }
        
        let verticalOffset = config.isFullscreen ? (currentContainerSize.height * config.topPadding) : 0
        let adjustedPoint = CGPoint(x: point.x, y: point.y - verticalOffset)
        
        guard let offsetInPage = GeometryUtils.indexAt(point: adjustedPoint,
                                                      containerSize: containerSize,
                                                      pageIndex: pageIndex,
                                                      columnWidth: columnWidth,
                                                      appHeight: appHeight,
                                                      columns: config.columns,
                                                      columnSpacing: config.columnSpacing,
                                                      rowSpacing: config.rowSpacing,
                                                      pageSpacing: config.pageSpacing,
                                                      currentPage: appStore.currentPage,
                                                      itemsPerPage: config.itemsPerPage) else { return nil }
        
        let globalIndex = pageIndex * config.itemsPerPage + offsetInPage
        return currentItems.indices.contains(globalIndex) ? globalIndex : nil
    }

}

// MARK: - Scroll handling (mouse wheel and trackpad)
extension LaunchpadView {
    private func handleScroll(deltaX: CGFloat,
                              deltaY: CGFloat,
                              phase: NSEvent.Phase,
                              isMomentum: Bool,
                              isPrecise: Bool,
                              pageWidth: CGFloat) {
        guard !isFolderOpen, !appStore.isSetting else { return }
        // Mouse wheel (non-precise): accumulate distance; apply small cooldown to avoid multi-page flips
        if !isPrecise {
            // Map vertical wheel to horizontal direction like precise scroll
            let primaryDelta = abs(deltaX) >= abs(deltaY) ? deltaX : -deltaY
            if primaryDelta == 0 { return }
            let direction = primaryDelta > 0 ? 1 : -1
            if wheelLastDirection != direction { wheelAccumulatedSinceFlip = 0 }
            wheelLastDirection = direction
            wheelAccumulatedSinceFlip += abs(primaryDelta)
            let threshold: CGFloat = 2.0 / CGFloat(appStore.scrollSensitivity / 0.15) // 根据灵敏度调整鼠标滚轮阈值
            let now = Date()
            if wheelAccumulatedSinceFlip >= threshold {
                if let last = wheelLastFlipAt, now.timeIntervalSince(last) < wheelFlipCooldown { return }
                if direction > 0 { navigateToNextPage() } else { navigateToPreviousPage() }
                wheelLastFlipAt = now
                // reset accumulation so one wheel tick only flips once
                wheelAccumulatedSinceFlip = 0
            }
            return
        }

        // Trackpad precise scroll: interactive follow + settle
        if isMomentum { return }
        let delta = abs(deltaX) >= abs(deltaY) ? deltaX : -deltaY // vertical swipes map to horizontal
        switch phase {
        case .began:
            // Invalidate any previous settle completion.
            let settleToken = UUID()
            activeScrollSettleToken = settleToken
            // If a previous swipe's settle-animation is still in flight, snap currentPage to the
            // nearest page before resetting io=0, so the visual doesn't jump to the wrong page.
            let currentOffset = scrollCoordinator.renderedOffset
            if currentOffset != 0 {
                if currentOffset <= -pageWidth / 2 {
                    appStore.currentPage = min(appStore.currentPage + 1, pages.count - 1)
                } else if currentOffset >= pageWidth / 2 {
                    appStore.currentPage = max(appStore.currentPage - 1, 0)
                }
            }
            isUserSwiping = true
            isSwipeSettling = false
            scrollCoordinator.beginInteractiveGesture()
        case .changed:
            if !isUserSwiping {
                isUserSwiping = true
            }
            scrollCoordinator.accumulatedScrollX += delta
            // 将累计滚动直接映射为页面容器偏移（与原版Launchpad类似）
            var proposed = scrollCoordinator.accumulatedScrollX
            let atFirstPage = appStore.currentPage <= 0
            let atLastPage = appStore.currentPage >= max(pages.count - 1, 0)
            // 橡皮筋函数：limit为单页宽度
            func rubberband(_ x: CGFloat, limit: CGFloat) -> CGFloat {
                let a: CGFloat = 0.55 // 弹性系数
                let d = abs(x)
                let result = (a * d) / (d + limit)
                return result * (x >= 0 ? 1 : -1) * limit
            }
            if atFirstPage && proposed > 0 {
                proposed = rubberband(proposed, limit: pageWidth)
            } else if atLastPage && proposed < 0 {
                proposed = rubberband(proposed, limit: pageWidth)
            } else {
                // 中间页：限制在一页范围内，避免跨越两页
                proposed = max(-pageWidth, min(pageWidth, proposed))
            }
            scrollCoordinator.updateInteractiveOffset(proposed)
        case .ended, .cancelled:
            // Larger sensitivity → smaller threshold (consistent with original logic)
            let settleToken = activeScrollSettleToken
            let threshold = pageWidth * (0.0225 / max(appStore.scrollSensitivity, 0.001))
            let targetPage: Int
            if scrollCoordinator.accumulatedScrollX <= -threshold {
                targetPage = min(appStore.currentPage + 1, pages.count - 1)
            } else if scrollCoordinator.accumulatedScrollX >= threshold {
                targetPage = max(appStore.currentPage - 1, 0)
            } else {
                targetPage = appStore.currentPage
            }

            // We commit the page change immediately when the flip decision is made.
            // Preserve visual continuity: after committing the page, set IO so that
            // hStackOffset remains the same at the commit frame.
            // Before: h = -(oldPage * W) + IO
            // After:  h = -(newPage * W) + IO' = h  ⇒  IO' = IO + (newPage - oldPage) * W
            let oldPage = appStore.currentPage
            let previousIO = scrollCoordinator.renderedOffset
            let transitionalOffset = previousIO + CGFloat(targetPage - oldPage) * pageWidth

            // Reset swipe state and commit page instantly (no animation),
            // then animate the offset back to 0 to complete the visual transition.
            isUserSwiping = false
            isSwipeSettling = true
            scrollCoordinator.finishInteractiveGesture()

            var t = Transaction(animation: nil)
            t.disablesAnimations = true
            withTransaction(t) {
                appStore.currentPage = targetPage
                scrollCoordinator.publishImmediately(transitionalOffset)
            }

            withAnimation(LNAnimations.smooth, completionCriteria: .removed) {
                scrollCoordinator.publishImmediately(0)
            } completion: {
                guard activeScrollSettleToken == settleToken else { return }
                isSwipeSettling = false
            }
        default:
            break
        }
    }
}

// MARK: - AppKit Scroll catcher
struct ScrollEventCatcher: NSViewRepresentable {
    typealias NSViewType = ScrollEventCatcherView
    let onScroll: (CGFloat, CGFloat, NSEvent.Phase, Bool, Bool) -> Void

    func makeNSView(context: Context) -> ScrollEventCatcherView {
        let view = ScrollEventCatcherView()
        view.onScroll = onScroll
        return view
    }

    func updateNSView(_ nsView: ScrollEventCatcherView, context: Context) {
        nsView.onScroll = onScroll
    }

    final class ScrollEventCatcherView: NSView {
        var onScroll: ((CGFloat, CGFloat, NSEvent.Phase, Bool, Bool) -> Void)?
        private var eventMonitor: Any?

        override var acceptsFirstResponder: Bool { true }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor = eventMonitor { NSEvent.removeMonitor(monitor); eventMonitor = nil }
            // Only forward scroll events for this window to keep the hot path narrow.
            eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel]) { [weak self] event in
                guard let self, event.window === self.window else {
                    return event
                }
                guard self.onScroll != nil else { return event }
                let deltaX = event.scrollingDeltaX
                let deltaY = event.scrollingDeltaY
                guard deltaX != 0 || deltaY != 0 || event.phase != [] || event.momentumPhase != [] else {
                    return event
                }
                let phase = event.phase != [] ? event.phase : event.momentumPhase
                let isMomentum = event.momentumPhase != []
                let isPreciseOrTrackpad = event.hasPreciseScrollingDeltas || event.phase != [] || event.momentumPhase != []
                self.onScroll?(deltaX,
                               deltaY,
                               phase,
                               isMomentum,
                               isPreciseOrTrackpad)
                return event
            }
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            // 不拦截命中测试，让下层视图处理点击/拖拽等
            return nil
        }

        deinit {
            if let monitor = eventMonitor { NSEvent.removeMonitor(monitor) }
        }
    }
}

// MARK: - Drag preview view



// MARK: - Selection Helpers
extension LaunchpadView {
    private func clampSelection() {
        guard isKeyboardNavigationActive else { return }
        let count = filteredItems.count
        if count == 0 {
            selectedIndex = nil
            return
        }
        if let idx = selectedIndex {
            if idx >= count { selectedIndex = count - 1 }
            if idx < 0 { selectedIndex = 0 }
        } else {
            selectedIndex = 0
        }
        
        if let idx = selectedIndex, filteredItems.indices.contains(idx) {
            let page = idx / config.itemsPerPage
            if page != appStore.currentPage {
                navigateToPage(page, animated: true)
            }
        } else {
            selectedIndex = filteredItems.isEmpty ? nil : 0
        }
    }
}

// MARK: - Geometry & Drag helpers
extension LaunchpadView {
    fileprivate func captureGridGeometry(_ geo: GeometryProxy, columnWidth: CGFloat, appHeight: CGFloat, iconSize: CGFloat) {
        gridOriginInWindow = geo.frame(in: .global).origin
        currentContainerSize = geo.size
        currentColumnWidth = columnWidth
        currentAppHeight = appHeight
        currentIconSize = iconSize
        
        // 布局已自适应窗口大小，无需视觉缩放；坐标转换使用 1.0
        proportionalScaleFactor = 1.0
    }

    fileprivate func flipPageIfNeeded(at point: CGPoint, in containerSize: CGSize) -> Bool {
        let edgeMargin: CGFloat = config.pageNavigation.edgeFlipMargin
        let pageWidth = containerSize.width + config.pageSpacing
        
        // 检查翻页冷却状态
        pageFlipManager.autoFlipInterval = config.pageNavigation.autoFlipInterval
        guard pageFlipManager.canFlip() else { return false }
                
        if point.x <= edgeMargin && appStore.currentPage > 0 {
            let targetPage = appStore.currentPage - 1
            if performSmoothPageFlipDuringDrag(to: targetPage, pageWidth: pageWidth) {
                pageFlipManager.recordFlip()
                return true
            }
            return false
        } else if point.x >= containerSize.width - edgeMargin {
            let nextPage = appStore.currentPage + 1
            // 临时页仅存在于预览中，取消或进入文件夹都不会触发空页自动保存。
            guard let source = dragSourceItems else { return false }
            if nextPage * config.itemsPerPage >= source.count {
                dropPreview = nil
                dragSourceItems = GridLayout.appendingPage(to: source)
            }
            let targetPage = nextPage
            if performSmoothPageFlipDuringDrag(to: targetPage, pageWidth: pageWidth) {
                pageFlipManager.recordFlip()
                return true
            }
            return false
        }
        
        return false
    }

    fileprivate func predictedDropIndex(for point: CGPoint, in containerSize: CGSize, columnWidth: CGFloat, appHeight: CGFloat) -> Int? {
        let pointer = indexAt(point: point, in: containerSize, pageIndex: appStore.currentPage,
                              columnWidth: columnWidth, appHeight: appHeight)
        return GridLayout.dropIndex(on: appStore.currentPage, count: dragSourceItems?.count ?? appStore.items.count,
                                    pending: dragHover.index, pointer: pointer,
                                    atLeftEdge: point.x <= config.pageNavigation.edgeFlipMargin)
    }
}

// MARK: - 缓存管理扩展

extension LaunchpadView {
    /// 检查缓存状态
    private func checkCacheStatus() {
        // 如果缓存无效，触发重新扫描
        if !AppCacheManager.shared.isCacheValid {
    
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                self.appStore.performInitialScanIfNeeded()
            }
        }
    }
    
    // 统一的拖拽结束处理逻辑（普通拖拽与接力拖拽共用）
    private func finalizeDragOperation(containerSize: CGSize, columnWidth: CGFloat, appHeight: CGFloat) {
        guard !isSettlingDrop else { return }
        guard let dragging = draggingItem else { return }
        let target = predictedDropIndex(for: dragPreviewPosition, in: containerSize,
                                        columnWidth: columnWidth, appHeight: appHeight)
        isSettlingDrop = true

        let source = appStore.items.firstIndex(of: dragging)
        var destination = source
        var landing: FolderLanding?
        if case .folder(let hover) = dragHover, pageOf(index: hover) == appStore.currentPage,
           let snapshot = dragSourceItems, snapshot.indices.contains(hover),
           let app = draggedAppForFolderDrop(dragging, source: source) {
            if case .app(let targetApp) = snapshot[hover], targetApp.id != app.id,
               let index = appStore.items.firstIndex(of: .app(targetApp)),
               case .app(let latest) = appStore.items[index] {
                let folder = appStore.createFolder(with: [app, latest], insertAt: index)
                destination = appStore.items.firstIndex(of: .folder(folder))
            } else if case .folder(let folder) = snapshot[hover], appStore.items.contains(.folder(folder)) {
                appStore.addAppToFolder(app, folder: folder)
                destination = appStore.items.firstIndex(of: .folder(folder))
            }
            if let destination, case .folder(let folder) = appStore.items[destination] {
                landing = FolderLanding(target: snapshot[hover], folder: folder, member: app)
                // 收拢期间预绘制最终图标，交接时不需要先显示通用文件夹占位。
                _ = folder.icon(of: currentIconSize)
            }
            if let destination { appStore.currentPage = pageOf(index: destination) }
        } else if !appStore.isOptionFolderMode, let target, source != nil {
            appStore.pruneEmptyFolders()
            destination = appStore.moveItem(dragging, to: target)
        }

        let lastPage = max(0, appStore.items.count - 1) / config.itemsPerPage
        appStore.currentPage = min(appStore.currentPage, lastPage)
        let animation = landing == nil ? LNAnimations.drag(speed: appStore.dragAnimationSpeed)
                                       : LNAnimations.absorb(speed: appStore.dragAnimationSpeed)
        withAnimation(animation, completionCriteria: .removed) {
            folderLanding = landing
            setHover(.none)
            if let destination {
                let center = cellCenter(for: destination, in: containerSize, pageIndex: pageOf(index: destination),
                                        columnWidth: columnWidth, appHeight: appHeight)
                dropTravel = CGSize(width: center.x - dragPreviewPosition.x, height: center.y - dragPreviewPosition.y)
            }
            dragPreviewScale = 1.0
        } completion: {
            // 一次无动画事务交接浮层与目标图标，不依赖固定的延时。
            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                draggingItem = nil
                dragSourceItems = nil
                resetDragPagingState()
                isSettlingDrop = false
                folderLanding = nil
                dropTravel = .zero
                rebuildPages()
                let lastVisiblePage = max(0, filteredItems.count - 1) / config.itemsPerPage
                appStore.currentPage = min(appStore.currentPage, lastVisiblePage)
                clampSelection()
            }
        }
    }

    private func draggedAppForFolderDrop(_ item: LaunchpadItem, source: Int?) -> AppInfo? {
        if let source { return appStore.items[source].appInfoIfApp }
        // 允许从搜索结果将成员移到另一个文件夹。若原顶层项已被移除，取消过期的拖动。
        guard case .app(let app) = item, !appStore.searchText.isEmpty,
              dragSourceItems?.contains(item) == false else { return nil }
        for folder in appStore.folders {
            if let member = folder.apps.first(where: { $0.id == app.id }) { return member }
        }
        return nil
    }

    private func resetDragPagingState() {
        pageFlipManager.reset()
        activeScrollSettleToken = UUID()
        isHandoffDragging = false
        isDragEdgeFlipping = false
        isUserSwiping = false
        isSwipeSettling = false
        scrollCoordinator.finishInteractiveGesture()
        scrollCoordinator.publishImmediately(0)
    }

    // 统一的拖拽更新逻辑（普通拖拽与接力拖拽共用）
    private func applyDragUpdate(at point: CGPoint) {
        // 性能优化：减少频繁的位置更新
        let distance = sqrt(pow(dragPreviewPosition.x - point.x, 2) + pow(dragPreviewPosition.y - point.y, 2))
        let edgeMargin: CGFloat = config.pageNavigation.edgeFlipMargin
        let isNearEdge = point.x <= edgeMargin || point.x >= currentContainerSize.width - edgeMargin
        if distance < 2.0 && !isNearEdge { return } // 边缘翻页时允许小位移持续更新
        
        if flipPageIfNeeded(at: point, in: currentContainerSize) {
            dragPreviewPosition = point
            setHover(.none)
            return
        }
        updateHover(at: point)
    }

    // 松手也按实际事件坐标判断，避免最后几像素被拖动更新的距离阈值过滤掉。
    private func updateHover(at point: CGPoint) {
        guard let draggingItem, let dragSourceItems, !isSettlingDrop else { return }
        dragPreviewPosition = point
        let edge = config.pageNavigation.edgeFlipMargin
        guard point.x > edge, point.x < currentContainerSize.width - edge,
              let index = indexAt(point: point, in: currentContainerSize, pageIndex: appStore.currentPage,
                                  columnWidth: currentColumnWidth, appHeight: currentAppHeight) else {
            setHover(.none)
            return
        }
        let center = cellCenter(for: index, in: currentContainerSize, pageIndex: appStore.currentPage,
                                columnWidth: currentColumnWidth, appHeight: currentAppHeight)
        let gap: Int?
        if abs(point.x - center.x) >= currentColumnWidth / 2 {
            let source = dragSourceItems.firstIndex(of: draggingItem).flatMap {
                pageOf(index: $0) == appStore.currentPage ? $0 : nil
            }
            gap = GeometryUtils.gapIndex(nearest: index, point: point, center: center,
                                         columnWidth: currentColumnWidth, columns: config.columns,
                                         count: dragSourceItems.count, source: source)
        } else {
            gap = nil
        }
        setHover(dragHover.updated(dragging: draggingItem, in: dragSourceItems, at: index,
                                   point: point, center: center, iconSize: currentIconSize,
                                   folderOnly: appStore.isOptionFolderMode, gap: gap))
    }
}


struct GridConfig {
    let isFullscreen: Bool
    
    init(isFullscreen: Bool = false) {
        self.isFullscreen = isFullscreen
    }
    
    var itemsPerPage: Int { GridLayout.itemsPerPage }
    var columns: Int { GridLayout.columns }
    var rows: Int { GridLayout.rows }
    
    let maxBounce: CGFloat = 80
    let pageSpacing: CGFloat = 100
    let rowSpacing: CGFloat = 16
    let columnSpacing: CGFloat = 24
    
    struct PageNavigation {
        let edgeFlipMargin: CGFloat = 2
        let autoFlipInterval: TimeInterval = 0.5 // 拖拽贴边翻页两次之间时间间隔
        let scrollPageThreshold: CGFloat = 0.75
        let scrollFinishThreshold: CGFloat = 0.5
    }
    
    let pageNavigation = PageNavigation()
    
    var horizontalPadding: CGFloat { isFullscreen ? 0.05 : 0 }
    var topPadding: CGFloat { isFullscreen ? 0.05 : 0 }
    var bottomPadding: CGFloat { isFullscreen ? 0.1 : 0 }
    
    var gridItems: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: columnSpacing), count: columns)
    }
}
 

//

struct DragPreviewItem: View {
    let item: LaunchpadItem
    let iconSize: CGFloat
    let labelWidth: CGFloat
    var scale: CGFloat = 1.2
    var showAppNameBelowIcon = true
    var isOverFolder = false
    var landing: FolderLanding?
    var speed = 1.0

    private var displayIcon: NSImage {
        if case .folder(let folder) = item { return folder.icon(of: iconSize) }
        return item.icon
    }

    var body: some View {
        let tile = landing.flatMap { FolderIconLayout(side: iconSize).frame(for: $0.memberIndex) }
        let hiddenMember = landing != nil && tile == nil
        let previewScale = isOverFolder ? 0.72 : scale
        let finalScale = tile.map { $0.width / iconSize } ?? (hiddenMember ? 0.08 : previewScale)
        let animation = landing == nil ? LNAnimations.drag(speed: speed) : LNAnimations.absorb(speed: speed)

        // 浮层与真实按钮共用图标、文字间距。只缩放图标，中心不会因标签高度漂移。
        VStack(spacing: 8) {
            ZStack {
                if item.isFolder { FolderPlate(side: iconSize) }
                Image(nsImage: displayIcon)
                    .resizable()
                    .interpolation(.high)
                    .antialiased(true)
                    .frame(width: iconSize, height: iconSize)
            }
            .scaleEffect(finalScale)
            .offset(x: tile.map { $0.midX - iconSize / 2 } ?? 0,
                    y: tile.map { $0.midY - iconSize / 2 } ?? 0)
            .opacity(hiddenMember ? 0 : 1)
            if showAppNameBelowIcon {
                TileTitle(name: landing?.folder.name ?? item.name, width: labelWidth)
                    .opacity(isOverFolder || landing != nil ? 0 : 1)
            }
        }
        .padding(8)
        .animation(animation, value: isOverFolder)
    }
}

// MARK: - 文件夹缩放+快速透明度过渡
private struct FolderZoomInModifier: ViewModifier, Animatable {
    var progress: CGFloat

    init(progress: CGFloat) {
        self.progress = max(0.01, progress)
    }

    var animatableData: CGFloat {
        get { progress }
        set { progress = max(0.01, min(1, newValue)) }
    }

    func body(content: Content) -> some View {
        let safe = max(0.01, progress)
        return content
            .scaleEffect(safe)
            .opacity(min(1, safe / 0.9))
    }
}

private struct FolderZoomOutModifier: ViewModifier, Animatable {
    var progress: CGFloat

    init(progress: CGFloat) {
        self.progress = max(0.01, progress)
    }

    var animatableData: CGFloat {
        get { progress }
        set { progress = max(0.01, min(1, newValue)) }
    }

    func body(content: Content) -> some View {
        let safe = max(0.01, progress)
        return content
            .scaleEffect(safe)
            .opacity(max(0, (safe - 0.1) / 0.9))
    }
}

private extension AnyTransition {
    static var scaleWithEarlyOpacity: AnyTransition {
        .asymmetric(
            insertion: .modifier(
                active: FolderZoomInModifier(progress: 0.01),
                identity: FolderZoomInModifier(progress: 1)
            ),
            removal: .modifier(
                active: FolderZoomOutModifier(progress: 0.01),
                identity: FolderZoomOutModifier(progress: 1)
            )
        )
    }
}

func arrowDelta(for keyCode: UInt16) -> (dx: Int, dy: Int)? {
    switch keyCode {
    case 123: return (-1, 0) // left
    case 124: return (1, 0)  // right
    case 126: return (0, -1) // up
    case 125: return (0, 1)  // down
    default: return nil
    }
}
