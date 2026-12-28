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
    private static let moveCachesToTrashKey = "mirix.moveCachesToTrash"
    private static let showAICleanupMoonKey = "mirix.showAICleanupMoon"
    static let hideDockIconKey = "mirix.hideDockIcon"
    private static let newYearLookKey = "mirix.newYearLook"
    private static let oldAccessForgottenKey = "mirix.oldAccessForgotten"
    private static let aiAgeFilterDaysKey = "mirix.aiAgeFilterDays"
    private static let projectBuildsAgeDaysKey = "mirix.projectBuildsAgeDays"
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
    var moveCachesToTrash: Bool = (UserDefaults.standard.object(forKey: AppState.moveCachesToTrashKey) as? Bool) ?? true {
        didSet {
            UserDefaults.standard.set(moveCachesToTrash, forKey: Self.moveCachesToTrashKey)
        }
    }
    var showAICleanupMoon: Bool = (UserDefaults.standard.object(forKey: AppState.showAICleanupMoonKey) as? Bool) ?? true {
        didSet {
            UserDefaults.standard.set(showAICleanupMoon, forKey: Self.showAICleanupMoonKey)
        }
    }
    var hideDockIcon: Bool = (UserDefaults.standard.object(forKey: AppState.hideDockIconKey) as? Bool) ?? true {
        didSet {
            UserDefaults.standard.set(hideDockIcon, forKey: Self.hideDockIconKey)
        }
    }
    var newYearLook: Bool = (UserDefaults.standard.object(forKey: AppState.newYearLookKey) as? Bool) ?? true {
        didSet {
            UserDefaults.standard.set(newYearLook, forKey: Self.newYearLookKey)
        }
    }
    private(set) var isNewYearSeason = NewYearSeason.contains(.now)
    var showsNewYearLook: Bool { isNewYearSeason && newYearLook }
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
    private(set) var isRefreshingNetProcesses: Bool = false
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
    /// Browsers whose caches the last cleanup left, because they were still open.
    var browsersLeftOpen: [String] = []
    /// Builds that the last cleanup left, because a program works with them.
    var buildsLeftInUse: [String] = []
    /// Zero is any age, also until the person chooses one.
    var projectBuildsAgeDays: Int = UserDefaults.standard.integer(forKey: AppState.projectBuildsAgeDaysKey) {
        didSet {
            UserDefaults.standard.set(projectBuildsAgeDays, forKey: Self.projectBuildsAgeDaysKey)
            // A list on the screen would show builds of another age.
            if !cleanCategories.isEmpty { Task { await startCleanScan() } }
        }
    }
    var isEmptyingTrash: Bool = false
    @ObservationIgnored private var trashEmptyOverride: (expiresAt: TimeInterval, previousSize: Int64?, size: Int64)? = nil

    // AI Cleanup & Care
    var aiIsScanning: Bool = false
    var aiToolCount: Int = 0
    var aiGroups: [AICleanupGroup] = []
    var aiAgeFilterDays: Int = {
        if let saved = UserDefaults.standard.object(forKey: AppState.aiAgeFilterDaysKey) as? Int, saved > 0 {
            return saved
        }
        return 30
    }() {
        didSet {
            UserDefaults.standard.set(aiAgeFilterDays, forKey: Self.aiAgeFilterDaysKey)
        }
    }
    var aiIsCleaning: Bool = false
    var aiCompletionBanner: String? = nil
    @ObservationIgnored private var lastScannedAIAgeFilterDays: Int? = nil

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
    var togglingStartupIDs: Set<String> = []
    private var startupGeneration: UInt64 = 0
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
    private var wholeDiskTask: Task<Void, Never>? = nil
    private var analyzeInFlightPath: String? = nil
    private var analyzeGeneration: UInt64 = 0
    private var wholeDiskGeneration: UInt64 = 0
    private var appsRefreshGeneration: UInt64 = 0
    private var bluetoothFallbackAccessories: [BatteryAccessory] = []
    private var bluetoothFallbackTimer: Timer? = nil
    @ObservationIgnored private var isFetchingBluetoothFallback: Bool = false
    @ObservationIgnored private var lastIOPSAccessoryCount: Int? = nil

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
    @ObservationIgnored private var lastFanPresetApplyTime: TimeInterval = 0
    var historyStats: CleanHistoryStats = CleanHistoryStats()
    var liveProcesses: [ProcessMetric] = [] {
        didSet { recomputeSortedLiveProcesses() }
    }
    var groupedProcessCount: Int = 0
    var processSortColumn: ProcessSortColumn = .memory {
        didSet {
            processListInteractionRevision &+= 1
            recomputeSortedLiveProcesses()
        }
    }
    var processSortDescending: Bool = true {
        didSet {
            processListInteractionRevision &+= 1
            recomputeSortedLiveProcesses()
        }
    }
    var processSearchText: String = "" {
        didSet {
            processListInteractionRevision &+= 1
            recomputeSortedLiveProcesses()
        }
    }
    var isProcessSearchVisible: Bool = false
    var pinnedProcessNames: Set<String> = [] {
        didSet {
            processListInteractionRevision &+= 1
            recomputeSortedLiveProcesses()
        }
    }
    private(set) var processListInteractionRevision: Int = 0
    private(set) var sortedLiveProcesses: [ProcessMetric] = []
    var inspectedProcess: ProcessDetailSnapshot? = nil {
        didSet {
            if inspectedProcess == nil {
                processInspectorGeneration &+= 1
            }
        }
    }
    private var processInspectorGeneration: UInt64 = 0
    var menuBarSortByCPU: Bool = false
    @ObservationIgnored private var processIcons: [String: NSImage] = [:]
    @ObservationIgnored private var smallIconWrappers: [ObjectIdentifier: NSImage] = [:]
    @ObservationIgnored private var lastProcessPollTime: TimeInterval = 0
    @ObservationIgnored private var isProcessPollInFlight: Bool = false
    @ObservationIgnored private var lastMicrophoneSampleTime: TimeInterval = 0
    private var fastTelemetryTimer: Timer? = nil
    @ObservationIgnored private var activeFastTelemetryInterval: TimeInterval? = nil
    @ObservationIgnored private let fastTelemetryQueue = DispatchQueue(label: "com.mirix.fast-telemetry", qos: .utility)
    @ObservationIgnored private let fastTelemetryGate = FastTelemetryGate()
    @ObservationIgnored private var lastSmartBatterySampleTime: TimeInterval = 0
    @ObservationIgnored private var lastCoreWLANSampleTime: TimeInterval = 0
    @ObservationIgnored private var lastAccessorySampleTime: TimeInterval = 0
    @ObservationIgnored private var lastBluetoothFallbackSampleTime: TimeInterval = 0
    @ObservationIgnored private var isFetchingPublicIP: Bool = false
    @ObservationIgnored private var lastPublicIPFetchAttempt: TimeInterval = 0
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
        let microphoneInUse: Bool?
        let sampleStartTime: TimeInterval
        let sampleTime: TimeInterval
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

        forgetAccessOfOldSignature()

        // Refresh disk capacity immediately
        let cap = analyzeService.diskCapacity()
        analyzeDiskUsed = cap.used
        analyzeDiskTotal = cap.total

        // Start live status stream + 0.5s fast native hardware telemetry timer (gated by UI visibility)
        reconcileTelemetryPowerMode()
        reconcileMenuBarAnimationTimer()
        startBackgroundUpdateChecks()

        // Fetch history stats and public network metadata
        Task {
            self.historyStats = await self.statusService.fetchHistoryStats()
        }
        isFetchingPublicIP = true
        lastPublicIPFetchAttempt = ProcessInfo.processInfo.systemUptime
        Task { [weak self] in
            let pub = await StatusService.fetchPublicNetworkInfo()
            guard let self else { return }
            self.isFetchingPublicIP = false
            guard !self.isShutDown, let pub else { return }
            self.wifiDetails.publicIP = pub.ip
            self.wifiDetails.location = pub.location
            self.wifiDetails.countryFlag = pub.flag
            self.wifiDetails.isp = pub.isp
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

    /// Before 1.4.2 every version had a signature of its own. After an update the switch of Full Disk Access stayed on
    /// in System Settings without any effect, and a new one could not be given until the old record was removed.
    private func forgetAccessOfOldSignature() {
        guard !UserDefaults.standard.bool(forKey: Self.oldAccessForgottenKey) else { return }
        UserDefaults.standard.set(true, forKey: Self.oldAccessForgottenKey)
        guard !hasFullDiskAccess else { return }
        Task { await ShellRunner.forgetFullDiskAccess() }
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
        stopBluetoothFallbackTimer()
        wholeDiskGeneration &+= 1
        wholeDiskTask?.cancel()
        wholeDiskTask = nil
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
        processInspectorGeneration &+= 1
        let gen = processInspectorGeneration
        Task { [weak self] in
            let detail = await StatusService.inspectProcessDetail(for: proc)
            guard let self, self.processInspectorGeneration == gen else { return }
            withAnimation(.easeOut(duration: 0.16)) {
                self.inspectedProcess = detail
            }
        }
    }

    func closeProcessInspector() {
        inspectedProcess = nil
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
    }

    /// The app stays in the menu bar for weeks, so the season may begin and end while it runs.
    func refreshNewYearSeason() {
        let isSeason = NewYearSeason.contains(.now)
        if isNewYearSeason != isSeason { isNewYearSeason = isSeason }
    }

    func refreshNetProcessesOnce() async {
        guard !isRefreshingNetProcesses, !isShutDown else { return }
        isRefreshingNetProcesses = true
        defer { isRefreshingNetProcesses = false }
        let now = ProcessInfo.processInfo.systemUptime
        let dt = lastNetProcTime > 0 ? max(0.5, now - lastNetProcTime) : 1.0
        let result = await StatusService.fetchNetworkProcesses(previousTotals: prevNetProcTotals, dtSeconds: dt)
        guard !isShutDown, !Task.isCancelled, let (entries, totals) = result else { return }
        prevNetProcTotals = totals
        lastNetProcTime = now
        netProcesses = entries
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
                // Calm twinkle at idle (~3.5 fps), brisk one under load (~7 fps)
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

    var cleanCategoriesWithItemsCount: Int {
        cleanCategories.filter { !$0.items.isEmpty }.count
    }

    var selectedCleanBytes: Int64 {
        cleanCategories.reduce(0) { $0 + $1.selectedBytes }
    }

    var selectedCleanItemsCount: Int {
        cleanCategories.reduce(0) { $0 + $1.selectedCount }
    }

    var userDataDeletedForGood: [CleanItem] {
        cleanCategories.userDataDeletedForGood(moveToTrash: moveCachesToTrash)
    }

    /// Browsers that have to be quit before the checked caches can be cleaned.
    func openBrowsersToClean() async -> [OpenBrowser] {
        await cleanService.openBrowsers(in: cleanCategories)
    }

    func startCleanScan() async {
        if case .scanning = cleanPhase { return }
        if case .cleaning = cleanPhase { return }
        cleanPhase = .scanning(currentCategory: "Scanning caches...", bytesFound: 0, itemsFound: 0)
        let results = await cleanService.scanAllCategories(
            staleDays: aiAgeFilterDays, buildDays: projectBuildsAgeDays
        ) { [weak self] category, bytes, count in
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

    /// Returns archives that stay unchecked until the person agrees to them.
    func toggleCleanCategory(_ categoryID: String) -> [CleanItem] {
        guard let idx = cleanCategories.firstIndex(where: { $0.id == categoryID }) else { return [] }
        return cleanCategories[idx].toggleAll()
    }

    func toggleCleanItem(categoryID: String, itemID: UUID) -> [CleanItem] {
        guard let idx = cleanCategories.firstIndex(where: { $0.id == categoryID }) else { return [] }
        return cleanCategories[idx].toggle(itemID)
    }

    func selectCleanItems(_ items: [CleanItem]) {
        let ids = Set(items.map(\.id))
        for idx in cleanCategories.indices {
            for i in cleanCategories[idx].items.indices where ids.contains(cleanCategories[idx].items[i].id) {
                cleanCategories[idx].items[i].isSelected = true
            }
        }
    }

    func toggleCleanCategoryExpanded(_ categoryID: String) {
        guard let idx = cleanCategories.firstIndex(where: { $0.id == categoryID }) else { return }
        cleanCategories[idx].isExpanded.toggle()
    }

    func runCleanSelected(keepsUserData: Bool = false, quitting browsers: Set<String> = []) async {
        if case .cleaning = cleanPhase { return }
        if case .scanning = cleanPhase { return }
        guard !isEmptyingTrash else { return }
        let selected = cleanCategories.flatMap { $0.items.filter(\.isSelected) }
        guard !selected.isEmpty else { return }

        cleanPhase = .cleaning(currentItem: selected[0].name, progress: 0)
        let result = await cleanService.executeClean(
            categories: cleanCategories,
            moveToTrash: moveCachesToTrash,
            keepsUserData: keepsUserData,
            quitting: browsers
        ) { [weak self] name, progress in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if case .cleaning = self.cleanPhase {
                    self.cleanPhase = .cleaning(currentItem: name, progress: progress)
                }
            }
        }

        // Remove cleaned items from categories (lstat-based so symlinks are handled accurately). A browser that is open again
        // has a new cache at the same place.
        let selectedPaths = Set(selected.map(\.path))
        for idx in cleanCategories.indices {
            cleanCategories[idx].items.removeAll {
                result.removedPaths.contains($0.path) || (selectedPaths.contains($0.path) && !AppsService.pathExists($0.path))
            }
        }
        browsersLeftOpen = result.openBrowsers
        buildsLeftInUse = result.usedBuilds
        cleanCategories.showInTrash(await cleanService.itemsInTrash())
        dropEmptyCleanCategories()

        if result.freedBytes > 0 {
            recordCleaned(bytes: result.freedBytes)
        }
        cleanPhase = .completed(freedBytes: result.freedBytes, removedItems: result.removedCount)
    }

    /// Trash stays while anything else is left to clean, because the next cleanup may fill it again.
    private func dropEmptyCleanCategories() {
        cleanCategories.removeAll { $0.items.isEmpty && $0.id != "trash" }
        if cleanCategories.allSatisfy(\.items.isEmpty) {
            cleanCategories.removeAll()
        }
    }

    func emptyTrashNow() async {
        guard !isEmptyingTrash else { return }
        if case .cleaning = cleanPhase { return }
        isEmptyingTrash = true
        defer { isEmptyingTrash = false }

        let result = await cleanService.emptyTrash { _, _ in }
        if result.freedBytes > 0 {
            recordCleaned(bytes: result.freedBytes)
        }

        if let idx = cleanCategories.firstIndex(where: { $0.id == "trash" }) {
            cleanCategories[idx].items.removeAll { !AppsService.pathExists($0.path) }
            dropEmptyCleanCategories()
        }

        let updatedTrash = await Task.detached(priority: .utility) {
            FastDiskScanner.directorySizeSingleThread(atPath: "\(NSHomeDirectory())/.Trash")
        }.value
        let cachedTrashBeforeOverride = statusSnapshot?.trashSize
        trashEmptyOverride = (
            expiresAt: ProcessInfo.processInfo.systemUptime + 16.0,
            previousSize: cachedTrashBeforeOverride,
            size: updatedTrash
        )
        if let snap = statusSnapshot {
            statusSnapshot = Self.copyStatusSnapshot(snap, trashSize: updatedTrash)
        }
        let cap = analyzeService.diskCapacity()
        analyzeDiskUsed = cap.used
        analyzeDiskTotal = cap.total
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
        if aiGroups.isEmpty || lastScannedAIAgeFilterDays != aiAgeFilterDays {
            Task { await scanAICleanup() }
        }
    }

    func scanAICleanup() async {
        aiIsScanning = true
        let ageFilterDays = aiAgeFilterDays
        let result = await cleanService.scanAICleanup(olderThanDays: ageFilterDays)
        aiToolCount = result.toolCount
        aiGroups = result.groups
        lastScannedAIAgeFilterDays = ageFilterDays
        aiIsScanning = false
    }

    func toggleAIGroup(_ groupID: String) {
        guard let idx = aiGroups.firstIndex(where: { $0.id == groupID }) else { return }
        let target = !aiGroups[idx].allSelected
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
        let selectedEntries: [AICleanupEntry] = aiGroups.flatMap { group in
            group.entries.filter(\.isSelected)
        }
        guard !selectedEntries.isEmpty else { return }
        aiIsCleaning = true
        let res = await cleanService.cleanAIEntries(selectedEntries, moveToTrash: moveCachesToTrash) { _, _ in }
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
                appsNotice = AppNotice(
                    message: "Moved \(res.removedCount) app(s) and \(ByteFormatter.format(res.freedBytes)) to Trash before cancellation",
                    severity: .warning
                )
            } else if res.freedBytes > 0 {
                appsNotice = AppNotice(
                    message: "Moved \(ByteFormatter.format(res.freedBytes)) to Trash before cancellation",
                    severity: .warning
                )
            } else {
                appsNotice = AppNotice(message: "Uninstall cancelled", severity: .warning)
            }
        } else if !res.failedApps.isEmpty {
            let first = res.failedApps[0]
            let moreSuffix = res.failedApps.count > 1 ? " (+\(res.failedApps.count - 1) more)" : ""
            if res.removedCount > 0 {
                appsNotice = AppNotice(
                    message: "Moved \(res.removedCount) app(s) (\(ByteFormatter.format(res.freedBytes))) to Trash; \(first.name): \(first.reason)\(moreSuffix)",
                    severity: .warning
                )
            } else {
                appsNotice = AppNotice(
                    message: "Failed to uninstall \(first.name): \(first.reason)\(moreSuffix)",
                    severity: .error
                )
            }
        } else if res.removedCount > 0 {
            appsNotice = AppNotice(
                message: "Moved \(res.removedCount) app(s) and \(ByteFormatter.format(res.freedBytes)) to Trash",
                severity: .success
            )
        } else if res.freedBytes > 0 {
            appsNotice = AppNotice(
                message: "Moved \(ByteFormatter.format(res.freedBytes)) of app leftovers to Trash",
                severity: .success
            )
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
        guard !appUpdates.contains(where: \.isUpdating) else { return }
        isLoadingUpdates = true
        let latest = await appsService.checkHomebrewUpdates()
        isLoadingUpdates = false
        guard !appUpdates.contains(where: \.isUpdating) else { return }
        appUpdates = latest
    }

    func upgradeAppUpdate(_ id: String) async {
        guard !appUpdates.contains(where: \.isUpdating),
              let idx = appUpdates.firstIndex(where: { $0.id == id }),
              !appUpdates[idx].isUpdated else { return }
        let item = appUpdates[idx]
        appUpdates[idx].isUpdating = true
        appUpdates[idx].errorMessage = nil

        let outcome = await appsService.upgradeCask(token: item.upgradeToken, displayName: item.name)
        if let i = appUpdates.firstIndex(where: { $0.id == id }) {
            appUpdates[i].isUpdating = false
            switch outcome {
            case .updated:
                appUpdates[i].isUpdated = true
                appUpdates[i].errorMessage = nil
                appsNotice = AppNotice(
                    message: "Updated \(item.name) to \(item.latestVersion)",
                    severity: .success
                )
            case .alreadyUpToDate:
                appUpdates[i].isUpdated = true
                appUpdates[i].errorMessage = nil
                appsNotice = AppNotice(
                    message: "\(item.name) is already up to date",
                    severity: .success
                )
            case .cancelled:
                appUpdates[i].isUpdated = false
                appUpdates[i].errorMessage = nil
                appsNotice = AppNotice(
                    message: "Update for \(item.name) was cancelled",
                    severity: .warning
                )
            case .failed(let message):
                appUpdates[i].isUpdated = false
                appUpdates[i].errorMessage = message
                appsNotice = AppNotice(
                    message: "Could not update \(item.name): \(message)",
                    severity: .error
                )
            }
        }
    }

    func loadStartupIfNeeded() {
        if startupItems.isEmpty && !isLoadingStartup {
            Task { await refreshStartup() }
        }
    }

    func refreshStartup() async {
        startupGeneration &+= 1
        let gen = startupGeneration
        isLoadingStartup = true
        defer {
            if gen == startupGeneration {
                isLoadingStartup = false
            }
        }
        let items = await appsService.scanStartupItems()
        guard gen == startupGeneration else { return }
        startupItems = items
    }

    func toggleStartup(_ id: String, enable: Bool? = nil) async {
        guard !togglingStartupIDs.contains(id),
              let idx = startupItems.firstIndex(where: { $0.id == id }) else { return }
        let item = startupItems[idx]
        let targetEnable = enable ?? !item.isEnabled
        togglingStartupIDs.insert(id)
        defer { togglingStartupIDs.remove(id) }

        let ok = await appsService.toggleStartupItem(item, enable: targetEnable)
        startupGeneration &+= 1
        let gen = startupGeneration
        let refreshed = await appsService.scanStartupItems()
        if gen == startupGeneration {
            startupItems = refreshed
            isLoadingStartup = false
        }
        if !ok {
            appsNotice = AppNotice(
                message: "Failed to \(targetEnable ? "enable" : "disable") \(item.label)",
                severity: .error
            )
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
                analyzeService.cancelFolderScan()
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
                analyzeService.cancelFolderScan()
                analyzeInFlightPath = nil
                analyzeEntries = cached.entries
                analyzeTreemapEntries = cached.entries
                analyzeLargestFiles = cached.largeFiles
                analyzeSelectedPaths.removeAll()
                analyzeIsLoading = false
                return
            }
        }

        if path == "/" && !forceRefresh, let existingWholeDisk = wholeDiskTask {
            analyzeGeneration &+= 1
            analyzeTask?.cancel()
            analyzeTask = nil
            analyzeService.cancelFolderScan()
            analyzeInFlightPath = "/"
            analyzeIsLoading = true
            if previousPath != path {
                analyzeEntries = []
                analyzeTreemapEntries = []
                analyzeLargestFiles = []
                analyzeSelectedPaths.removeAll()
            }
            await existingWholeDisk.value
            return
        }

        if analyzeInFlightPath == path && !forceRefresh {
            return
        }

        analyzeGeneration &+= 1
        let gen = analyzeGeneration
        analyzeTask?.cancel()
        analyzeTask = nil
        if path == "/" || forceRefresh {
            wholeDiskGeneration &+= 1
            wholeDiskTask?.cancel()
            wholeDiskTask = nil
            analyzeService.cancelActiveScan()
        } else {
            analyzeService.cancelFolderScan()
        }
        analyzeInFlightPath = path
        analyzeIsLoading = true
        if forceRefresh || previousPath != path {
            analyzeEntries = []
            analyzeTreemapEntries = []
            analyzeLargestFiles = []
            analyzeSelectedPaths.removeAll()
        }

        if path == "/" {
            let wdGen = wholeDiskGeneration
            let task = Task { [weak self] in
                guard let self else { return }
                let res = await self.analyzeService.analyzeWholeDisk(forceRefresh: forceRefresh) { [weak self] snap in
                    Task { @MainActor [weak self] in
                        guard let self,
                              self.wholeDiskGeneration == wdGen,
                              self.analyzeCurrentPath == "/" else { return }
                        self.analyzeEntries = snap.sidebarEntries
                        self.analyzeTreemapEntries = snap.treemapEntries
                        self.analyzeLargestFiles = snap.largeFiles
                    }
                }
                guard !Task.isCancelled, self.wholeDiskGeneration == wdGen else { return }
                self.wholeDiskTask = nil
                if self.analyzeCurrentPath == "/" {
                    self.analyzeEntries = res.sidebarEntries
                    self.analyzeTreemapEntries = res.treemapEntries
                    self.analyzeLargestFiles = res.largeFiles
                    self.analyzeInFlightPath = nil
                    self.analyzeIsLoading = false
                }
            }
            wholeDiskTask = task
            await task.value
        } else {
            let task = Task { [weak self] in
                guard let self else { return }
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
                if self.analyzeInFlightPath == path {
                    self.analyzeInFlightPath = nil
                    self.analyzeIsLoading = false
                }
            }
            analyzeTask = task
            await task.value
        }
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

    private static func normalizedAnalyzePath(_ raw: String) -> String {
        guard raw.count > 1, raw.hasSuffix("/") else { return raw }
        var p = raw
        while p.count > 1 && p.hasSuffix("/") {
            p.removeLast()
        }
        return p
    }

    private static func rootMostPaths(from paths: Set<String>) -> [String] {
        let sorted = Set(paths.map(normalizedAnalyzePath)).sorted { a, b in
            if a.count != b.count { return a.count < b.count }
            return a < b
        }
        var roots: [String] = []
        for path in sorted {
            let isNested = roots.contains { root in
                if root == "/" {
                    return path != "/"
                }
                return path.hasPrefix(root + "/")
            }
            if !isNested {
                roots.append(path)
            }
        }
        return roots
    }

    var analyzeSelectedTotalBytes: Int64 {
        let rootPaths = Self.rootMostPaths(from: analyzeSelectedPaths)
        let all = analyzeTreemapEntries + analyzeEntries + analyzeLargestFiles
        var sizeByPath: [String: Int64] = [:]
        for e in all {
            let key = Self.normalizedAnalyzePath(e.path)
            if sizeByPath[key] == nil {
                sizeByPath[key] = e.size
            }
        }
        return rootPaths.reduce(0) { $0 + (sizeByPath[$1] ?? 0) }
    }

    func trashSelectedAnalyzeEntries() async {
        let rootPaths = Self.rootMostPaths(from: analyzeSelectedPaths)
        let all = analyzeTreemapEntries + analyzeEntries + analyzeLargestFiles
        var entryByPath: [String: AnalyzeEntry] = [:]
        for e in all {
            let key = Self.normalizedAnalyzePath(e.path)
            if entryByPath[key] == nil {
                entryByPath[key] = e
            }
        }
        for path in rootPaths {
            if let entry = entryByPath[path] {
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
            reconcileBluetoothFallbackTimer()
        } else {
            fastTelemetryTimer?.invalidate()
            fastTelemetryTimer = nil
            activeFastTelemetryInterval = nil
            stopBluetoothFallbackTimer()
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
        let shouldSampleMic = lastMicrophoneSampleTime == 0 || (now - lastMicrophoneSampleTime) >= 2.0

        let currentProxy = statusSnapshot?.proxy
        let gate = fastTelemetryGate

        fastTelemetryQueue.async { [weak self] in
            defer { gate.end() }

            let sampleStartTime = ProcessInfo.processInfo.systemUptime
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
                    existing: WiFiDetails(),
                    ipv4: net.ipv4,
                    vpnActive: net.vpnActive,
                    proxy: currentProxy
                )
                : nil

            let accessories: [BatteryAccessory]? = shouldSampleAccessories
                ? StatusService.readAccessoryBatteries()
                : nil

            let micInUse: Bool? = shouldSampleMic
                ? StatusService.isMicrophoneInUse()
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
                microphoneInUse: micInUse,
                sampleStartTime: sampleStartTime,
                sampleTime: ProcessInfo.processInfo.systemUptime
            )

            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    self?.applyFastTelemetryBatch(batch)
                }
            }
        }
    }

    private func stopBluetoothFallbackTimer() {
        bluetoothFallbackTimer?.invalidate()
        bluetoothFallbackTimer = nil
    }

    private func reconcileBluetoothFallbackTimer() {
        guard !isShutDown, needsLiveTelemetry, lastIOPSAccessoryCount == 0 else {
            stopBluetoothFallbackTimer()
            return
        }
        guard bluetoothFallbackTimer == nil else { return }
        fetchBluetoothFallbackIfNeeded()
        let timer = Timer.scheduledTimer(withTimeInterval: 60.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.fetchBluetoothFallbackIfNeeded()
            }
        }
        timer.tolerance = 5.0
        bluetoothFallbackTimer = timer
    }

    private func fetchBluetoothFallbackIfNeeded() {
        guard !isShutDown, needsLiveTelemetry, lastIOPSAccessoryCount == 0 else {
            stopBluetoothFallbackTimer()
            return
        }
        guard !isFetchingBluetoothFallback else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if lastBluetoothFallbackSampleTime > 0 && (now - lastBluetoothFallbackSampleTime) < 60.0 {
            return
        }
        lastBluetoothFallbackSampleTime = now
        isFetchingBluetoothFallback = true
        Task { [weak self] in
            let fallback = await StatusService.fetchBluetoothAccessories()
            let directNow = await Task.detached(priority: .utility) {
                StatusService.readAccessoryBatteries()
            }.value
            guard let self else { return }
            self.isFetchingBluetoothFallback = false
            guard !self.isShutDown, self.needsLiveTelemetry else { return }
            if !directNow.isEmpty {
                self.lastIOPSAccessoryCount = directNow.count
                self.bluetoothFallbackAccessories = []
                self.batteryAccessories = directNow
                self.stopBluetoothFallbackTimer()
            } else {
                self.bluetoothFallbackAccessories = fallback
                if self.lastIOPSAccessoryCount == 0 {
                    self.batteryAccessories = fallback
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

            if !isApplyingFan && batch.sampleStartTime >= lastFanPresetApplyTime {
                if !smc.isManualOverride {
                    if selectedFanPreset != .auto {
                        selectedFanPreset = .auto
                        fanStatusText = "Managed by macOS"
                    }
                } else if selectedFanPreset == .auto {
                    let isMax = smc.fans.contains { $0.max > 0 && max($0.rpm, $0.target) / $0.max >= 0.85 }
                    if isMax {
                        selectedFanPreset = .max
                        fanStatusText = "Max cooling (100%)"
                    } else {
                        selectedFanPreset = .cool
                        fanStatusText = "Cool override (~58%)"
                    }
                }
            }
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

        // 6. CoreWLAN & network fields (clear stale values when disconnected)
        wifiDetails.ipv4 = net.ipv4
        wifiDetails.vpnActive = net.vpnActive
        let wifiConnected: Bool
        if let wifi = batch.wifi {
            lastCoreWLANSampleTime = now
            wifiDetails.ipv4 = net.ipv4
            wifiDetails.vpnActive = wifi.vpnActive
            wifiDetails.proxy = wifi.proxy
            wifiConnected = wifi.rssi < 0 || wifi.txRateMbps > 0
            wifiDetails.rssi = wifiConnected ? wifi.rssi : 0
            wifiDetails.txRateMbps = wifiConnected ? wifi.txRateMbps : 0
            wifiDetails.phyMode = wifiConnected ? wifi.phyMode : ""
            wifiDetails.band = wifiConnected ? wifi.band : ""
            if net.ipv4 == "—" && !wifiConnected {
                wifiDetails.publicIP = "—"
                wifiDetails.location = "—"
                wifiDetails.countryFlag = ""
                wifiDetails.isp = "—"
            }
        } else {
            wifiConnected = wifiDetails.rssi < 0 || wifiDetails.txRateMbps > 0
            if net.ipv4 == "—" && !wifiConnected {
                wifiDetails.publicIP = "—"
                wifiDetails.location = "—"
                wifiDetails.countryFlag = ""
                wifiDetails.isp = "—"
            }
        }

        if (net.ipv4 != "—" || wifiConnected),
           wifiDetails.publicIP == "—",
           !isFetchingPublicIP,
           (lastPublicIPFetchAttempt == 0 || (now - lastPublicIPFetchAttempt) >= 30.0) {
            isFetchingPublicIP = true
            lastPublicIPFetchAttempt = now
            Task { [weak self] in
                let pub = await StatusService.fetchPublicNetworkInfo()
                guard let self else { return }
                self.isFetchingPublicIP = false
                guard !self.isShutDown,
                      (self.wifiDetails.ipv4 != "—" || self.wifiDetails.rssi < 0),
                      let pub else { return }
                self.wifiDetails.publicIP = pub.ip
                self.wifiDetails.location = pub.location
                self.wifiDetails.countryFlag = pub.flag
                self.wifiDetails.isp = pub.isp
            }
        }

        // 7. Accessory battery rings (Bluetooth fallback runs on a separate 60s timer when IOPS returns empty)
        if let direct = batch.accessories {
            lastAccessorySampleTime = now
            lastIOPSAccessoryCount = direct.count
            if !direct.isEmpty {
                batteryAccessories = direct
                bluetoothFallbackAccessories = []
                stopBluetoothFallbackTimer()
            } else {
                batteryAccessories = bluetoothFallbackAccessories
                reconcileBluetoothFallbackTimer()
            }
        }

        // 8. CoreAudio microphone active state (sampled off MainActor to prevent audio-HAL stalls)
        if let micInUse = batch.microphoneInUse {
            lastMicrophoneSampleTime = now
            if isMicrophoneInUse != micInUse {
                isMicrophoneInUse = micInUse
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
        lastFanPresetApplyTime = ProcessInfo.processInfo.systemUptime
        isApplyingFan = false
    }

    private static func copyStatusSnapshot(_ snap: StatusSnapshot, trashSize: Int64) -> StatusSnapshot {
        StatusSnapshot(
            collectedAt: snap.collectedAt,
            host: snap.host,
            platform: snap.platform,
            uptime: snap.uptime,
            uptimeSeconds: snap.uptimeSeconds,
            procs: snap.procs,
            hardware: snap.hardware,
            healthScore: snap.healthScore,
            healthScoreMsg: snap.healthScoreMsg,
            cpu: snap.cpu,
            gpu: snap.gpu,
            memory: snap.memory,
            disks: snap.disks,
            trashSize: trashSize,
            diskIO: snap.diskIO,
            network: snap.network,
            networkHistory: snap.networkHistory,
            proxy: snap.proxy,
            batteries: snap.batteries,
            thermal: snap.thermal,
            bluetooth: snap.bluetooth,
            topProcesses: snap.topProcesses
        )
    }

    private func ingestStatusSnapshot(_ snapshot: StatusSnapshot) {
        guard !isShutDown, streamingMode == .full, needsLiveTelemetry else { return }
        let wasLiveEmpty = liveProcesses.isEmpty
        if let ov = trashEmptyOverride {
            let now = ProcessInfo.processInfo.systemUptime
            if now < ov.expiresAt && snapshot.trashSize == ov.previousSize && ov.previousSize != ov.size {
                statusSnapshot = Self.copyStatusSnapshot(snapshot, trashSize: ov.size)
            } else {
                trashEmptyOverride = nil
                statusSnapshot = snapshot
            }
        } else {
            statusSnapshot = snapshot
        }
        if wasLiveEmpty && !(snapshot.topProcesses?.isEmpty ?? true) {
            recomputeSortedLiveProcesses()
        }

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
                let prewarmed = await Task.detached(priority: .utility) {
                    StatusService.prewarmSmallProcessIcons(for: res.processes)
                }.value
                guard let self else { return }
                self.isProcessPollInFlight = false
                guard !self.isShutDown, self.streamingMode == .full, self.needsLiveTelemetry else { return }
                var nextIcons: [String: NSImage] = [:]
                nextIcons.reserveCapacity(prewarmed.count)
                let iconSize = NSSize(width: StatusService.processRowIconPointSize, height: StatusService.processRowIconPointSize)
                if self.smallIconWrappers.count > 256 {
                    self.smallIconWrappers.removeAll(keepingCapacity: true)
                }
                for (key, cg) in prewarmed {
                    let cgID = ObjectIdentifier(cg)
                    let img: NSImage
                    if let existing = self.smallIconWrappers[cgID] {
                        img = existing
                    } else {
                        img = NSImage(cgImage: cg, size: iconSize)
                        self.smallIconWrappers[cgID] = img
                    }
                    nextIcons[key] = img
                }
                self.processIcons = nextIcons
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
        let resolved = StatusService.smallIconForProcess(pid: pid, name: name)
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

    private var hasActiveDestructiveOperation: Bool {
        if case .cleaning = cleanPhase { return true }
        if isEmptyingTrash { return true }
        if aiIsCleaning { return true }
        if isRemovingApps { return true }
        if appUpdates.contains(where: \.isUpdating) { return true }
        if case .running = optimizePhase { return true }
        return false
    }

    func checkForAppUpdates() {
        showingAboutModal = false
        showingSettingsModal = false
        showingQuickToolsMenu = false
        switch updateState {
        case .downloading, .installing:
            showingUpdateModal = true
            return
        case .idle, .checking, .upToDate, .available, .failed:
            break
        }
        backgroundUpdateFetchTask?.cancel()
        backgroundUpdateFetchTask = nil
        backgroundUpdateFetchID = nil
        appUpdateGeneration &+= 1
        let gen = appUpdateGeneration
        activeDownloadRelease = nil
        appUpdateTask?.cancel()
        appUpdateService.cancelDownload()
        showingUpdateModal = true
        updateState = .checking

        let service = appUpdateService
        appUpdateTask = Task { [weak self] in
            guard let self else { return }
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
        if hasActiveDestructiveOperation {
            updateState = .failed(
                message: "Finish the active cleanup or uninstall before installing the update.",
                releasesURL: release.releaseURL
            )
            return
        }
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
        appUpdateTask = Task { [weak self] in
            guard let self, !Task.isCancelled, gen == self.appUpdateGeneration else { return }
            var stagingDirToClean: URL? = nil
            do {
                let (stagingDir, savedZip) = try await service.downloadArchive(
                    from: zipURL,
                    expectedSize: release.zipAssetSize
                ) { [weak self] progress, downloaded, total in
                    Task { @MainActor [weak self] in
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
                    try await service.verifyAndStageInstall(stagingDir: stagingDir, zipURL: savedZip, expectedRelease: release)
                }.value

                guard !Task.isCancelled, gen == self.appUpdateGeneration else {
                    try? FileManager.default.removeItem(at: stagingDir)
                    return
                }

                if self.hasActiveDestructiveOperation {
                    try? FileManager.default.removeItem(at: stagingDir)
                    stagingDirToClean = nil
                    self.activeDownloadRelease = nil
                    self.updateState = .failed(
                        message: "Finish the active cleanup or uninstall before installing the update.",
                        releasesURL: release.releaseURL
                    )
                    return
                }

                try service.launchSwapScriptAndRelaunch(newAppURL: extractedAppURL, stagingDir: stagingDir)
                stagingDirToClean = nil
                self.activeDownloadRelease = nil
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
                self.activeDownloadRelease = nil
                self.updateState = .failed(message: updateErr.localizedDescription, releasesURL: release.releaseURL)
            } catch {
                if let dir = stagingDirToClean {
                    try? FileManager.default.removeItem(at: dir)
                }
                guard !Task.isCancelled, gen == self.appUpdateGeneration else { return }
                self.activeDownloadRelease = nil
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
        // Close first: a state change made before `withAnimation` is drawn on its own, and the fading sheet would
        // flash "Checking for Updates".
        withAnimation(.easeInOut(duration: 0.18)) {
            showingUpdateModal = false
        }
        cancelAppUpdateDownload(returnToAvailable: false)
    }
}
