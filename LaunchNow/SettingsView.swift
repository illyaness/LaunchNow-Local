import SwiftUI
import AppKit
import UniformTypeIdentifiers
import SwiftData

struct SettingsView: View {
    @ObservedObject var appStore: AppStore
    @StateObject private var updater = Updater.shared
    @State private var showResetConfirm = false
    @State private var hideAppSearchText: String = ""
    @State private var showAddHiddenApps: Bool = false
    @State private var pendingHiddenSelections: Set<String> = []

    var body: some View {
        let availableHeight = max(320, (NSScreen.main?.visibleFrame.height ?? 800) - 160)
        let content = settingsContent
        VStack {
            HStack(alignment: .firstTextBaseline) {
                Text(InterfaceText.displayName)
                    .font(.title)
                Text(String(format: NSLocalizedString("VersionLabel", value: "Version %@", comment: ""), getVersion()))
                    .font(.footnote)
                Spacer()
                Button {
                    appStore.isSetting = false
                } label: {
                    Image(systemName: "xmark")
                        .font(.title2.bold())
                        .foregroundStyle(.placeholder)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal)

            ViewThatFits(in: .vertical) {
                content
                ScrollView { content }
                    .frame(idealHeight: availableHeight)
            }
            .frame(minWidth: 460, maxHeight: availableHeight)
        }
        .padding()
    }

    private var settingsContent: some View {
        let hidableApps = appStore.hidableApps(searchText: hideAppSearchText)
        let hiddenApps = hidableApps.filter { appStore.isAppHidden(path: $0.url.path) }
        let addableApps = hidableApps.filter { !appStore.isAppHidden(path: $0.url.path) }
        return VStack {
            if let message = appStore.layoutError {
                Label(message, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 440, alignment: .leading)
            }
            VStack {
                HStack {
                    Text(NSLocalizedString("Style", comment: "Classic Launchpad (Fullscreen)"))
                    Spacer()
                    Toggle(isOn: $appStore.isFullscreenMode) {
                        
                    }
                    .toggleStyle(.switch)
                }
                HStack {
                    Text(NSLocalizedString("ShowAppName", comment: "Show app name"))
                    Spacer()
                    Toggle(isOn: $appStore.showAppNameBelowIcon) {}
                        .toggleStyle(.switch)
                }
                HStack {
                    Text(NSLocalizedString("Gesture", comment: "Gesture"))
                    Spacer()
                    Toggle(isOn: $appStore.isGlobalPinchEnabled) {}
                        .toggleStyle(.switch)
                }
                HStack {
                    Text(NSLocalizedString("MaterialOpacity", comment: "Material opacity"))
                    VStack {
                        Slider(value: $appStore.materialOpacity, in: 0.1...1.0)
                        HStack {
                            Text(NSLocalizedString("Low", comment: "Low"))
                                .font(.footnote)
                            Spacer()
                            Text(NSLocalizedString("High", comment: "High"))
                                .font(.footnote)
                        }
                    }
                }
                HStack {
                    Text(NSLocalizedString("ScrollSensitivity", comment: "Scrolling sensitivity"))
                    VStack {
                        Slider(value: $appStore.scrollSensitivity, in: 0.01...0.99)
                        HStack {
                            Text(NSLocalizedString("Low", comment: "Low"))
                                .font(.footnote)
                            Spacer()
                            Text(NSLocalizedString("High", comment: "High"))
                                .font(.footnote)
                        }
                    }
                }
                dragControls
                HStack {
                    Text(NSLocalizedString("IconSize", comment: "Icon size"))
                    VStack {
                        Slider(value: $appStore.iconScale, in: 0.3...1.2)
                        HStack {
                            Text(NSLocalizedString("Small", comment: "Small"))
                                .font(.footnote)
                            Spacer()
                            Text(NSLocalizedString("Large", comment: "Large"))
                                .font(.footnote)
                        }
                    }
                    Button {
                        appStore.iconScale = 0.8
                    } label: {
                        Text(NSLocalizedString("DefaultSize", comment: "Default size"))
                    }
                }
                HStack {
                    Text(NSLocalizedString("DisplayedLanguage", comment: "Displayed Language"))
                    Spacer()
                    Button {
                        AppDelegate.shared?.requestHideWindow {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Localization")!)
                        }
                    } label: {
                        Text(NSLocalizedString("Language", comment: "Language..."))
                    }
                }
            }
            .padding(.horizontal)
            
            Divider()
            
            VStack(alignment: .leading) {
                HStack {
                    Text(NSLocalizedString("CustomizeScannedFolder", comment: "Customize scanned folder"))
                    Spacer()
                    Button {
                        let panel = NSOpenPanel()
                        panel.canChooseFiles = false
                        panel.canChooseDirectories = true
                        panel.allowsMultipleSelection = true
                        panel.canCreateDirectories = false
                        panel.prompt = NSLocalizedString("Add", comment: "Add")
                        panel.message = NSLocalizedString("AddFolder", comment: "Add folder")
                        if panel.runModal() == .OK {
                            let chosen = panel.urls.map { $0.path }
                            var merged = appStore.customSearchPaths
                            for p in chosen {
                                let expanded = (p as NSString).expandingTildeInPath
                                if !merged.contains(expanded) {
                                    merged.append(expanded)
                                }
                            }
                            appStore.customSearchPaths = merged
                        }
                    } label: {
                        Label(NSLocalizedString("Add", comment: "Add"), systemImage: "plus")
                    }
                    Button {
                        appStore.resetDefaultSearchPaths()
                    } label: {
                        Label(NSLocalizedString("ResetToDefault", comment: "Reset to default"), systemImage: "arrow.uturn.backward")
                    }
                }
                
                // 列表 + 添加按钮
                VStack(alignment: .leading) {
                    if appStore.defaultSearchPaths.isEmpty && appStore.customSearchPaths.isEmpty {
                        Text(NSLocalizedString("NoFolders", comment: "No folders"))
                            .font(.footnote)
                            .foregroundStyle(.tertiary)
                    } else {
                        ScrollView {
                            ForEach(Array(appStore.defaultSearchPaths.enumerated()), id: \.offset) { idx, path in
                                HStack {
                                    Text(InterfaceText.folderLabel(path))
                                        .help(path)
                                        .font(.footnote)
                                        .textSelection(.enabled)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                        .padding(.vertical, 3)
                                    Spacer()
                                    Button(role: .destructive) {
                                        var paths = appStore.defaultSearchPaths
                                        if idx < paths.count { paths.remove(at: idx) }
                                        appStore.defaultSearchPaths = paths
                                    } label: {
                                        Image(systemName: "trash")
                                            .font(.footnote)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            ForEach(Array(appStore.customSearchPaths.enumerated()), id: \.offset) { idx, path in
                                HStack {
                                    Text(InterfaceText.folderLabel(path))
                                        .help(path)
                                        .font(.footnote)
                                        .textSelection(.enabled)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                        .padding(.vertical, 3)
                                    Spacer()
                                    Button(role: .destructive) {
                                        var paths = appStore.customSearchPaths
                                        if idx < paths.count { paths.remove(at: idx) }
                                        appStore.customSearchPaths = paths
                                    } label: {
                                        Image(systemName: "trash")
                                            .font(.footnote)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                        .frame(height: 80)
                        .scrollIndicators(.hidden)
                    }
                }
            }
            .padding(.horizontal)
            
            Divider()
            
            VStack(alignment: .leading) {
                HStack {
                    Text(NSLocalizedString("HiddenApps", comment: "Hide apps from grid"))
                    Spacer()
                    Button {
                        showAddHiddenApps = true
                    } label: {
                        Label(NSLocalizedString("Add", comment: "Add"), systemImage: "plus")
                    }
                    Button {
                        let hiddenApps = appStore.hidableApps(searchText: "")
                            .filter { appStore.isAppHidden(path: $0.url.path) }
                        for app in hiddenApps {
                            appStore.setAppHidden(false, app: app)
                        }
                    } label: {
                        Label(NSLocalizedString("ClearHiddenApps", comment: "Clear hidden apps"), systemImage: "arrow.uturn.backward")
                    }
                }

                if hiddenApps.isEmpty {
                    Text(NSLocalizedString("NoHiddenApps", comment: "No hidden apps"))
                        .font(.footnote)
                        .foregroundStyle(.tertiary)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 6) {
                            ForEach(hiddenApps, id: \.id) { app in
                                HStack(spacing: 10) {
                                    Image(nsImage: app.icon)
                                        .resizable()
                                        .frame(width: 20, height: 20)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(app.name)
                                            .font(.body)
                                        Text(InterfaceText.folderLabel(app.url.deletingLastPathComponent().path))
                                            .help(app.url.path)
                                            .font(.footnote)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }
                                    Spacer()
                                    Button(role: .destructive) {
                                        appStore.setAppHidden(false, app: app)
                                    } label: {
                                        Image(systemName: "trash")
                                            .font(.footnote)
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(.vertical, 3)
                            }
                        }
                        .padding(.vertical, 3)
                    }
                    .scrollIndicators(.hidden)
                    .frame(height: 80)
                }

            }
            .padding(.horizontal)
            .sheet(isPresented: $showAddHiddenApps) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text(NSLocalizedString("AddHiddenApps", value: "Choose apps to hide", comment: "Add hidden apps"))
                            .font(.title)
                        Spacer()
                        .buttonStyle(.plain)
                        Button {
                            showAddHiddenApps = false
                        } label: {
                            Image(systemName: "xmark")
                                .font(.title3.bold())
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }

                    TextField(NSLocalizedString("Search", comment: "Search"), text: $hideAppSearchText)
                        .textFieldStyle(.roundedBorder)

                    if addableApps.isEmpty {
                        Text(NSLocalizedString("NoAppsFound", comment: "No apps found"))
                            .font(.footnote)
                            .foregroundStyle(.tertiary)
                    } else {
                        ScrollView {
                            LazyVStack(spacing: 6) {
                                ForEach(addableApps, id: \.id) { app in
                                    HStack(spacing: 10) {
                                        Image(nsImage: app.icon)
                                            .resizable()
                                            .frame(width: 20, height: 20)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(app.name)
                                                .font(.body)
                                            Text(InterfaceText.folderLabel(app.url.deletingLastPathComponent().path))
                                                .help(app.url.path)
                                                .font(.footnote)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                                .truncationMode(.middle)
                                        }
                                        
                                        Spacer()
                                        
                                        Toggle("", isOn: Binding(
                                            get: { pendingHiddenSelections.contains(app.url.path) },
                                            set: { isOn in
                                                if isOn {
                                                    pendingHiddenSelections.insert(app.url.path)
                                                } else {
                                                    pendingHiddenSelections.remove(app.url.path)
                                                }
                                            }
                                        ))
                                        .labelsHidden()
                                        .toggleStyle(.checkbox)
                                    }
                                }
                            }
                            .padding(.vertical, 3)
                            .padding(.horizontal)
                        }
                        .frame(height: 450)
                        .padding()
                    }
                    
                    HStack {
                        Spacer()
                        Button(NSLocalizedString("Confirm", comment: "Confirm")) {
                            for path in pendingHiddenSelections {
                                if let app = addableApps.first(where: { $0.url.path == path }) {
                                    appStore.setAppHidden(true, app: app)
                                }
                            }
                            pendingHiddenSelections.removeAll()
                            showAddHiddenApps = false
                        }
                        .disabled(pendingHiddenSelections.isEmpty)
                    }
                }
                .padding()
                .padding()
                .onAppear {
                    pendingHiddenSelections.removeAll()
                }
            }
            
            Divider()
            
            HStack {
                Button {
                    exportDataFolder()
                } label: {
                    Label(NSLocalizedString("Export", comment: "Export Data"), systemImage: "square.and.arrow.up")
                }

                Button {
                    importDataFolder()
                } label: {
                    Label(NSLocalizedString("Import", comment: "Import Data"), systemImage: "square.and.arrow.down")
                }
            }
            .padding(.horizontal)
            
            Divider()
            
            HStack {
                Button(NSLocalizedString("CheckUpdates", comment: "Check for Updates")) {
                    Updater.shared.checkForUpdate()
                }
                .alert(updater.alertTitle, isPresented: $updater.showAlert) {
                    if let url = updater.alertURL {
                        Button(NSLocalizedString("Confirm", comment: "Confirm")) {
                            AppDelegate.shared?.requestHideWindow {
                                NSWorkspace.shared.open(url)
                            }
                        }
                        Button(NSLocalizedString("Cancel", comment: "Cancel"), role: .cancel) {}
                    } else {
                        Button(NSLocalizedString("Confirm", comment: "Confirm"), role: .cancel) {}
                    }
                } message: {
                    Text(updater.alertMessage)
                }
                
                Spacer()
                
                Button {
                    appStore.showWelcomeSheet = true
                } label: {
                    Text(NSLocalizedString("ShowWelcome", comment: "Show Introduction"))
                }
                .sheet(isPresented: $appStore.showWelcomeSheet) {
                    WelcomeView(appStore: appStore)
                }
            }
            .padding(.horizontal)

            HStack {
                Button {
                    appStore.refresh()
                } label: {
                    Label(NSLocalizedString("Refresh", comment: "Refresh"), systemImage: "arrow.clockwise")
                }

                Spacer()

                Button {
                    showResetConfirm = true
                } label: {
                    Label(NSLocalizedString("ResetLayout", comment: "Reset Layout"), systemImage: "arrow.counterclockwise")
                        .foregroundStyle(Color.red)
                }
                .alert(NSLocalizedString("ConfirmReset", comment: "Confirm to reset layout?"), isPresented: $showResetConfirm) {
                    Button(NSLocalizedString("Reset", comment: "Reset"), role: .destructive) { appStore.resetLayout() }
                    Button(NSLocalizedString("Cancel", comment: "Cancel"), role: .cancel) {}
                } message: {
                    Text(NSLocalizedString("ResetAlert", comment: "ResetAlert"))
                }
                                
                Button {
                    NSApp.terminate(nil)
                } label: {
                    Label(NSLocalizedString("Quit", comment: "Quit"), systemImage: "xmark.circle")
                        .foregroundStyle(Color.red)
                }
            }
            .padding(.horizontal)
            .padding(.bottom)

        }
    }

    private var dragControls: some View {
        let speed = appStore.dragAnimationSpeed.formatted(.number.precision(.fractionLength(0...2))) + "×"
        let delay = Measurement(value: appStore.reorderDelay, unit: UnitDuration.seconds)
            .formatted(.measurement(width: .abbreviated, usage: .asProvided,
                                    numberFormatStyle: .number.precision(.fractionLength(1))))
        return Grid(alignment: .leading) {
            dragSlider(NSLocalizedString("DragAnimationSpeed", comment: "Drag animation speed"),
                       value: $appStore.dragAnimationSpeed, range: DragSettings.speedRange,
                       step: 0.25, display: speed)
            dragSlider(NSLocalizedString("ReorderDelay", comment: "Wait before icons move aside"),
                       value: $appStore.reorderDelay, range: DragSettings.delayRange,
                       step: 0.1, display: delay)
        }
    }

    private func dragSlider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>,
                            step: Double, display: String) -> some View {
        GridRow {
            Text(title)
                .fixedSize(horizontal: false, vertical: true)
            Slider(value: value, in: range, step: step)
                .frame(minWidth: 120)
                .accessibilityLabel(Text(title))
                .accessibilityValue(Text(display))
            Text(display)
                .monospacedDigit()
                .frame(minWidth: 56, alignment: .trailing)
                .fixedSize()
                .accessibilityHidden(true)
        }
    }

    func getVersion() -> String {
            return Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "未知"
    }

    // MARK: - Layout snapshots
    private func showTransferError(_ text: String) {
        let alert = NSAlert()
        alert.messageText = InterfaceText.displayName
        alert.informativeText = text
        alert.runModal()
    }

    private func chooseFolder(export: Bool) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = export
        panel.allowsMultipleSelection = false
        panel.prompt = NSLocalizedString(export ? "Export" : "Import", comment: "")
        panel.message = export
            ? NSLocalizedString("ChooseExport", value: "Choose a folder for a new layout backup.", comment: "")
            : NSLocalizedString("ChooseImport", value: "Choose an exported folder containing Data.store.", comment: "")
        return panel.runModal() == .OK ? panel.url : nil
    }

    private func saveCurrentLayout() -> Bool {
        guard appStore.saveAllOrder() else {
            showTransferError(appStore.layoutError ?? NSLocalizedString("LayoutSaveFailed", value: "Cannot save the layout.", comment: ""))
            return false
        }
        return true
    }

    private func exportDataFolder() {
        guard let parent = chooseFolder(export: true), saveCurrentLayout() else { return }
        do {
            let source = try LayoutStorage.directory().appendingPathComponent("Data.store")
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyyMMdd_HHmmss_SSS"
            let output = parent.appendingPathComponent(NSLocalizedString("BackupPrefix", value: "LaunchNow_Export", comment: "") + "_" + formatter.string(from: Date()), isDirectory: true)
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: false)
            try LayoutStorage.backupStore(from: source, to: output.appendingPathComponent("Data.store"))
            NSWorkspace.shared.activateFileViewerSelecting([output])
        } catch {
            showTransferError(NSLocalizedString("LayoutExportFailed", value: "Cannot export the layout.", comment: "") + "\n" + InterfaceText.errorDetail(error))
        }
    }

    private func importDataFolder() {
        guard let source = chooseFolder(export: false) else { return }
        do {
            let directory = try LayoutStorage.directory()
            guard source.resolvingSymlinksInPath().standardizedFileURL != directory.resolvingSymlinksInPath().standardizedFileURL else { return }
            let manager = FileManager.default
            let scratch = manager.temporaryDirectory.appendingPathComponent("LaunchNow-import-" + UUID().uuidString)
            try manager.createDirectory(at: scratch, withIntermediateDirectories: false)
            defer { try? manager.removeItem(at: scratch) }
            // 打开副本以免 SwiftData 更改用户提供的备份，绝不替换正在使用的目录。
            let url = scratch.appendingPathComponent("Data.store")
            try LayoutStorage.backupStore(from: source.appendingPathComponent("Data.store"), to: url)
            let backup = try ModelContainer(for: TopItemData.self, PageEntryData.self,
                                            configurations: ModelConfiguration(url: url))
            guard saveCurrentLayout() else { return }
            if !appStore.importLayout(from: backup.mainContext) {
                showTransferError(appStore.layoutError ?? NSLocalizedString("LayoutInvalid", value: "Invalid layout.", comment: ""))
            }
        } catch {
            showTransferError(NSLocalizedString("LayoutImportFailed", value: "Import failed. Your layout is unchanged.", comment: "") + "\n" + InterfaceText.errorDetail(error))
        }
    }
}
