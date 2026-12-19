import Foundation
import SwiftUI
import AppKit
import Observation
import ServiceManagement

enum SettingsModalTab: String, CaseIterable, Identifiable {
    case general = "General"
    case tools = "Tools"
    case menuBar = "Menu Bar"
    var id: String { rawValue }
}

enum FanPreset: String, CaseIterable, Identifiable {
    case auto = "Auto"
    case cool = "Cool"
    case max = "Max"
    var id: String { rawValue }
}

@MainActor
@Observable
final class AppState {
    // Navigation & overlays
    var selectedTab: NavigationTab = .clean {
        didSet {
            guard started, oldValue != selectedTab else { return }
            reconcileTelemetryPowerMode()
        }
    }
    var showingAICleanup: Bool = false
    var showingAboutModal: Bool = false
    var showingSettingsModal: Bool = false
    var showingUpdateModal: Bool = false
    var updateState: AppUpdateState = .idle
    var settingsTab: SettingsModalTab = .general
    var showingNetworkPanel: Bool = false {
        didSet {
            guard started, oldValue != showingNetworkPanel else { return }
            reconcileTelemetryPowerMode()
        }
    }

    // Background update discovery
    private static let dismissedUpdateVersionKey = "mirix.dismissedUpdateBannerVersion"
    private static let backgroundUpdateInitialDelaySeconds: UInt64 = 3
    private static let backgroundUpdateIntervalSeconds: TimeInterval = 6 * 60 * 60 // 6h

    var availableUpdate: AppReleaseInfo? = nil
    var dismissedUpdateBannerVersion: String = UserDefaults.standard.string(
        forKey: AppState.dismissedUpdateVersionKey
    ) ?? "" {
        didSet {
            UserDefaults.standard.set(dismissedUpdateBannerVersion, forKey: Self.dismissedUpdateVersionKey)
        }
    }

    var shouldShowUpdateToast: Bool {
        guard let release = availableUpdate, !showingUpdateModal else { return false }
        return release.version != dismissedUpdateBannerVersion
    }

    private var backgroundUpdateInitialTask: Task<Void, Never>? = nil
    private var backgroundUpdateFetchTask: Task<Void, Never>? = nil
    private var backgroundUpdateFetchID: UUID? = nil
    private var backgroundUpdateTimer: Timer? = nil

    // Preferences
    var moveCachesToTrash: Bool = true
    var showAICleanupMoon: Bool = true
    var hideDockIcon: Bool = false
    var statusIntervalSeconds: Int = 2
    var hasFullDiskAccess: Bool = ShellRunner.hasFullDiskAccess()
    var openAtLogin: Bool = (SMAppService.mainApp.status == .enabled)

    // Animated menu bar icon state
    var menuBarFrameIndex: Int = 0
    var menuBarAnimationPaused: Bool = false {
        didSet {
            guard started, oldValue != menuBarAnimationPaused else { return }
            reconcileMenuBarAnimationTimer()
            reconcileTelemetryPowerMode()
        }
    }
    var menuBarIconFlipped: Bool = false {
        didSet {
            onMenuBarIconUpdated?(currentMenuBarIcon)
        }
    }
    var onMenuBarIconUpdated: ((NSImage) -> Void)? = nil
    private var menuBarTimer: Timer? = nil

    var currentMenuBarIcon: NSImage {
        let frames = menuBarIconFlipped ? MenuBarIconFrames.flippedFrames : MenuBarIconFrames.frames
        return frames[menuBarFrameIndex % frames.count]
    }

    // Network Monitor & Speed Test
    var netProcesses: [NetProcessTraffic] = []
    var speedTestResult: SpeedTestResult? = nil
    var isRunningSpeedTest: Bool = false
    private var prevNetProcTotals: [String: (bin: Double, bout: Double)] = [:]
    private var lastNetProcTime: TimeInterval = 0

    // Quick Tools
    var keepScreenAwake: Bool = false
    var isMicrophoneInUse: Bool = false
    var desktopIconsHidden: Bool = false
    var lowLagEnabled: Bool = false
    var showingQuickToolsMenu: Bool = false
    let cleanScreenController = CleanScreenController()

    // Clean module
    var cleanPhase: CleanPhase = .idle
    var cleanCategories: [CleanCategory] = []

    // AI Cleanup & Care
    var aiIsScanning: Bool = false
    var aiToolCount: Int = 0
    var aiGroups: [AICleanupGroup] = []
    var aiAgeFilterDays: Int = 90
    var aiIsCleaning: Bool = false
    var aiCompletionBanner: String? = nil

    // Apps module
    var appsSubTab: AppsSubTab = .uninstall
    var appsSortOrder: AppSortOrder = .lastUsed
    var appsSortDescending: Bool = false
    var appsSearchText: String = ""
    var isAppSearchVisible: Bool = false
    var installedApps: [InstalledApp] = []
    var isLoadingApps: Bool = false
    var isRemovingApps: Bool = false
    var appUpdates: [AppUpdateItem] = []
    var isLoadingUpdates: Bool = false
    var startupItems: [StartupItem] = []
    var isLoadingStartup: Bool = false
    var appIconCache: [String: NSImage] = [:]
    var appsNotice: AppNotice? = nil
    private var leftoverScanTasks: [String: (token: UUID, task: Task<Void, Never>)] = [:]
    private var appsDataEnrichTask: Task<Void, Never>? = nil

    // Optimize module
    var optimizePhase: OptimizePhase = .idle
    var optimizeTasks: [OptimizeTaskItem] = OptimizeService.defaultTasks()
    var isLoadingOptimizePreview: Bool = false
    private var optimizeGeneration: UInt64 = 0

    // Analyze module
    var analyzeCurrentPath: String = "/"
    var analyzeSidebarMode: AnalyzeSidebarMode = .thisFolder
    var analyzeSelectMode: Bool = false
    var analyzeSelectedPaths: Set<String> = []
    var analyzeEntries: [AnalyzeEntry] = []
    var analyzeTreemapEntries: [AnalyzeEntry] = []
    var analyzeLargestFiles: [AnalyzeEntry] = []
    var analyzeIsLoading: Bool = false
    var analyzeDiskUsed: Int64 = 0
    var analyzeDiskTotal: Int64 = 0
    private var analyzeTask: Task<Void, Never>? = nil
    private var analyzeInFlightPath: String? = nil
    private var analyzeGeneration: UInt64 = 0
    private var appsRefreshGeneration: UInt64 = 0
    private var bluetoothFallbackAccessories: [BatteryAccessory] = []

    // Status module
    var statusSnapshot: StatusSnapshot?
    var smcSnapshot: SMCSnapshot?
    var batteryTelemetry: SmartBatteryTelemetry = SmartBatteryTelemetry()
    var memoryBreakdown: MemoryBreakdown = MemoryBreakdown()
    var wifiDetails: WiFiDetails = WiFiDetails()
    var batteryAccessories: [BatteryAccessory] = []
    var modelIdentifier: String = StatusService.sysctlString("hw.model")
    var osBuildVersion: String = StatusService.sysctlString("kern.osversion")
    var maxCPUTemp: Double = 0
    var maxGPUTemp: Double = 0
    var maxAirflowTemp: Double = 0
    var liveNetRxMBs: Double = 0
    var liveNetTxMBs: Double = 0
    var cpuHistory: [Double] = []
    var gpuHistory: [Double] = []
    var netRxHistory: [Double] = []
    var netTxHistory: [Double] = []
    var memHistory: [Double] = []
    var powerHistory: [Double] = []
    var isPluggedIn: Bool = false
    var adapterWatts: Int = 0
    var selectedFanPreset: FanPreset = .auto
    var fanStatusText: String = "Managed by macOS"
    var isApplyingFan: Bool = false
    var historyStats: CleanHistoryStats = CleanHistoryStats()
    var liveProcesses: [ProcessMetric] = [] {
        didSet { recomputeSortedLiveProcesses() }
    }
    var groupedProcessCount: Int = 0
    var processSortColumn: ProcessSortColumn = .memory {
        didSet { recomputeSortedLiveProcesses() }
    }
    var processSortDescending: Bool = true {
        didSet { recomputeSortedLiveProcesses() }
    }
    var processSearchText: String = "" {
        didSet { recomputeSortedLiveProcesses() }
    }
    var isProcessSearchVisible: Bool = false
    var pinnedProcessNames: Set<String> = [] {
        didSet { recomputeSortedLiveProcesses() }
    }
    private(set) var sortedLiveProcesses: [ProcessMetric] = []
    var inspectedProcess: ProcessDetailSnapshot? = nil
    var menuBarSortByCPU: Bool = false
    @ObservationIgnored private var processIcons: [String: NSImage] = [:]
    @ObservationIgnored private var lastProcessPollTime: TimeInterval = 0
    @ObservationIgnored private var isProcessPollInFlight: Bool = false
    private var fastTelemetryTimer: Timer? = nil
    @ObservationIgnored private var activeFastTelemetryInterval: TimeInterval? = nil
    @ObservationIgnored private let fastTelemetryQueue = DispatchQueue(label: "com.mirix.fast-telemetry", qos: .utility)
    @ObservationIgnored private let fastTelemetryGate = FastTelemetryGate()
    @ObservationIgnored private var lastSmartBatterySampleTime: TimeInterval = 0
    @ObservationIgnored private var lastCoreWLANSampleTime: TimeInterval = 0
    @ObservationIgnored private var lastAccessorySampleTime: TimeInterval = 0
    @ObservationIgnored private var lastBluetoothFallbackSampleTime: TimeInterval = 0
    @ObservationIgnored private var lastNetProcRefreshTime: TimeInterval = 0
    @ObservationIgnored private var lastNetRxBytes: UInt64 = 0
    @ObservationIgnored private var lastNetTxBytes: UInt64 = 0
    @ObservationIgnored private var lastNetSampleTime: TimeInterval = 0

    // UI Visibility & Telemetry Power Mode
    private enum StreamingMode {
        case stopped
        case full
        case lightweightCPU
    }
    private final class FastTelemetryGate: @unchecked Sendable {
        private let lock = NSLock()
        private var inFlight: Bool = false

        func tryBegin() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard !inFlight else { return false }
            inFlight = true
            return true
        }

        func end() {
            lock.lock()
            inFlight = false
            lock.unlock()
        }
    }
    private struct FastTelemetryBatch: Sendable {
        let smc: SMCSnapshot?
        let smartBattery: SmartBatteryTelemetry?
        let powerAdapter: (isPluggedIn: Bool, adapterWatts: Int)?
        let gpuUtilization: Double?
        let memory: MemoryBreakdown
        let network: (rxBytes: UInt64, txBytes: UInt64, ipv4: String, vpnActive: Bool)
        let wifi: WiFiDetails?
        let accessories: [BatteryAccessory]?
        let sampleTime: TimeInterval
        let shouldRefreshNetProcesses: Bool
        let shouldRefreshBluetoothFallback: Bool
    }
    var isMainWindowVisible: Bool = true
    var isMainWindowFocused: Bool = true
    var isMenuBarPanelVisible: Bool = false
    var isAnyUIVisible: Bool { isMainWindowVisible || isMenuBarPanelVisible }
    var needsLiveTelemetry: Bool { isMenuBarPanelVisible || (isMainWindowVisible && (selectedTab == .status || showingNetworkPanel)) }
    private var isTelemetryForeground: Bool { isMenuBarPanelVisible || isMainWindowFocused }
    private var streamingMode: StreamingMode = .stopped
    private var activeStatusIntervalSeconds: Int? = nil
    @ObservationIgnored private var backgroundCPUUsage: Double? = nil

    // Services
    private let cleanService = CleanService()
    private let appsService = AppsService()
    private let optimizeService = OptimizeService()
    private let analyzeService = AnalyzeService()
    private let statusService = StatusService()
    private let appUpdateService = AppUpdateService()
    private var appUpdateTask: Task<Void, Never>? = nil
    private var appUpdateGeneration: Int = 0
    private var activeDownloadRelease: AppReleaseInfo? = nil
    private var navigateObserver: NSObjectProtocol? = nil
    private var started = false
    private var isShutDown: Bool = false

    func startOnLaunch() {
        guard !started else { return }
        started = true
        isShutDown = false

        // Refresh disk capacity immediately
        let cap = analyzeService.diskCapacity()
        analyzeDiskUsed = cap.used
        analyzeDiskTotal = cap.total

        // Start live status stream + 0.5s fast native hardware telemetry timer (gated by UI visibility)
        reconcileTelemetryPowerMode()
        reconcileMenuBarAnimationTimer()
        startBackgroundUpdateChecks()

        // Fetch history stats, public network metadata, and Bluetooth accessories
        Task {
            self.historyStats = await self.statusService.fetchHistoryStats()
        }
        Task {
            if let pub = await StatusService.fetchPublicNetworkInfo() {
                self.wifiDetails.publicIP = pub.ip
                self.wifiDetails.location = pub.location
                self.wifiDetails.countryFlag = pub.flag
                self.wifiDetails.isp = pub.isp
            }
        }
        Task {
            let fallback = await StatusService.fetchBluetoothAccessories()
            self.bluetoothFallbackAccessories = fallback
            if self.batteryAccessories.isEmpty && !fallback.isEmpty {
                self.batteryAccessories = fallback
            }
        }

        // Keep Clean on serene Earth + "Scan your Mac" idle screen on launch (1-to-1 with Mole)

        // Optional automation hook for inspecting screens smoothly
        if let existing = navigateObserver {
            DistributedNotificationCenter.default().removeObserver(existing)
            navigateObserver = nil
        }
        navigateObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("com.mirix.cleaner.navigate"),
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let self, let target = note.object as? String else { return }
            Task { @MainActor in
                self.handleExternalNavigation(target)
            }
        }
    }

    private func handleExternalNavigation(_ target: String) {
        showingAICleanup = false
        showingAboutModal = false
        showingSettingsModal = false
        showingUpdateModal = false
        showingNetworkPanel = false
        showingQuickToolsMenu = false
        inspectedProcess = nil
        switch target {
        case "clean":
            selectedTab = .clean
            cleanPhase = .idle
        case "clean_scan":
            selectedTab = .clean
            Task { await startCleanScan() }
        case "clean_review":
            selectedTab = .clean
            cleanPhase = .reviewing
        case "ai":
            selectedTab = .clean
            openAICleanup()
        case "apps":
            selectedTab = .apps
            appsSubTab = .uninstall
            loadAppsIfNeeded()
        case "apps_updates":
            selectedTab = .apps
            appsSubTab = .updates
            loadUpdatesIfNeeded()
        case "apps_startup":
            selectedTab = .apps
            appsSubTab = .startup
            loadStartupIfNeeded()
        case "apps_expanded":
            selectedTab = .apps
            appsSubTab = .uninstall
            Task {
                if installedApps.isEmpty {
                    await refreshApps()
                }
                if let targetApp = filteredSortedApps.first {
                    if !targetApp.isSelected { toggleAppSelected(targetApp.id) }
                    if !targetApp.isExpanded { toggleAppExpanded(targetApp.id) }
                }
            }
        case "optimize":
            selectedTab = .optimize
            optimizePhase = .idle
        case "analyze":
            selectedTab = .analyze
            analyzeSelectMode = false
            loadAnalyzeIfNeeded()
        case "analyze_select":
            selectedTab = .analyze
            analyzeSelectMode = true
            loadAnalyzeIfNeeded()
        case "status":
            selectedTab = .status
        case "about", "lore":
            showingAboutModal = true
        case "check_updates":
            checkForAppUpdates()
        case "settings":
            settingsTab = .general
            showingSettingsModal = true
        case "settings_tools":
            settingsTab = .tools
            showingSettingsModal = true
        case "settings_menubar":
            settingsTab = .menuBar
            showingSettingsModal = true
        case "network_panel":
            selectedTab = .status
            showingNetworkPanel = true
        case "sort_cpu":
            selectedTab = .status
            toggleProcessSort(.cpu)
        case "process_inspector":
            selectedTab = .status
            if let first = sortedLiveProcesses.first {
                openProcessInspector(for: first)
            }
        case "process_search":
            selectedTab = .status
            isProcessSearchVisible = true
        case "logo_menu":
            showingQuickToolsMenu.toggle()
        case "resize_min":
            if let win = NSApp.windows.first(where: { !$0.className.contains("StatusBar") && $0.canBecomeMain }) {
                win.setContentSize(NSSize(width: 920, height: 610))
            }
        case "resize_mole":
            if let win = NSApp.windows.first(where: { !$0.className.contains("StatusBar") && $0.canBecomeMain }) {
                win.setFrame(NSRect(x: 0, y: 80, width: 1101, height: 864), display: true)
            }
        case "resize_default":
            if let win = NSApp.windows.first(where: { !$0.className.contains("StatusBar") && $0.canBecomeMain }) {
                win.setContentSize(NSSize(width: 1101, height: 864))
            }
        default:
            break
        }
    }

    func shutdown() {
        isShutDown = true
        if let observer = navigateObserver {
            DistributedNotificationCenter.default().removeObserver(observer)
            navigateObserver = nil
        }
        backgroundUpdateInitialTask?.cancel()
        backgroundUpdateInitialTask = nil
        backgroundUpdateFetchID = nil
        backgroundUpdateFetchTask?.cancel()
        backgroundUpdateFetchTask = nil
        backgroundUpdateTimer?.invalidate()
        backgroundUpdateTimer = nil
        menuBarTimer?.invalidate()
        menuBarTimer = nil
        fastTelemetryTimer?.invalidate()
        fastTelemetryTimer = nil
        activeFastTelemetryInterval = nil
        analyzeGeneration &+= 1
        analyzeTask?.cancel()
        analyzeTask = nil
        analyzeService.cancelActiveScan()
        appsRefreshGeneration &+= 1
        appsDataEnrichTask?.cancel()
        appsDataEnrichTask = nil
        for (_, entry) in leftoverScanTasks {
            entry.task.cancel()
        }
        leftoverScanTasks.removeAll()
        statusService.stopStreaming()
        streamingMode = .stopped
        activeStatusIntervalSeconds = nil
        optimizeService.cleanup()
        cleanScreenController.dismiss()
        cancelAppUpdateDownload()
    }

    func toggleHideDesktop() {
        desktopIconsHidden.toggle()
        let val = desktopIconsHidden ? "false" : "true"
        Task {
            _ = await ShellRunner.run(executable: "/usr/bin/defaults", arguments: ["write", "com.apple.finder", "CreateDesktop", "-bool", val], timeoutSeconds: 4)
            _ = await ShellRunner.run(executable: "/usr/bin/killall", arguments: ["Finder"], timeoutSeconds: 4)
        }
    }

    func toggleLowLag() {
        lowLagEnabled.toggle()
    }

    func openProcessInspector(for proc: ProcessMetric) {
        Task {
            let detail = await StatusService.inspectProcessDetail(for: proc)
            withAnimation(.easeOut(duration: 0.16)) {
                self.inspectedProcess = detail
            }
        }
    }

    func togglePinProcess(_ name: String) {
        if pinnedProcessNames.contains(name) {
            pinnedProcessNames.remove(name)
        } else {
            pinnedProcessNames.insert(name)
        }
    }

    func revealProcessInFinder(pid: Int) {
        guard pid > 0, let validPid = pid_t(exactly: pid) else { return }
        if let app = NSRunningApplication(processIdentifier: validPid), let url = app.bundleURL {
            revealProcessInFinder(executablePath: url.path)
            return
        }
        if let path = StatusService.executablePath(pid: validPid) {
            revealProcessInFinder(executablePath: path)
        }
    }

    func revealProcessInFinder(executablePath: String) {
        guard !executablePath.isEmpty, executablePath != "—" else { return }
        if let range = executablePath.range(of: ".app/") {
            let appPath = String(executablePath[..<range.upperBound].dropLast())
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: appPath)])
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: executablePath)])
    }

    func toggleOpenAtLogin() {
        do {
            if openAtLogin {
                try SMAppService.mainApp.unregister()
                openAtLogin = false
            } else {
                try SMAppService.mainApp.register()
                openAtLogin = true
            }
        } catch {
            openAtLogin = (SMAppService.mainApp.status == .enabled)
        }
    }

    func ejectExternalVolumes() {
        let ws = NSWorkspace.shared
        guard let urls = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: [.volumeIsRemovableKey, .volumeIsInternalKey],
            options: [.skipHiddenVolumes]
        ) else { return }
        for url in urls {
            if let rv = try? url.resourceValues(forKeys: [.volumeIsRemovableKey, .volumeIsInternalKey]),
               (rv.volumeIsRemovable == true || rv.volumeIsInternal == false) {
                try? ws.unmountAndEjectDevice(at: url)
            }
        }
    }

    func toggleHideDockIcon() {
        hideDockIcon.toggle()
        NSApp.setActivationPolicy(hideDockIcon ? .accessory : .regular)
    }

    func refreshNetProcesses() async {
        let now = ProcessInfo.processInfo.systemUptime
        let dt = lastNetProcTime > 0 ? max(0.5, now - lastNetProcTime) : 1.0
        let res = await StatusService.fetchNetworkProcesses(previousTotals: prevNetProcTotals, dtSeconds: dt)
        prevNetProcTotals = res.totals
        lastNetProcTime = now
        netProcesses = res.items
    }

    func runNetworkSpeedTest() async {
        guard !isRunningSpeedTest else { return }
        isRunningSpeedTest = true
        speedTestResult = await StatusService.runNetworkSpeedTest()
        isRunningSpeedTest = false
    }

    func reconcileMenuBarAnimationTimer() {
        if menuBarAnimationPaused {
            menuBarTimer?.invalidate()
            menuBarTimer = nil
            return
        }
        guard menuBarTimer == nil else { return }
        var tick = 0
        let timer = Timer.scheduledTimer(withTimeInterval: 0.14, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.menuBarAnimationPaused else { return }
                tick += 1
                let cpu: Double = self.needsLiveTelemetry
                    ? (self.statusSnapshot?.cpu?.usage ?? self.backgroundCPUUsage ?? 10.0)
                    : (self.backgroundCPUUsage ?? self.statusSnapshot?.cpu?.usage ?? 10.0)
                // Calm smooth glide at idle (~3.5 fps), brisk energetic glide under load (~7 fps)
                let frameStride = cpu > 35.0 ? 1 : 2
                if tick % frameStride == 0 {
                    self.menuBarFrameIndex = (self.menuBarFrameIndex + 1) % MenuBarIconFrames.frameCount
                    self.onMenuBarIconUpdated?(self.currentMenuBarIcon)
                }
            }
        }
        timer.tolerance = 0.03
        menuBarTimer = timer
    }

    // MARK: - Clean Actions

    var totalCleanBytes: Int64 {
        cleanCategories.reduce(0) { $0 + $1.totalBytes }
    }

    var totalCleanItemsCount: Int {
        cleanCategories.reduce(0) { $0 + $1.items.count }
    }

    var selectedCleanBytes: Int64 {
        cleanCategories.reduce(0) { $0 + $1.selectedBytes }
    }

    var selectedCleanItemsCount: Int {
        cleanCategories.reduce(0) { $0 + $1.selectedCount }
    }

    func startCleanScan() async {
        if case .scanning = cleanPhase { return }
        if case .cleaning = cleanPhase { return }
        cleanPhase = .scanning(currentCategory: "Scanning caches...", bytesFound: 0, itemsFound: 0)
        let results = await cleanService.scanAllCategories { [weak self] category, bytes, count in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if case .scanning = self.cleanPhase {
                    self.cleanPhase = .scanning(currentCategory: category, bytesFound: bytes, itemsFound: count)
                }
            }
        }
        cleanCategories = results
        cleanPhase = .found
    }

    func toggleCleanCategory(_ categoryID: String) {
        guard let idx = cleanCategories.firstIndex(where: { $0.id == categoryID }) else { return }
        let nextState = !cleanCategories[idx].allSelected
        for i in cleanCategories[idx].items.indices {
            cleanCategories[idx].items[i].isSelected = nextState
        }
    }

    func toggleCleanItem(categoryID: String, itemID: UUID) {
        guard let cIdx = cleanCategories.firstIndex(where: { $0.id == categoryID }),
              let iIdx = cleanCategories[cIdx].items.firstIndex(where: { $0.id == itemID }) else { return }
        cleanCategories[cIdx].items[iIdx].isSelected.toggle()
    }

    func toggleCleanCategoryExpanded(_ categoryID: String) {
        guard let idx = cleanCategories.firstIndex(where: { $0.id == categoryID }) else { return }
        cleanCategories[idx].isExpanded.toggle()
    }

    func runCleanSelected() async {
        if case .cleaning = cleanPhase { return }
        if case .scanning = cleanPhase { return }
        let selected = cleanCategories.flatMap { $0.items.filter(\.isSelected) }
        guard !selected.isEmpty else { return }

        cleanPhase = .cleaning(currentItem: selected[0].name, progress: 0)
        let result = await cleanService.executeClean(
            categories: cleanCategories,
            moveToTrash: moveCachesToTrash
        ) { [weak self] name, progress in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if case .cleaning = self.cleanPhase {
                    self.cleanPhase = .cleaning(currentItem: name, progress: progress)
                }
            }
        }

        // Remove cleaned items from categories (lstat-based so symlinks are handled accurately)
        let removedPaths = Set(selected.map(\.path))
        for idx in cleanCategories.indices {
            cleanCategories[idx].items.removeAll { removedPaths.contains($0.path) && !AppsService.pathExists($0.path) }
        }
        cleanCategories.removeAll { $0.items.isEmpty }

        if result.freedBytes > 0 {
            recordCleaned(bytes: result.freedBytes)
        }
        cleanPhase = .completed(freedBytes: result.freedBytes, removedItems: result.removedCount)
    }

    // MARK: - AI Cleanup & Care

    var aiTotalBytes: Int64 {
        aiGroups.reduce(0) { $0 + $1.totalBytes }
    }

    var aiSelectedBytes: Int64 {
        aiGroups.reduce(0) { $0 + $1.selectedBytes }
    }

    var aiSelectedGroupCount: Int {
        aiGroups.filter { $0.selectedCount > 0 }.count
    }

    func openAICleanup() {
        aiCompletionBanner = nil
        showingAICleanup = true
        if aiGroups.isEmpty {
            Task { await scanAICleanup() }
        }
    }

    func scanAICleanup() async {
        aiIsScanning = true
        let result = await cleanService.scanAICleanup(olderThanDays: aiAgeFilterDays)
        aiToolCount = result.toolCount
        aiGroups = result.groups
        aiIsScanning = false
    }

    func toggleAIGroup(_ groupID: String) {
        guard let idx = aiGroups.firstIndex(where: { $0.id == groupID }) else { return }
        let target = !aiGroups[idx].isSelected
        for i in aiGroups[idx].entries.indices {
            aiGroups[idx].entries[i].isSelected = target
        }
    }

    func toggleAIEntry(groupID: String, entryID: UUID) {
        guard let gIdx = aiGroups.firstIndex(where: { $0.id == groupID }),
              let eIdx = aiGroups[gIdx].entries.firstIndex(where: { $0.id == entryID }) else { return }
        aiGroups[gIdx].entries[eIdx].isSelected.toggle()
    }

    func toggleAIGroupExpanded(_ groupID: String) {
        guard let idx = aiGroups.firstIndex(where: { $0.id == groupID }) else { return }
        aiGroups[idx].isExpanded.toggle()
    }

    func cleanSelectedAI() async {
        guard !aiIsCleaning, !aiIsScanning else { return }
        let targets: [(name: String, path: String, sizeBytes: Int64)] = aiGroups.flatMap { group in
            group.entries.filter(\.isSelected).map { ($0.name, $0.path, $0.sizeBytes) }
        }
        guard !targets.isEmpty else { return }
        aiIsCleaning = true
        let res = await cleanService.cleanPaths(targets, moveToTrash: true) { _, _ in }
        recordCleaned(bytes: res.freedBytes)
        aiIsCleaning = false
        aiCompletionBanner = "Cleaned \(ByteFormatter.format(res.freedBytes)) across \(res.removedCount) items"
        await scanAICleanup()
    }

    // MARK: - Apps Module

    var filteredSortedApps: [InstalledApp] {
        var list = installedApps
        let query = appsSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !query.isEmpty {
            list = list.filter {
                $0.name.localizedCaseInsensitiveContains(query) ||
                $0.bundleID.localizedCaseInsensitiveContains(query)
            }
        }
        list.sort { a, b in
            let asc: Bool
            switch appsSortOrder {
            case .name:
                asc = a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
            case .size:
                asc = a.appSizeBytes < b.appSizeBytes
            case .lastUsed:
                // Running apps always sort as most recently active
                let da = a.isRunning ? Date.distantFuture : (a.lastUsedDate ?? .distantPast)
                let db = b.isRunning ? Date.distantFuture : (b.lastUsedDate ?? .distantPast)
                asc = da < db
            case .installed:
                asc = (a.installedDate ?? .distantPast) < (b.installedDate ?? .distantPast)
            }
            return appsSortDescending ? !asc : asc
        }
        return list
    }

    var selectedApps: [InstalledApp] {
        installedApps.filter(\.isSelected)
    }

    var totalInstalledAppsBytes: Int64 {
        installedApps.reduce(0) { $0 + $1.appSizeBytes }
    }

    var selectedAppsTotalRemovalBytes: Int64 {
        selectedApps.reduce(0) { $0 + $1.selectedRemovalBytes }
    }

    var selectedAppsMoreToReviewPersonalBytes: Int64 {
        selectedApps.reduce(0) { sum, app in
            sum + app.leftovers
                .filter { $0.moleSection == .personalKept && !$0.isSelected }
                .reduce(0) { $0 + $1.sizeBytes }
        }
    }

    var selectedAppsHasUnselectedPersonalData: Bool {
        selectedApps.contains { app in
            app.leftovers.contains { $0.moleSection == .personalKept && !$0.isSelected }
        }
    }

    func loadAppsIfNeeded() {
        if installedApps.isEmpty && !isLoadingApps {
            Task { await refreshApps() }
        }
    }

    func refreshApps() async {
        guard !isLoadingApps, !isRemovingApps else { return }
        isLoadingApps = true
        appsRefreshGeneration &+= 1
        let gen = appsRefreshGeneration
        appsDataEnrichTask?.cancel()
        appsDataEnrichTask = nil
        for (_, entry) in leftoverScanTasks {
            entry.task.cancel()
        }
        leftoverScanTasks.removeAll()
        let apps = await appsService.scanInstalledApps()
        guard !isRemovingApps, appsRefreshGeneration == gen else {
            isLoadingApps = false
            return
        }
        for app in apps where appIconCache[app.path] == nil {
            appIconCache[app.path] = NSWorkspace.shared.icon(forFile: app.path)
        }
        installedApps = apps
        isLoadingApps = false

        // Non-blocking Phase 2: populate "X GB data" subtitles after list is already interactive
        let snapshotApps = apps
        appsDataEnrichTask = Task { [weak self] in
            guard let self else { return }
            let dataSizes = await self.appsService.enrichAppDataSizes(for: snapshotApps)
            guard !Task.isCancelled, !self.isRemovingApps, self.appsRefreshGeneration == gen else { return }
            for (appID, bytes) in dataSizes {
                guard let i = self.installedApps.firstIndex(where: { $0.id == appID }) else { continue }
                let cur = self.installedApps[i]
                self.installedApps[i] = InstalledApp(
                    id: cur.id,
                    name: cur.name,
                    bundleID: cur.bundleID,
                    version: cur.version,
                    path: cur.path,
                    appSizeBytes: cur.appSizeBytes,
                    dataSizeBytes: bytes,
                    lastUsedDate: cur.lastUsedDate,
                    installedDate: cur.installedDate,
                    isRunning: cur.isRunning,
                    isMenuBarApp: cur.isMenuBarApp,
                    isHomebrewCask: cur.isHomebrewCask,
                    isAppStore: cur.isAppStore,
                    moUninstallName: cur.moUninstallName,
                    moleVerifiedTarget: cur.moleVerifiedTarget,
                    leftovers: cur.leftovers,
                    leftoversScanned: cur.leftoversScanned,
                    isSelected: cur.isSelected,
                    isExpanded: cur.isExpanded
                )
            }
        }
    }

    func icon(forAppPath path: String) -> NSImage {
        if let cached = appIconCache[path] { return cached }
        let img = NSWorkspace.shared.icon(forFile: path)
        appIconCache[path] = img
        return img
    }

    func ensureLeftoversScanned(for appID: String) async {
        guard let idx = installedApps.firstIndex(where: { $0.id == appID }) else { return }
        if installedApps[idx].leftoversScanned { return }
        if let existing = leftoverScanTasks[appID] {
            await existing.task.value
            return
        }
        let gen = appsRefreshGeneration
        let token = UUID()
        let app = installedApps[idx]
        let task = Task { [weak self] in
            defer {
                if let self, self.leftoverScanTasks[appID]?.token == token {
                    self.leftoverScanTasks.removeValue(forKey: appID)
                }
            }
            guard let self else { return }
            let scan = await self.appsService.scanLeftovers(for: app)
            guard !Task.isCancelled, self.appsRefreshGeneration == gen else { return }
            if let i = self.installedApps.firstIndex(where: { $0.id == appID }) {
                self.installedApps[i].leftovers = scan.items
                self.installedApps[i].moleVerifiedTarget = scan.verifiedTarget
                self.installedApps[i].leftoversScanned = true
            }
        }
        leftoverScanTasks[appID] = (token: token, task: task)
        await task.value
    }

    func toggleAppExpanded(_ appID: String) {
        guard let idx = installedApps.firstIndex(where: { $0.id == appID }) else { return }
        installedApps[idx].isExpanded.toggle()
        if installedApps[idx].isExpanded && !installedApps[idx].leftoversScanned {
            Task { await ensureLeftoversScanned(for: appID) }
        }
    }

    func toggleAppSelected(_ appID: String) {
        guard !isRemovingApps, !isLoadingApps else { return }
        guard let idx = installedApps.firstIndex(where: { $0.id == appID }) else { return }
        installedApps[idx].isSelected.toggle()
        if installedApps[idx].isSelected && !installedApps[idx].leftoversScanned {
            Task { await ensureLeftoversScanned(for: appID) }
        }
    }

    func toggleAppLeftover(appID: String, leftoverID: UUID) {
        guard !isRemovingApps, !isLoadingApps else { return }
        guard let aIdx = installedApps.firstIndex(where: { $0.id == appID }),
              let lIdx = installedApps[aIdx].leftovers.firstIndex(where: { $0.id == leftoverID }) else { return }
        let item = installedApps[aIdx].leftovers[lIdx]
        if item.moleSection.isReviewOnly { return }
        installedApps[aIdx].leftovers[lIdx].isSelected.toggle()
    }

    func selectAllUserDataForSelectedApps() {
        guard !isRemovingApps, !isLoadingApps else { return }
        for i in installedApps.indices where installedApps[i].isSelected {
            for j in installedApps[i].leftovers.indices where installedApps[i].leftovers[j].moleSection.isPersonalData {
                installedApps[i].leftovers[j].isSelected = true
            }
        }
    }

    func clearAppSelection() {
        guard !isRemovingApps, !isLoadingApps else { return }
        for i in installedApps.indices {
            installedApps[i].isSelected = false
        }
    }

    func removeSelectedApps() async {
        guard !isRemovingApps, !isLoadingApps else { return }
        let initialIDs = selectedApps.map(\.id)
        guard !initialIDs.isEmpty else { return }
        let initialIDSet = Set(initialIDs)
        isRemovingApps = true
        appsDataEnrichTask?.cancel()
        appsDataEnrichTask = nil
        appsNotice = nil
        defer { isRemovingApps = false }

        // Ensure native leftover discovery finishes for every originally selected app before uninstalling.
        for appID in initialIDs {
            await ensureLeftoversScanned(for: appID)
        }

        appsRefreshGeneration &+= 1
        let targets = installedApps.filter { initialIDSet.contains($0.id) && $0.isSelected }
        guard !targets.isEmpty else { return }

        let res = await appsService.uninstallApps(targets)
        let targetIDs = Set(targets.map(\.id))
        installedApps.removeAll { targetIDs.contains($0.id) && !AppsService.pathExists($0.path) }
        // Prune removed leftover rows from any remaining apps (e.g. when user unchecked the .app itself).
        for idx in installedApps.indices where targetIDs.contains(installedApps[idx].id) {
            installedApps[idx].leftovers.removeAll {
                $0.kind != .application && !AppsService.pathExists($0.path)
            }
            if !res.cancelled && res.failedApps.isEmpty {
                installedApps[idx].isSelected = false
            }
        }

        if res.removedCount > 0 || res.freedBytes > 0 {
            recordUninstalled(count: res.removedCount, freedBytes: res.freedBytes)
        }

        if res.cancelled {
            if res.removedCount > 0 {
                let verb = res.usedAdminRemoval ? "Removed" : "Moved"
                let suffix = res.usedAdminRemoval ? "" : " to Trash"
                appsNotice = AppNotice(
                    message: "\(verb) \(res.removedCount) app(s) and \(ByteFormatter.format(res.freedBytes))\(suffix) before cancellation",
                    severity: .warning
                )
            } else if res.freedBytes > 0 {
                let msg = res.usedAdminRemoval
                    ? "Removed \(ByteFormatter.format(res.freedBytes)) before cancellation"
                    : "Moved \(ByteFormatter.format(res.freedBytes)) to Trash before cancellation"
                appsNotice = AppNotice(message: msg, severity: .warning)
            } else {
                appsNotice = AppNotice(message: "Uninstall cancelled", severity: .warning)
            }
        } else if !res.failedApps.isEmpty {
            let first = res.failedApps[0]
            let moreSuffix = res.failedApps.count > 1 ? " (+\(res.failedApps.count - 1) more)" : ""
            if res.removedCount > 0 {
                appsNotice = AppNotice(
                    message: "Removed \(res.removedCount) app(s) (\(ByteFormatter.format(res.freedBytes))); \(first.name): \(first.reason)\(moreSuffix)",
                    severity: .warning
                )
            } else {
                appsNotice = AppNotice(
                    message: "Failed to uninstall \(first.name): \(first.reason)\(moreSuffix)",
                    severity: .error
                )
            }
        } else if res.removedCount > 0 {
            let msg = res.usedAdminRemoval
                ? "Removed \(res.removedCount) app(s) and freed \(ByteFormatter.format(res.freedBytes))"
                : "Moved \(res.removedCount) app(s) and \(ByteFormatter.format(res.freedBytes)) to Trash"
            appsNotice = AppNotice(message: msg, severity: .success)
        } else if res.freedBytes > 0 {
            let msg = res.usedAdminRemoval
                ? "Removed \(ByteFormatter.format(res.freedBytes)) of app leftovers"
                : "Moved \(ByteFormatter.format(res.freedBytes)) of app leftovers to Trash"
            appsNotice = AppNotice(message: msg, severity: .success)
        } else {
            appsNotice = AppNotice(message: "No files were removed", severity: .warning)
        }
    }

    func loadUpdatesIfNeeded() {
        if appUpdates.isEmpty && !isLoadingUpdates {
            Task { await refreshUpdates() }
        }
    }

    func refreshUpdates() async {
        isLoadingUpdates = true
        appUpdates = await appsService.checkHomebrewUpdates()
        isLoadingUpdates = false
    }

    func upgradeAppUpdate(_ id: String) async {
        guard let idx = appUpdates.firstIndex(where: { $0.id == id }) else { return }
        appUpdates[idx].isUpdating = true
        let ok = await appsService.upgradeCask(token: appUpdates[idx].token)
        if let i = appUpdates.firstIndex(where: { $0.id == id }) {
            appUpdates[i].isUpdating = false
            appUpdates[i].isUpdated = ok
        }
    }

    func loadStartupIfNeeded() {
        if startupItems.isEmpty && !isLoadingStartup {
            Task { await refreshStartup() }
        }
    }

    func refreshStartup() async {
        isLoadingStartup = true
        startupItems = await appsService.scanStartupItems()
        isLoadingStartup = false
    }

    func toggleStartup(_ id: String) async {
        guard let idx = startupItems.firstIndex(where: { $0.id == id }) else { return }
        let targetEnable = !startupItems[idx].isRunning
        let ok = await appsService.toggleStartupItem(startupItems[idx], enable: targetEnable)
        if ok, let i = startupItems.firstIndex(where: { $0.id == id }) {
            startupItems[i].isRunning = targetEnable
        }
    }

    // MARK: - Optimize Module

    func toggleOptimizeTask(_ id: String) {
        guard let idx = optimizeTasks.firstIndex(where: { $0.id == id }) else { return }
        optimizeTasks[idx].isSelected.toggle()
    }

    func runOptimize() async {
        if case .running = optimizePhase { return }
        optimizeGeneration &+= 1
        isLoadingOptimizePreview = false
        let total = max(optimizeTasks.count, 1)
        optimizePhase = .running(currentTask: "Preparing maintenance tasks...", completed: 0, total: total)
        let result = await optimizeService.runOptimize(tasks: optimizeTasks, dryRun: false) { [weak self] section, step in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if case .running = self.optimizePhase {
                    self.optimizePhase = .running(currentTask: section, completed: min(step, total), total: total)
                }
            }
        }
        optimizeTasks = result.tasks
        let succeeded = result.tasks.filter {
            if case .succeeded = $0.status { return true }
            return false
        }.count
        if succeeded > 0 {
            recordOptimized(count: succeeded)
        }
        optimizePhase = .completed(
            completedCount: succeeded,
            summary: result.summary
        )
    }

    func previewOptimizeTasks() async {
        if case .running = optimizePhase { return }
        guard !isLoadingOptimizePreview else { return }
        optimizeGeneration &+= 1
        let gen = optimizeGeneration
        optimizePhase = .reviewing
        isLoadingOptimizePreview = true
        defer {
            if optimizeGeneration == gen {
                isLoadingOptimizePreview = false
            }
        }
        let result = await optimizeService.runOptimize(tasks: optimizeTasks, dryRun: true) { _, _ in }
        guard optimizeGeneration == gen else { return }
        if !result.tasks.isEmpty {
            optimizeTasks = result.tasks
        }
    }

    func toggleKeepAwake() {
        keepScreenAwake.toggle()
        optimizeService.setKeepAwake(keepScreenAwake)
    }

    func triggerCleanScreen() {
        cleanScreenController.show()
    }

    // MARK: - Analyze Module

    var analyzeTotalEntriesBytes: Int64 {
        analyzeEntries.reduce(0) { $0 + $1.size }
    }

    func loadAnalyzeIfNeeded() {
        if analyzeEntries.isEmpty && !analyzeIsLoading && analyzeInFlightPath != analyzeCurrentPath {
            Task { await analyzePath(analyzeCurrentPath, forceRefresh: false) }
        }
    }

    func analyzePath(_ path: String, forceRefresh: Bool = false) async {
        let previousPath = analyzeCurrentPath
        analyzeCurrentPath = path
        let cap = analyzeService.diskCapacity()
        analyzeDiskUsed = cap.used
        analyzeDiskTotal = cap.total

        // Instant (<1 ms) synchronous cache hit from in-memory DiskTreeIndex with zero UI flash
        if !forceRefresh {
            if path == "/", let cached = analyzeService.cachedWholeDiskSnapshot() {
                analyzeGeneration &+= 1
                analyzeTask?.cancel()
                analyzeTask = nil
                analyzeService.cancelActiveScan()
                analyzeInFlightPath = nil
                analyzeEntries = cached.sidebarEntries
                analyzeTreemapEntries = cached.treemapEntries
                analyzeLargestFiles = cached.largeFiles
                analyzeSelectedPaths.removeAll()
                analyzeIsLoading = false
                return
            } else if path != "/", let cached = analyzeService.cachedFolderSnapshot(for: path) {
                analyzeGeneration &+= 1
                analyzeTask?.cancel()
                analyzeTask = nil
                analyzeService.cancelActiveScan()
                analyzeInFlightPath = nil
                analyzeEntries = cached.entries
                analyzeTreemapEntries = cached.entries
                analyzeLargestFiles = cached.largeFiles
                analyzeSelectedPaths.removeAll()
                analyzeIsLoading = false
                return
            }
        }

        if analyzeInFlightPath == path && !forceRefresh {
            return
        }

        analyzeGeneration &+= 1
        let gen = analyzeGeneration
        analyzeTask?.cancel()
        analyzeService.cancelActiveScan()
        analyzeInFlightPath = path
        analyzeIsLoading = true
        if forceRefresh || previousPath != path {
            analyzeEntries = []
            analyzeTreemapEntries = []
            analyzeLargestFiles = []
            analyzeSelectedPaths.removeAll()
        }

        let task = Task { [weak self] in
            guard let self else { return }
            if path == "/" {
                let res = await self.analyzeService.analyzeWholeDisk(forceRefresh: forceRefresh) { [weak self] snap in
                    Task { @MainActor [weak self] in
                        guard let self,
                              self.analyzeGeneration == gen,
                              self.analyzeCurrentPath == path,
                              self.analyzeInFlightPath == path else { return }
                        self.analyzeEntries = snap.sidebarEntries
                        self.analyzeTreemapEntries = snap.treemapEntries
                        self.analyzeLargestFiles = snap.largeFiles
                    }
                }
                guard !Task.isCancelled, self.analyzeGeneration == gen, self.analyzeCurrentPath == path else { return }
                self.analyzeEntries = res.sidebarEntries
                self.analyzeTreemapEntries = res.treemapEntries
                self.analyzeLargestFiles = res.largeFiles
            } else {
                let res = await self.analyzeService.analyzeFolder(path: path, forceRefresh: forceRefresh) { [weak self] snap in
                    Task { @MainActor [weak self] in
                        guard let self,
                              self.analyzeGeneration == gen,
                              self.analyzeCurrentPath == path,
                              self.analyzeInFlightPath == path else { return }
                        self.analyzeEntries = snap.entries
                        self.analyzeTreemapEntries = snap.entries
                        self.analyzeLargestFiles = snap.largeFiles
                    }
                }
                guard !Task.isCancelled, self.analyzeGeneration == gen, self.analyzeCurrentPath == path else { return }
                self.analyzeEntries = res.entries
                self.analyzeTreemapEntries = res.entries
                self.analyzeLargestFiles = res.largeFiles
            }
            if self.analyzeGeneration == gen && self.analyzeInFlightPath == path {
                self.analyzeInFlightPath = nil
                self.analyzeIsLoading = false
            }
        }
        analyzeTask = task
        await task.value
    }

    func trashAnalyzeEntry(_ entry: AnalyzeEntry) async {
        let ok = ShellRunner.removeItem(atPath: entry.path, moveToTrash: true)
        if ok {
            analyzeService.notifyEntryTrashed(path: entry.path, size: entry.size)
            analyzeSelectedPaths.remove(entry.path)
            if analyzeCurrentPath == "/", let updated = analyzeService.cachedWholeDiskSnapshot() {
                analyzeEntries = updated.sidebarEntries
                analyzeTreemapEntries = updated.treemapEntries
                analyzeLargestFiles = updated.largeFiles
            } else if analyzeCurrentPath != "/", let updated = analyzeService.cachedFolderSnapshot(for: analyzeCurrentPath) {
                analyzeEntries = updated.entries
                analyzeTreemapEntries = updated.entries
                analyzeLargestFiles = updated.largeFiles
            } else {
                let prefix = entry.path + "/"
                analyzeEntries.removeAll { $0.path == entry.path || $0.path.hasPrefix(prefix) }
                analyzeTreemapEntries.removeAll { $0.path == entry.path || $0.path.hasPrefix(prefix) }
                analyzeLargestFiles.removeAll { $0.path == entry.path || $0.path.hasPrefix(prefix) }
            }
            recordCleaned(bytes: entry.size)
        }
    }

    func toggleAnalyzeSelection(_ path: String) {
        if analyzeSelectedPaths.contains(path) {
            analyzeSelectedPaths.remove(path)
        } else {
            analyzeSelectedPaths.insert(path)
        }
    }

    var analyzeSelectedTotalBytes: Int64 {
        let all = analyzeTreemapEntries + analyzeEntries + analyzeLargestFiles
        var seen = Set<String>()
        var sum: Int64 = 0
        for e in all where analyzeSelectedPaths.contains(e.path) && !seen.contains(e.path) {
            seen.insert(e.path)
            sum += e.size
        }
        return sum
    }

    func trashSelectedAnalyzeEntries() async {
        let targets = Array(analyzeSelectedPaths)
        let all = analyzeTreemapEntries + analyzeEntries + analyzeLargestFiles
        for path in targets {
            if let entry = all.first(where: { $0.path == path }) {
                await trashAnalyzeEntry(entry)
            }
        }
        analyzeSelectedPaths.removeAll()
        analyzeSelectMode = false
    }

    // MARK: - Status Module

    func setMainWindowVisible(_ visible: Bool) {
        updateWindowActivity(visible: visible, focused: visible)
    }

    func updateWindowActivity(visible: Bool, focused: Bool, releaseAnalyzeCache: Bool = false) {
        let resolvedFocused = visible && focused
        let stateChanged = isMainWindowVisible != visible || isMainWindowFocused != resolvedFocused

        if releaseAnalyzeCache {
            analyzeService.releaseCachedTrees()
        }

        guard stateChanged else { return }

        isMainWindowVisible = visible
        isMainWindowFocused = resolvedFocused

        if started {
            reconcileTelemetryPowerMode()
        }
    }

    func setMenuBarPanelVisible(_ visible: Bool) {
        guard isMenuBarPanelVisible != visible else { return }
        isMenuBarPanelVisible = visible
        if started {
            reconcileTelemetryPowerMode()
        }
    }

    func startStatusStream() {
        reconcileTelemetryPowerMode(forceRestartFull: true)
    }

    private func reconcileTelemetryPowerMode(forceRestartFull: Bool = false) {
        guard !isShutDown else { return }
        if needsLiveTelemetry {
            let targetStatusInterval = isTelemetryForeground
                ? statusIntervalSeconds
                : max(statusIntervalSeconds, 4)
            let needsFullStream = forceRestartFull
                || streamingMode != .full
                || activeStatusIntervalSeconds != targetStatusInterval
            if needsFullStream {
                streamingMode = .full
                activeStatusIntervalSeconds = targetStatusInterval
                statusService.startStreaming(intervalSeconds: targetStatusInterval) { [weak self] snapshot in
                    Task { @MainActor [weak self] in
                        self?.ingestStatusSnapshot(snapshot)
                    }
                }
            }

            let targetFastInterval: TimeInterval = isTelemetryForeground ? 1.0 : 2.5
            let targetTolerance: TimeInterval = isTelemetryForeground ? 0.15 : 0.4
            if fastTelemetryTimer == nil || activeFastTelemetryInterval != targetFastInterval {
                startFastTelemetryLoop(interval: targetFastInterval, tolerance: targetTolerance)
            }
        } else {
            fastTelemetryTimer?.invalidate()
            fastTelemetryTimer = nil
            activeFastTelemetryInterval = nil
            if menuBarAnimationPaused {
                if streamingMode != .stopped {
                    statusService.stopStreaming()
                    streamingMode = .stopped
                    activeStatusIntervalSeconds = nil
                }
            } else if streamingMode != .lightweightCPU {
                streamingMode = .lightweightCPU
                activeStatusIntervalSeconds = nil
                statusService.startLightweightCPUStreaming(intervalSeconds: 4) { [weak self] cpuUsage in
                    Task { @MainActor [weak self] in
                        self?.applyLightweightBackgroundCPU(cpuUsage)
                    }
                }
            }
        }
    }

    private func applyLightweightBackgroundCPU(_ cpuUsage: Double) {
        guard !isShutDown, !needsLiveTelemetry, !menuBarAnimationPaused else { return }
        backgroundCPUUsage = cpuUsage
    }

    /// Focus-aware native IOKit / Mach / BSD telemetry loop executed off `@MainActor` on a utility queue.
    private func startFastTelemetryLoop(interval: TimeInterval, tolerance: TimeInterval) {
        let wasStopped = (fastTelemetryTimer == nil)
        fastTelemetryTimer?.invalidate()
        activeFastTelemetryInterval = interval
        if wasStopped {
            dispatchFastTelemetrySample()
        }
        let timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.isShutDown, self.needsLiveTelemetry else { return }
                self.dispatchFastTelemetrySample()
            }
        }
        timer.tolerance = tolerance
        fastTelemetryTimer = timer
    }

    private func dispatchFastTelemetrySample() {
        guard !isShutDown, needsLiveTelemetry else { return }
        guard fastTelemetryGate.tryBegin() else { return }

        let now = ProcessInfo.processInfo.systemUptime
        let shouldSampleBattery = lastSmartBatterySampleTime == 0 || (now - lastSmartBatterySampleTime) >= 1.0
        let shouldSampleWiFi = lastCoreWLANSampleTime == 0 || (now - lastCoreWLANSampleTime) >= 5.0
        let shouldSampleAccessories = lastAccessorySampleTime == 0 || (now - lastAccessorySampleTime) >= 2.0
        let shouldSampleNetProcs = showingNetworkPanel && (lastNetProcRefreshTime == 0 || (now - lastNetProcRefreshTime) >= 2.0)
        let shouldSampleBluetoothFallback = shouldSampleAccessories
            && (lastBluetoothFallbackSampleTime == 0 || (now - lastBluetoothFallbackSampleTime) >= 30.0)

        let existingWiFi = wifiDetails
        let currentProxy = statusSnapshot?.proxy
        let gate = fastTelemetryGate

        fastTelemetryQueue.async { [weak self] in
            defer { gate.end() }

            let smc = NativeSMCReader.shared.readSnapshot()

            let smartBat: SmartBatteryTelemetry?
            let powerAdapter: (isPluggedIn: Bool, adapterWatts: Int)?
            if shouldSampleBattery {
                let bat = StatusService.readSmartBatteryTelemetry()
                smartBat = bat
                if bat.hasInternalBattery {
                    powerAdapter = bat.externalConnected && bat.adapterRatedWatts <= 0
                        ? StatusService.readPowerAdapterInfo()
                        : nil
                } else {
                    powerAdapter = StatusService.readPowerAdapterInfo()
                }
            } else {
                smartBat = nil
                powerAdapter = nil
            }

            let gpuUtil = StatusService.readLiveGPUUtilization()
            let mem = StatusService.readMemoryBreakdown()
            let net = StatusService.readLiveNetworkCounters()

            let wifi: WiFiDetails? = shouldSampleWiFi
                ? StatusService.readCoreWLANDetails(
                    existing: existingWiFi,
                    ipv4: net.ipv4,
                    vpnActive: net.vpnActive,
                    proxy: currentProxy
                )
                : nil

            let accessories: [BatteryAccessory]? = shouldSampleAccessories
                ? StatusService.readAccessoryBatteries()
                : nil

            let batch = FastTelemetryBatch(
                smc: smc,
                smartBattery: smartBat,
                powerAdapter: powerAdapter,
                gpuUtilization: gpuUtil,
                memory: mem,
                network: net,
                wifi: wifi,
                accessories: accessories,
                sampleTime: ProcessInfo.processInfo.systemUptime,
                shouldRefreshNetProcesses: shouldSampleNetProcs,
                shouldRefreshBluetoothFallback: shouldSampleBluetoothFallback && (accessories?.isEmpty ?? false)
            )

            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    self?.applyFastTelemetryBatch(batch)
                }
            }
        }
    }

    private func applyFastTelemetryBatch(_ batch: FastTelemetryBatch) {
        guard !isShutDown, fastTelemetryTimer != nil, needsLiveTelemetry else { return }

        let now = batch.sampleTime

        // 1. Live AppleSMC snapshot
        if let smc = batch.smc {
            smcSnapshot = smc
            if smc.cpuTemp > maxCPUTemp { maxCPUTemp = smc.cpuTemp }
            if smc.gpuTemp > maxGPUTemp { maxGPUTemp = smc.gpuTemp }
            if let af = smc.airflowTemp, af > maxAirflowTemp { maxAirflowTemp = af }
        }

        // 2. SmartBattery + power adapter state
        if let smartBat = batch.smartBattery {
            lastSmartBatterySampleTime = now
            batteryTelemetry = smartBat
            if smartBat.hasInternalBattery {
                isPluggedIn = smartBat.externalConnected
                adapterWatts = smartBat.externalConnected
                    ? (smartBat.adapterRatedWatts > 0 ? smartBat.adapterRatedWatts : (batch.powerAdapter?.adapterWatts ?? 0))
                    : 0
            } else if let powerInfo = batch.powerAdapter {
                isPluggedIn = powerInfo.isPluggedIn
                adapterWatts = powerInfo.isPluggedIn ? powerInfo.adapterWatts : 0
            }
        }
        let liveSMCWatts = smcSnapshot?.systemPower ?? 0
        let powerSample = liveSMCWatts > 0.5
            ? liveSMCWatts
            : (batteryTelemetry.systemPowerW > 0.3 ? batteryTelemetry.systemPowerW : (batteryTelemetry.inputPowerW > 0.3 ? batteryTelemetry.inputPowerW : 8.0))
        appendSample(powerSample, to: &powerHistory, capacity: 60, growNaturally: true)

        // 3. GPU utilization sparkline
        if let liveGPU = batch.gpuUtilization {
            appendSample(liveGPU, to: &gpuHistory, capacity: 60, growNaturally: true)
        }

        // 4. Memory breakdown sparkline
        memoryBreakdown = batch.memory
        if batch.memory.totalBytes > 0 {
            appendSample(batch.memory.usedPercent, to: &memHistory, capacity: 60, growNaturally: true)
        }

        // 5. Network RX/TX delta + IPv4 + VPN dual sparkline
        let net = batch.network
        if lastNetSampleTime > 0 && now > lastNetSampleTime {
            let dt = now - lastNetSampleTime
            if dt <= 10.0 {
                let dRx = net.rxBytes >= lastNetRxBytes ? Double(net.rxBytes - lastNetRxBytes) : 0
                let dTx = net.txBytes >= lastNetTxBytes ? Double(net.txBytes - lastNetTxBytes) : 0
                let rawRx = (dRx / dt) / 1_000_000.0
                let rawTx = (dTx / dt) / 1_000_000.0
                let smoothRx = liveNetRxMBs * 0.35 + rawRx * 0.65
                let smoothTx = liveNetTxMBs * 0.35 + rawTx * 0.65
                liveNetRxMBs = rawRx
                liveNetTxMBs = rawTx
                appendSample(smoothRx, to: &netRxHistory, capacity: 50, growNaturally: false)
                appendSample(smoothTx, to: &netTxHistory, capacity: 50, growNaturally: false)
            }
        } else {
            appendSample(0, to: &netRxHistory, capacity: 50, growNaturally: false)
            appendSample(0, to: &netTxHistory, capacity: 50, growNaturally: false)
        }
        lastNetRxBytes = net.rxBytes
        lastNetTxBytes = net.txBytes
        lastNetSampleTime = now

        if batch.shouldRefreshNetProcesses && showingNetworkPanel {
            lastNetProcRefreshTime = now
            Task { await self.refreshNetProcesses() }
        }

        // 6. CoreWLAN fields (preserve async public IP / location / ISP fields)
        if let wifi = batch.wifi {
            lastCoreWLANSampleTime = now
            wifiDetails.ipv4 = wifi.ipv4
            wifiDetails.vpnActive = wifi.vpnActive
            wifiDetails.proxy = wifi.proxy
            wifiDetails.rssi = wifi.rssi
            wifiDetails.txRateMbps = wifi.txRateMbps
            wifiDetails.phyMode = wifi.phyMode
            wifiDetails.band = wifi.band
        }

        // 7. Accessory battery rings (preserve Bluetooth fallback when IOKit returns empty)
        if let direct = batch.accessories {
            lastAccessorySampleTime = now
            if !direct.isEmpty {
                batteryAccessories = direct
                bluetoothFallbackAccessories = []
            } else {
                batteryAccessories = bluetoothFallbackAccessories
                if batch.shouldRefreshBluetoothFallback {
                    lastBluetoothFallbackSampleTime = now
                    Task { [weak self] in
                        let fallback = await StatusService.fetchBluetoothAccessories()
                        let hasDirect = await Task.detached(priority: .utility) {
                            !StatusService.readAccessoryBatteries().isEmpty
                        }.value
                        guard let self else { return }
                        if !hasDirect {
                            self.bluetoothFallbackAccessories = fallback
                            self.batteryAccessories = fallback
                        }
                    }
                }
            }
        }
    }

    func setFanPreset(_ preset: FanPreset) async {
        guard !isApplyingFan else { return }
        isApplyingFan = true
        fanStatusText = "Applying \(preset.rawValue)..."
        let res = await StatusService.applyFanPreset(preset)
        if res.ok {
            selectedFanPreset = preset
            fanStatusText = res.message
            if let smc = await StatusService.readSMCSnapshot() {
                smcSnapshot = smc
            }
        } else {
            fanStatusText = res.message
        }
        isApplyingFan = false
    }

    private func ingestStatusSnapshot(_ snapshot: StatusSnapshot) {
        guard !isShutDown, streamingMode == .full, needsLiveTelemetry else { return }
        let wasLiveEmpty = liveProcesses.isEmpty
        statusSnapshot = snapshot
        if wasLiveEmpty && !(snapshot.topProcesses?.isEmpty ?? true) {
            recomputeSortedLiveProcesses()
        }
        isMicrophoneInUse = StatusService.isMicrophoneInUse()

        let cpuVal = snapshot.cpu?.usage ?? 0
        appendSample(cpuVal, to: &cpuHistory, capacity: 60)

        // Throttle grouped /bin/ps polls: 3s foreground/popover, 6s visible unfocused, never when hidden/other tab
        let now = ProcessInfo.processInfo.systemUptime
        let processPollInterval: TimeInterval = isTelemetryForeground ? 3.0 : 6.0
        let shouldPollProcesses = !isProcessPollInFlight
            && (wasLiveEmpty || lastProcessPollTime == 0 || (now - lastProcessPollTime) >= processPollInterval)
        if shouldPollProcesses {
            lastProcessPollTime = now
            isProcessPollInFlight = true
            Task { [weak self] in
                let res = await StatusService.fetchRichTopProcesses(limit: 300)
                guard let self else { return }
                self.isProcessPollInFlight = false
                guard !self.isShutDown, self.streamingMode == .full, self.needsLiveTelemetry else { return }
                let liveKeys = Set(res.processes.map { "\($0.pid ?? 0)|\($0.name ?? "")" })
                self.processIcons = self.processIcons.filter { liveKeys.contains($0.key) }
                for p in res.processes.prefix(35) {
                    let pid = p.pid ?? 0
                    let name = p.name ?? ""
                    let key = "\(pid)|\(name)"
                    if pid > 0 && self.processIcons[key] == nil {
                        self.processIcons[key] = StatusService.iconForProcess(pid: pid, name: name)
                    }
                }
                self.groupedProcessCount = res.totalGrouped
                self.liveProcesses = res.processes
            }
        }
    }

    private func appendSample(_ value: Double, to series: inout [Double], capacity: Int = 60, growNaturally: Bool = false) {
        if series.isEmpty {
            series = growNaturally ? [value, value] : Array(repeating: value, count: capacity)
        } else {
            series.append(value)
            if series.count > capacity {
                series.removeFirst(series.count - capacity)
            }
        }
    }

    private func recomputeSortedLiveProcesses() {
        var source = liveProcesses.isEmpty ? (statusSnapshot?.topProcesses ?? []) : liveProcesses
        let q = processSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !q.isEmpty {
            source = source.filter {
                ($0.name ?? "").localizedCaseInsensitiveContains(q)
                || ($0.secondaryName ?? "").localizedCaseInsensitiveContains(q)
                || "\($0.pid ?? 0)".contains(q)
            }
        }
        sortedLiveProcesses = source.sorted { a, b in
            let aPinned = pinnedProcessNames.contains(a.name ?? "")
            let bPinned = pinnedProcessNames.contains(b.name ?? "")
            if aPinned != bPinned { return aPinned }

            let asc: Bool
            switch processSortColumn {
            case .name:
                asc = (a.name ?? "").localizedCaseInsensitiveCompare(b.name ?? "") == .orderedAscending
            case .memory:
                asc = (a.memoryBytes ?? 0) < (b.memoryBytes ?? 0)
            case .cpu:
                asc = (a.cpu ?? 0) < (b.cpu ?? 0)
            case .power:
                asc = (a.powerImpact ?? ((a.cpu ?? 0) * 1.15)) < (b.powerImpact ?? ((b.cpu ?? 0) * 1.15))
            case .pid:
                asc = (a.pid ?? 0) < (b.pid ?? 0)
            }
            return processSortDescending ? !asc : asc
        }
    }

    func toggleProcessSort(_ column: ProcessSortColumn) {
        if processSortColumn == column {
            processSortDescending.toggle()
        } else {
            processSortColumn = column
            processSortDescending = column != .name
        }
    }

    func iconForProcessRow(_ proc: ProcessMetric) -> NSImage {
        let pid = proc.pid ?? 0
        let name = proc.name ?? ""
        let key = "\(pid)|\(name)"
        if pid > 0, let cached = processIcons[key] { return cached }
        let resolved = StatusService.iconForProcess(pid: pid, name: name)
        if pid > 0 {
            processIcons[key] = resolved
        }
        return resolved
    }

    func terminateProcess(pid: Int, force: Bool) {
        _ = StatusService.terminateProcess(pid: pid, force: force)
    }

    // MARK: - History Persistence

    private func recordCleaned(bytes: Int64) {
        guard bytes > 0 else { return }
        historyStats.totalCleanedBytes += bytes
        let ud = UserDefaults.standard
        ud.set(ud.integer(forKey: "mirix.extraCleanedBytes") + Int(min(bytes, Int64(Int.max / 2))), forKey: "mirix.extraCleanedBytes")
    }

    private func recordUninstalled(count: Int, freedBytes: Int64) {
        historyStats.uninstalledCount += count
        let ud = UserDefaults.standard
        ud.set(ud.integer(forKey: "mirix.extraUninstalledCount") + count, forKey: "mirix.extraUninstalledCount")
        recordCleaned(bytes: freedBytes)
    }

    private func recordOptimized(count: Int) {
        historyStats.optimizedCount += count
        let ud = UserDefaults.standard
        ud.set(ud.integer(forKey: "mirix.optimizedCount") + count, forKey: "mirix.optimizedCount")
    }

    // MARK: - App Self-Update (GitHub Releases)

    func startBackgroundUpdateChecks() {
        backgroundUpdateInitialTask?.cancel()
        backgroundUpdateInitialTask = nil
        backgroundUpdateTimer?.invalidate()
        backgroundUpdateTimer = nil

        backgroundUpdateInitialTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: Self.backgroundUpdateInitialDelaySeconds * 1_000_000_000)
            guard let self, !Task.isCancelled else { return }
            self.backgroundUpdateInitialTask = nil
            self.performSilentBackgroundUpdateCheck()
        }

        let timer = Timer.scheduledTimer(
            withTimeInterval: Self.backgroundUpdateIntervalSeconds,
            repeats: true
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.performSilentBackgroundUpdateCheck()
            }
        }
        timer.tolerance = 15 * 60
        backgroundUpdateTimer = timer
    }

    func performSilentBackgroundUpdateCheck() {
        guard !showingUpdateModal, backgroundUpdateFetchTask == nil else { return }
        switch updateState {
        case .checking, .downloading, .installing:
            return
        case .idle, .upToDate, .available, .failed:
            break
        }

        let service = appUpdateService
        let fetchID = UUID()
        backgroundUpdateFetchID = fetchID
        backgroundUpdateFetchTask = Task { [weak self] in
            defer {
                if let self, self.backgroundUpdateFetchID == fetchID {
                    self.backgroundUpdateFetchTask = nil
                    self.backgroundUpdateFetchID = nil
                }
            }
            do {
                let latest = try await service.fetchLatestRelease()
                guard let self,
                      !Task.isCancelled,
                      self.backgroundUpdateFetchID == fetchID,
                      !self.showingUpdateModal else { return }
                switch self.updateState {
                case .checking, .downloading, .installing:
                    return
                case .idle, .upToDate, .available, .failed:
                    break
                }
                if AppUpdateService.isNewerVersion(latest.version, than: AppUpdateService.currentVersion) {
                    if self.availableUpdate != latest {
                        withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
                            self.availableUpdate = latest
                        }
                    }
                } else if self.availableUpdate != nil {
                    withAnimation(.easeOut(duration: 0.20)) {
                        self.availableUpdate = nil
                    }
                }
            } catch {
                // Keep any previously discovered availableUpdate on transient network errors.
            }
        }
    }

    func presentAvailableUpdate() {
        guard let release = availableUpdate else {
            checkForAppUpdates()
            return
        }
        showingAboutModal = false
        showingSettingsModal = false
        showingQuickToolsMenu = false
        if case .installing = updateState {
            withAnimation(.easeInOut(duration: 0.20)) {
                showingUpdateModal = true
            }
            return
        }
        if case .downloading(let v, _, _, _) = updateState, v == release.version {
            withAnimation(.easeInOut(duration: 0.20)) {
                showingUpdateModal = true
            }
            return
        }
        appUpdateGeneration &+= 1
        activeDownloadRelease = nil
        appUpdateTask?.cancel()
        appUpdateTask = nil
        appUpdateService.cancelDownload()
        dismissedUpdateBannerVersion = release.version
        updateState = .available(release)
        withAnimation(.easeInOut(duration: 0.20)) {
            showingUpdateModal = true
        }
    }

    func dismissUpdateToast() {
        guard let release = availableUpdate else { return }
        withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
            dismissedUpdateBannerVersion = release.version
        }
    }

    func checkForAppUpdates() {
        showingAboutModal = false
        showingSettingsModal = false
        showingQuickToolsMenu = false
        backgroundUpdateFetchTask?.cancel()
        backgroundUpdateFetchTask = nil
        backgroundUpdateFetchID = nil
        if case .installing = updateState {
            showingUpdateModal = true
            return
        }
        appUpdateGeneration &+= 1
        let gen = appUpdateGeneration
        activeDownloadRelease = nil
        appUpdateTask?.cancel()
        appUpdateService.cancelDownload()
        showingUpdateModal = true
        updateState = .checking

        let service = appUpdateService
        appUpdateTask = Task {
            do {
                let latest = try await service.fetchLatestRelease()
                guard !Task.isCancelled, gen == self.appUpdateGeneration else { return }
                let current = AppUpdateService.currentVersion
                if AppUpdateService.isNewerVersion(latest.version, than: current) {
                    self.availableUpdate = latest
                    self.dismissedUpdateBannerVersion = latest.version
                    self.updateState = .available(latest)
                } else {
                    self.availableUpdate = nil
                    self.updateState = .upToDate(current: current, latest: latest.version, releaseURL: latest.releaseURL)
                }
            } catch {
                guard !Task.isCancelled, gen == self.appUpdateGeneration else { return }
                self.updateState = .failed(
                    message: error.localizedDescription,
                    releasesURL: AppUpdateService.releasesPageURL
                )
            }
        }
    }

    func downloadAndInstallAppUpdate(_ release: AppReleaseInfo) {
        if case .installing = updateState { return }
        guard let zipURL = release.zipAssetURL else {
            NSWorkspace.shared.open(release.dmgAssetURL ?? release.releaseURL)
            dismissUpdateModal()
            return
        }

        backgroundUpdateFetchTask?.cancel()
        backgroundUpdateFetchTask = nil
        backgroundUpdateFetchID = nil
        appUpdateGeneration &+= 1
        let gen = appUpdateGeneration
        activeDownloadRelease = release
        appUpdateTask?.cancel()
        appUpdateService.cancelDownload()
        updateState = .downloading(version: release.version, progress: 0, downloadedBytes: 0, totalBytes: release.zipAssetSize)

        let service = appUpdateService
        appUpdateTask = Task {
            guard !Task.isCancelled, gen == self.appUpdateGeneration else { return }
            var stagingDirToClean: URL? = nil
            do {
                let (stagingDir, savedZip) = try await service.downloadArchive(
                    from: zipURL,
                    expectedSize: release.zipAssetSize
                ) { [weak self] progress, downloaded, total in
                    Task { @MainActor in
                        guard let self, gen == self.appUpdateGeneration,
                              case .downloading(_, _, let prevBytes, _) = self.updateState,
                              downloaded >= prevBytes else { return }
                        self.updateState = .downloading(
                            version: release.version,
                            progress: progress,
                            downloadedBytes: downloaded,
                            totalBytes: total
                        )
                    }
                }
                stagingDirToClean = stagingDir
                guard !Task.isCancelled, gen == self.appUpdateGeneration else {
                    try? FileManager.default.removeItem(at: stagingDir)
                    return
                }

                self.updateState = .installing(version: release.version)

                let extractedAppURL = try await Task.detached(priority: .userInitiated) {
                    try await service.verifyAndStageInstall(stagingDir: stagingDir, zipURL: savedZip)
                }.value

                guard !Task.isCancelled, gen == self.appUpdateGeneration else {
                    try? FileManager.default.removeItem(at: stagingDir)
                    return
                }

                try service.launchSwapScriptAndRelaunch(newAppURL: extractedAppURL, stagingDir: stagingDir)
                stagingDirToClean = nil
                NSApp.terminate(nil)
            } catch let updateErr as AppUpdateError {
                if case .cancelled = updateErr {
                    if let dir = stagingDirToClean {
                        try? FileManager.default.removeItem(at: dir)
                    }
                    if gen == self.appUpdateGeneration && self.showingUpdateModal {
                        self.updateState = .available(release)
                    }
                    return
                }
                if case .nonWritableLocation(let extractedAppURL) = updateErr {
                    stagingDirToClean = nil
                    if gen == self.appUpdateGeneration {
                        NSWorkspace.shared.activateFileViewerSelecting([extractedAppURL])
                    }
                }
                if let dir = stagingDirToClean {
                    try? FileManager.default.removeItem(at: dir)
                }
                guard gen == self.appUpdateGeneration else { return }
                self.updateState = .failed(message: updateErr.localizedDescription, releasesURL: release.releaseURL)
            } catch {
                if let dir = stagingDirToClean {
                    try? FileManager.default.removeItem(at: dir)
                }
                guard !Task.isCancelled, gen == self.appUpdateGeneration else { return }
                self.updateState = .failed(message: error.localizedDescription, releasesURL: release.releaseURL)
            }
        }
    }

    func cancelAppUpdateDownload(returnToAvailable: Bool = true) {
        let release = activeDownloadRelease
        activeDownloadRelease = nil
        appUpdateGeneration &+= 1
        appUpdateService.cancelDownload()
        appUpdateTask?.cancel()
        appUpdateTask = nil
        switch updateState {
        case .downloading:
            if returnToAvailable, let release, showingUpdateModal {
                updateState = .available(release)
            } else {
                updateState = .idle
            }
        case .checking where !returnToAvailable:
            updateState = .idle
        default:
            break
        }
    }

    func dismissUpdateModal() {
        if case .installing = updateState { return }
        if case .available(let release) = updateState {
            dismissedUpdateBannerVersion = release.version
        }
        cancelAppUpdateDownload(returnToAvailable: false)
        withAnimation(.easeInOut(duration: 0.18)) {
            showingUpdateModal = false
        }
    }
}
