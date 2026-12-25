import Foundation
import AppKit
import Darwin
import os

final class CleanService: @unchecked Sendable {
    private static let sfDataless: UInt32 = 0x40000000
    private static let daySeconds: TimeInterval = 86_400
    private static let maxOrphanLeftovers = 200
    private static let maxSizingConcurrency = max(4, min(8, ProcessInfo.processInfo.activeProcessorCount))

    private let fm = FileManager.default
    private let browserRestarter: BrowserRestarter
    private var home: String {
        Self.normalizePath(fm.homeDirectoryForCurrentUser.path)
    }

    init(browserRestarter: BrowserRestarter = .system) {
        self.browserRestarter = browserRestarter
    }

    // MARK: - Public API

    /// Pure native parallel scanner covering all macOS cleanup categories using `FastDiskScanner`. Builds of projects have
    /// their own age, zero lists all of them.
    func scanAllCategories(
        staleDays: Int = 30,
        buildDays: Int = 0,
        now: Date = Date(),
        systemTmpPath: String = "/private/tmp",
        systemCoreSimulatorCachesPath: String = "/Library/Developer/CoreSimulator/Caches",
        onProgress: @escaping @Sendable (String, Int64, Int) -> Void
    ) async -> [CleanCategory] {
        let effectiveStaleDays = max(1, staleDays)
        let homePath = self.home
        let snapshot = await RunningAppSnapshot.capture()
        let guardEngine = SafeDeleteGuard(home: homePath)

        let runningState = OSAllocatedUnfairLock(initialState: (bytes: Int64(0), count: 0))
        let reportCategory: @Sendable (String, [CleanItem]) -> Void = { title, items in
            let deltaBytes = items.reduce(0) { $0 + $1.sizeBytes }
            let totals = runningState.withLock { s -> (Int64, Int) in
                s.bytes += deltaBytes
                s.count += items.count
                return (s.bytes, s.count)
            }
            onProgress(title, totals.0, totals.1)
        }

        let installedIndex = Task.detached(priority: .userInitiated) {
            let schedule = await ShellRunner.run(executable: "/usr/bin/crontab", arguments: ["-l"], timeoutSeconds: 3).stdout
            return InstalledSoftwareIndex(layout: .mac(
                home: homePath, knownApps: InstalledSoftwareIndex.Layout.spotlightApps(), schedule: schedule
            ))
        }
        let foldersInUse = await Self.foldersInUse(home: homePath)

        // Phase 1: Scan specialized categories in parallel so ownership claims prevent double-counting.
        enum Phase1Result: Sendable {
            case trash(CleanCategory?)
            case tempFiles(CleanCategory?)
            case firmware(CleanCategory?)
            case installers(CleanCategory?)
            case browsers(category: CleanCategory?, claimedPrefixes: Set<String>)
            case devTools(category: CleanCategory?, claimedPrefixes: Set<String>)
            case appCaches(category: CleanCategory?, claimedPrefixes: Set<String>)
            case systemCaches(CleanCategory?)
            case projects(CleanCategory?)
        }

        var collectedCategories: [CleanCategory] = []
        var claimedPrefixes = Set<String>()

        await withTaskGroup(of: Phase1Result.self) { group in
            group.addTask(priority: .userInitiated) {
                let items = await Self.scanTrash(home: homePath)
                let isDenied = Self.isTrashAccessDenied(home: homePath)
                let cat = CleanCategory(
                    id: "trash",
                    title: "Trash",
                    subtitle: isDenied
                        ? "Full Disk Access is needed to empty what is already inside"
                        : "Emptied last when checked, only installers and data you keep stay here",
                    safetyNote: "Permanently emptied when cleaned",
                    iconName: "trash",
                    items: items,
                    isSelectedWhenEmpty: true,
                    emptyLabel: isDenied ? "No access" : "Empty"
                )
                reportCategory("Trash", items)
                return .trash(cat)
            }

            group.addTask(priority: .userInitiated) {
                let items = await Self.scanTempFiles(
                    home: homePath,
                    sysTmp: systemTmpPath,
                    now: now,
                    foldersInUse: foldersInUse,
                    guardEngine: guardEngine,
                    snapshot: snapshot
                )
                let cat = items.isEmpty ? nil : CleanCategory(
                    id: "temp_files",
                    title: "Temporary Files (/tmp)",
                    subtitle: "Stale items in /private/tmp and user temporary directory ($TMPDIR)",
                    safetyNote: "Unchecked by default, review before removing",
                    iconName: "clock.arrow.circlepath",
                    items: items
                )
                reportCategory("Temporary Files (/tmp)", items)
                return .tempFiles(cat)
            }

            group.addTask(priority: .userInitiated) {
                let items = await Self.scanDeviceFirmware(home: homePath, guardEngine: guardEngine, snapshot: snapshot)
                let cat = items.isEmpty ? nil : CleanCategory(
                    id: "device_firmware",
                    title: "Device Firmware",
                    subtitle: "Downloaded iOS/iPadOS/tvOS restore images (.ipsw)",
                    safetyNote: "Review before removing",
                    iconName: "iphone",
                    items: items
                )
                reportCategory("Device Firmware", items)
                return .firmware(cat)
            }

            group.addTask(priority: .userInitiated) {
                let items = await Self.scanInstallers(home: homePath, guardEngine: guardEngine, snapshot: snapshot)
                let cat = items.isEmpty ? nil : CleanCategory(
                    id: "installers",
                    title: "Installers & Disk Images",
                    subtitle: "Installer archives (.dmg, .pkg, .mpkg, .iso, .xip, .zip) across 11 macOS locations",
                    safetyNote: "Moved to Trash for safe recovery",
                    iconName: "opticaldiscdrive",
                    items: items
                )
                reportCategory("Installers & Disk Images", items)
                return .installers(cat)
            }

            group.addTask(priority: .userInitiated) {
                let result = await Self.scanBrowsers(home: homePath, now: now, guardEngine: guardEngine, snapshot: snapshot)
                let cat = result.items.isEmpty ? nil : CleanCategory(
                    id: "browsers",
                    title: "Browsers",
                    subtitle: "Regenerable web, shader and code caches keeping cookies, history and sign-ins safe",
                    safetyNote: "Keeps logins, extensions and history intact",
                    iconName: "globe",
                    items: result.items
                )
                reportCategory("Browsers", result.items)
                return .browsers(category: cat, claimedPrefixes: result.claimedPrefixes)
            }

            group.addTask(priority: .userInitiated) {
                let result = await Self.scanDeveloperTools(
                    home: homePath,
                    systemCoreSimulatorCachesPath: systemCoreSimulatorCachesPath,
                    guardEngine: guardEngine,
                    snapshot: snapshot
                )
                let cat = result.items.isEmpty ? nil : CleanCategory(
                    id: "developer_tools",
                    title: "Developer Tools",
                    subtitle: "Package manager, compiler, simulator and build caches (npm, pnpm, pip, uv, Go, Rust, Xcode, Homebrew)",
                    safetyNote: "Rebuilt automatically on next build",
                    iconName: "hammer",
                    items: result.items
                )
                reportCategory("Developer Tools", result.items)
                return .devTools(category: cat, claimedPrefixes: result.claimedPrefixes)
            }

            group.addTask(priority: .userInitiated) {
                let result = await Self.scanAppAndSandboxCaches(
                    home: homePath,
                    now: now,
                    foldersInUse: foldersInUse,
                    guardEngine: guardEngine,
                    snapshot: snapshot
                )
                let cat = result.items.isEmpty ? nil : CleanCategory(
                    id: "app_caches",
                    title: "App & Sandbox Caches",
                    subtitle: "Apple daemon caches, container temp files, Messages previews and Electron/desktop app caches",
                    safetyNote: "Rebuilt automatically after removal",
                    iconName: "square.stack.3d.up",
                    items: result.items
                )
                reportCategory("App & Sandbox Caches", result.items)
                return .appCaches(category: cat, claimedPrefixes: result.claimedPrefixes)
            }

            group.addTask(priority: .userInitiated) {
                let items = await Self.scanSystemCaches(home: homePath, guardEngine: guardEngine, snapshot: snapshot)
                let cat = items.isEmpty ? nil : CleanCategory(
                    id: "system_caches",
                    title: "System Caches & Logs",
                    subtitle: "Regenerable /Library caches, rotated system logs, Rosetta updates and stale GPU shader caches",
                    safetyNote: "Requires administrator privileges for system paths",
                    iconName: "gearshape.2",
                    items: items
                )
                reportCategory("System Caches & Logs", items)
                return .systemCaches(cat)
            }

            group.addTask(priority: .userInitiated) {
                let scanner = StaleProjectScanner(
                    index: await installedIndex.value, foldersInUse: foldersInUse, staleDays: max(0, buildDays), now: now
                )
                let items = await Self.scanStaleProjects(scanner, home: homePath, guardEngine: guardEngine, snapshot: snapshot)
                let cat = items.isEmpty ? nil : CleanCategory(
                    id: "stale_projects",
                    title: "Project Builds",
                    subtitle: "node_modules, target, .venv and similar in "
                        + (buildDays > 0 ? "projects untouched for \(buildDays)+ days" : "all projects"),
                    safetyNote: "Unchecked by default, rebuilt by the next install or build",
                    iconName: "shippingbox",
                    items: items
                )
                reportCategory("Project Builds", items)
                return .projects(cat)
            }

            for await outcome in group {
                switch outcome {
                case .trash(let c), .tempFiles(let c), .firmware(let c), .installers(let c), .systemCaches(let c), .projects(let c):
                    if let c { collectedCategories.append(c) }
                case .browsers(let c, let claims), .devTools(let c, let claims), .appCaches(let c, let claims):
                    claimedPrefixes.formUnion(claims)
                    if let c { collectedCategories.append(c) }
                }
            }
        }

        // Record exact paths claimed by Phase 1 so Phase 2 never duplicates anything (e.g. Mail Downloads vs Installers).
        var claimedExactPaths = Set<String>()
        for cat in collectedCategories {
            for item in cat.items {
                claimedExactPaths.insert(Self.normalizePath(item.path))
            }
        }

        // Phase 2: App Leftovers (uninstalled reverse-DNS >= staleDays, broken agents/hosts) + remaining User Caches & Essentials.
        let phase2 = await Self.scanUserEssentialsAndLeftovers(
            home: homePath,
            staleDays: effectiveStaleDays,
            guardEngine: guardEngine,
            snapshot: snapshot,
            claimedPrefixes: claimedPrefixes,
            claimedExactPaths: claimedExactPaths,
            installed: await installedIndex.value,
            foldersInUse: foldersInUse,
            now: now
        )

        if !phase2.leftovers.isEmpty {
            let cat = CleanCategory(
                id: "app_leftovers",
                title: "Leftovers of Removed Apps",
                subtitle: "Data of apps not found on this Mac or its connected disks, untouched for \(effectiveStaleDays)+ days",
                safetyNote: "Unchecked by default, review before removing",
                iconName: "tray.2",
                items: phase2.leftovers
            )
            collectedCategories.append(cat)
            reportCategory(cat.title, cat.items)
        }

        if !phase2.userEssentials.isEmpty {
            let cat = CleanCategory(
                id: "user_essentials",
                title: "User Caches & Essentials",
                subtitle: "User app caches, rotated logs, crash reports, stale saved states and untouched Mail downloads",
                safetyNote: "Rebuilt automatically after removal",
                iconName: "archivebox",
                items: phase2.userEssentials
            )
            collectedCategories.append(cat)
            reportCategory(cat.title, cat.items)
        }

        // Global cross-category deduplication preserving highest-priority category ownership.
        let categoryPriority: [String: Int] = [
            "trash": 0,
            "device_firmware": 1,
            "installers": 2,
            "browsers": 3,
            "developer_tools": 4,
            "app_caches": 5,
            "system_caches": 6,
            "temp_files": 7,
            "stale_projects": 8,
            "app_leftovers": 9,
            "user_essentials": 10
        ]
        let prioritized = collectedCategories.sorted {
            (categoryPriority[$0.id] ?? Int.max) < (categoryPriority[$1.id] ?? Int.max)
        }
        let deduplicated = Self.deduplicateCategories(prioritized)
        let sorted = deduplicated.sorted { $0.totalBytes > $1.totalBytes }
        let totalBytes = sorted.reduce(0) { $0 + $1.totalBytes }
        let totalCount = sorted.reduce(0) { $0 + $1.items.count }
        onProgress("Scan complete", totalBytes, totalCount)
        return sorted
    }

    /// Executes cleanup honoring `moveToTrash`, re-verifying all 5 `SafeDeleteGuard` layers immediately
    /// before removal, batching root-owned paths into a single `osascript` administrator prompt, and
    /// emptying Trash strictly last. With the Trash row checked, items are deleted right away: moving them to
    /// Trash first would leave them there on Macs where the app cannot read `~/.Trash`.
    ///
    /// With `keepsUserData` data of removed apps goes to Trash in any case and stays there, like installers do.
    ///
    /// Browsers named in `quitting` are quit first and opened again as soon as their caches are gone. The caches of a browser
    /// that is still open stay, and so do builds that a program works with. The names of both are returned.
    func executeClean(
        categories: [CleanCategory],
        moveToTrash: Bool,
        keepsUserData: Bool = false,
        quitting browsersToQuit: Set<String> = [],
        now: Date = Date(),
        onProgress: @escaping @Sendable (String, Double) -> Void,
        passwordProvider: (@Sendable (Int) async -> String?)? = nil
    ) async -> (freedBytes: Int64, removedCount: Int, removedPaths: Set<String>, openBrowsers: [String], usedBuilds: [String]) {
        _ = passwordProvider

        let homePath = self.home
        let guardEngine = SafeDeleteGuard(home: homePath)
        if !browsersToQuit.isEmpty {
            onProgress("Quitting \(browsersToQuit.sorted().joined(separator: ", "))...", 0)
        }
        let closedBrowsers = await quitBrowsers(browsersToQuit, among: guardEngine.browsers)
        let snapshot = await RunningAppSnapshot.capture()
        let foldersInUse = await Self.foldersInUse(home: homePath)
        let openBrowsers = Self.openBrowsers(in: categories, among: guardEngine.browsers, snapshot: snapshot)
        let emptiesTrash = categories.first(where: { $0.id == "trash" })?.allSelected == true
        let keepsInTrash = moveToTrash && !emptiesTrash

        var nonTrashUserItems: [(item: CleanItem, isInstaller: Bool, isICloudInstaller: Bool, staysInTrash: Bool)] = []
        var trashUserItems: [CleanItem] = []
        var adminItems: [(item: CleanItem, isInstaller: Bool, isICloudInstaller: Bool, staysInTrash: Bool)] = []
        var trashAdminItems: [CleanItem] = []
        var toolItems: [CleanItem] = []
        var usedBuilds: [String] = []
        var seenPaths = Set<String>()

        for category in categories {
            let isTrashCategory = category.id == "trash"
            let isInstallerCategory = category.id == "installers"
            let staysInTrash = isInstallerCategory || (keepsUserData && category.holdsUserData)
            for item in category.items where item.isSelected {
                switch item.action {
                case .removePath:
                    let norm = Self.normalizePath(item.path)
                    guard seenPaths.insert(norm).inserted else { continue }
                    let isTrash = isTrashCategory || Self.isInsideTrash(norm, home: homePath)

                    if isTrash {
                        guard Self.isSafeTrashChild(norm, home: homePath) else { continue }
                        if item.requiresAdmin || Self.needsAdminPrivilege(path: norm) {
                            trashAdminItems.append(item)
                        } else {
                            trashUserItems.append(item)
                        }
                        continue
                    }

                    let isICloudInstaller = isInstallerCategory && Self.isICloudDownloadsPath(norm, home: homePath)
                    guard Self.lstatExists(norm) else { continue }
                    // Checked before anything is removed: clearing caches inside such a folder changes its date too.
                    guard Self.isStillUnused(item, foldersInUse: foldersInUse, home: homePath) else {
                        if item.project != nil { usedBuilds.append(item.name) }
                        continue
                    }
                    // The scan leaves out caches and temporary folders that a program works with, so they are asked about again.
                    if ["user_essentials", "temp_files"].contains(category.id), foldersInUse.contains(norm) { continue }
                    guard guardEngine.allowsPath(
                        norm,
                        snapshot: snapshot,
                        allowExplicitAICleanupSubpaths: item.project != nil,
                        allowLocalICloudInstaller: isICloudInstaller,
                        allowUnusedData: item.unchangedSince != nil || item.project != nil,
                        checkRunningOwner: !isInstallerCategory && item.project == nil,
                        checkLiveFiles: !isInstallerCategory
                    ) else {
                        continue
                    }

                    if item.requiresAdmin || Self.needsAdminPrivilege(path: norm) {
                        adminItems.append((item, isInstallerCategory, isICloudInstaller, staysInTrash))
                    } else {
                        nonTrashUserItems.append((item, isInstallerCategory, isICloudInstaller, staysInTrash))
                    }

                case .removeStaleChildren:
                    let norm = Self.normalizePath(item.path)
                    guard seenPaths.insert(norm).inserted else { continue }
                    guard Self.isDirectoryNoFollow(norm),
                          !foldersInUse.contains(norm),
                          guardEngine.allowsPath(
                              norm,
                              snapshot: snapshot,
                              checkRunningOwner: true,
                              checkLiveFiles: false
                          ) else {
                        continue
                    }
                    nonTrashUserItems.append((item, false, false, false))

                case .simctlDeleteUnavailable, .brewCleanup, .dockerPrune, .goCleanCache, .goCleanModCache, .tmutilDelete:
                    toolItems.append(item)
                }
            }
        }

        // Folders of removed apps go after the caches inside them, so every item is counted once.
        nonTrashUserItems = nonTrashUserItems.filter { $0.item.unchangedSince == nil } + nonTrashUserItems.filter { $0.item.unchangedSince != nil }

        let totalWork = max(
            nonTrashUserItems.count
            + (adminItems.isEmpty ? 0 : 1)
            + toolItems.count
            + trashUserItems.count
            + (trashAdminItems.isEmpty ? 0 : 1),
            1
        )
        var completedWork = 0
        var totalFreed: Int64 = 0
        var totalRemoved = 0
        var keptTrashPaths = Set<String>()
        var removedPaths = Set<String>()

        // 1. Non-Trash user-writable path removals run first, starting with the browsers that wait to be opened again.
        let browserItems = nonTrashUserItems.filter { entry in closedBrowsers.contains { $0.spec.owns(entry.item.path) } }
        let otherItems = nonTrashUserItems.filter { entry in !closedBrowsers.contains { $0.spec.owns(entry.item.path) } }
        for (batch, isLast) in [(browserItems, false), (otherItems, true)] {
            let workDone = completedWork
            let userResult = await Task.detached(priority: .userInitiated) {
                var freed: Int64 = 0
                var removed: [String] = []
                var trashed: [String] = []
                for (index, entry) in batch.enumerated() {
                    let item = entry.item
                    let norm = Self.normalizePath(item.path)
                    let progress = Double(workDone + index) / Double(totalWork)
                    onProgress(item.name, progress)

                    let shouldTrash = entry.staysInTrash || keepsInTrash
                    if case .removeStaleChildren(let olderThan) = item.action {
                        guard Self.isDirectoryNoFollow(norm),
                              !foldersInUse.contains(norm),
                              guardEngine.allowsPath(
                                  norm,
                                  snapshot: snapshot,
                                  checkRunningOwner: true,
                                  checkLiveFiles: false
                              ) else {
                            continue
                        }
                        let cleaned = Self.removeStaleContainerTmpChildren(
                            in: norm,
                            olderThanSeconds: olderThan,
                            now: now,
                            foldersInUse: foldersInUse,
                            guardEngine: guardEngine,
                            moveToTrash: shouldTrash
                        )
                        if cleaned.removedCount > 0 {
                            freed += cleaned.freedBytes
                            removed.append(item.path)
                        }
                        continue
                    }

                    guard Self.lstatExists(norm) else { continue }
                    guard guardEngine.allowsPath(
                        norm,
                        snapshot: snapshot,
                        allowExplicitAICleanupSubpaths: item.project != nil,
                        allowLocalICloudInstaller: entry.isICloudInstaller,
                        allowUnusedData: item.unchangedSince != nil || item.project != nil,
                        checkRunningOwner: !entry.isInstaller && item.project == nil,
                        checkLiveFiles: !entry.isInstaller
                    ) else {
                        continue
                    }

                    let outcome = ShellRunner.removeItemReturningTrashedPath(atPath: norm, moveToTrash: shouldTrash)
                    if !Self.lstatExists(norm) {
                        freed += item.sizeBytes
                        removed.append(item.path)
                        if entry.staysInTrash, let trashedPath = outcome.trashedPath {
                            trashed.append(trashedPath)
                        }
                    }
                }
                return (freed, removed, trashed)
            }.value

            totalFreed += userResult.0
            totalRemoved += userResult.1.count
            removedPaths.formUnion(userResult.1)
            keptTrashPaths.formUnion(userResult.2.map { Self.normalizePath($0).lowercased() })
            completedWork += batch.count
            if !isLast { closedBrowsers.forEach(reopen) }
        }

        // 2. Single batched administrator elevation prompt for all selected non-Trash system paths.
        if !adminItems.isEmpty {
            onProgress("Cleaning system caches & logs...", Double(completedWork) / Double(totalWork))
            let validatedAdminItems = adminItems.filter { entry in
                let norm = Self.normalizePath(entry.item.path)
                guard Self.lstatExists(norm) else { return false }
                return guardEngine.allowsPath(
                    norm,
                    snapshot: snapshot,
                    allowExplicitAICleanupSubpaths: false,
                    allowLocalICloudInstaller: entry.isICloudInstaller,
                    allowUnusedData: entry.item.unchangedSince != nil,
                    checkRunningOwner: !entry.isInstaller,
                    checkLiveFiles: !entry.isInstaller
                ) && Self.isSafeAdminPath(norm, home: homePath)
            }

            if !validatedAdminItems.isEmpty {
                let adminResult = await Self.removeAdminItemsBatched(
                    validatedAdminItems,
                    moveToTrash: keepsInTrash,
                    home: homePath
                )
                totalFreed += adminResult.freedBytes
                totalRemoved += adminResult.removedCount
                keptTrashPaths.formUnion(adminResult.keptTrashPaths.map { Self.normalizePath($0).lowercased() })
            }
            completedWork += 1
        }

        // 3. Tool cleanup actions (if any) with bounded timeouts off main thread.
        for tool in toolItems {
            onProgress(tool.name, Double(completedWork) / Double(totalWork))
            let ok = await Self.executeToolAction(tool.action)
            if ok {
                totalFreed += tool.sizeBytes
                totalRemoved += 1
            }
            completedWork += 1
        }

        // 4. Trash emptying runs strictly last. A checked row means the whole Trash as it is now, not as it was
        //    during the scan; only installers and data moved by this run on purpose stay there for recovery.
        if emptiesTrash {
            let current = await Self.scanTrash(home: homePath).filter {
                !keptTrashPaths.contains(Self.normalizePath($0.path).lowercased())
            }
            trashUserItems = current.filter { !$0.requiresAdmin }
            trashAdminItems = current.filter(\.requiresAdmin)
        }
        if !trashUserItems.isEmpty || !trashAdminItems.isEmpty {
            let pendingUserItems = trashUserItems
            let workDone = completedWork
            let trashResult = await Task.detached(priority: .userInitiated) {
                var freed: Int64 = 0
                var removed = 0
                var failedAdminTargets: [CleanItem] = []

                for (idx, item) in pendingUserItems.enumerated() {
                    let norm = Self.normalizePath(item.path)
                    onProgress(item.name, min(Double(workDone + idx) / Double(totalWork), 1))
                    guard Self.isSafeTrashChild(norm, home: homePath) else { continue }
                    _ = ShellRunner.removeItem(atPath: norm, moveToTrash: false)
                    if !Self.lstatExists(norm) {
                        freed += item.sizeBytes
                        removed += 1
                    } else {
                        failedAdminTargets.append(item)
                    }
                }

                return (freed, removed, failedAdminTargets)
            }.value

            totalFreed += trashResult.0
            totalRemoved += trashResult.1
            completedWork += trashUserItems.count

            let pendingAdminTrashItems = trashAdminItems + trashResult.2
            if !pendingAdminTrashItems.isEmpty {
                onProgress("Emptying remaining Trash items...", min(Double(completedWork) / Double(totalWork), 1))
                let removedSet = await Self.removeAdminTrashItemsBatched(
                    pendingAdminTrashItems.map { Self.normalizePath($0.path) },
                    home: homePath
                )
                for item in pendingAdminTrashItems {
                    if removedSet.contains(Self.normalizePath(item.path)) {
                        totalFreed += item.sizeBytes
                        totalRemoved += 1
                    }
                }
                completedWork += trashAdminItems.isEmpty ? 0 : 1
            }
        }

        onProgress("Cleanup complete", 1.0)
        return (totalFreed, totalRemoved, removedPaths, openBrowsers.map(\.name), usedBuilds)
    }

    // MARK: - Open Browsers

    /// Browsers that work with the checked caches now.
    func openBrowsers(in categories: [CleanCategory]) async -> [OpenBrowser] {
        let snapshot = await RunningAppSnapshot.capture()
        return Self.openBrowsers(in: categories, among: SafeDeleteGuard(home: home).browsers, snapshot: snapshot)
    }

    private static func openBrowsers(in categories: [CleanCategory], among browsers: [BrowserSpec], snapshot: RunningAppSnapshot) -> [OpenBrowser] {
        let items = categories.flatMap(\.items).filter(\.isSelected)
        return browsers.compactMap { browser in
            let caches = items.filter { browser.owns($0.path) }
            guard !caches.isEmpty, isOpen(browser, snapshot: snapshot) else { return nil }
            return OpenBrowser(name: browser.name, sizeBytes: caches.reduce(0) { $0 + $1.sizeBytes })
        }
    }

    private struct ClosedBrowser: Sendable {
        let spec: BrowserSpec
        let apps: Set<URL>
        /// Firefox profiles that were open.
        let profiles: [String]
    }

    private func quitBrowsers(_ names: Set<String>, among browsers: [BrowserSpec]) async -> [ClosedBrowser] {
        let restarter = browserRestarter
        return await withTaskGroup(of: ClosedBrowser.self) { group in
            for browser in browsers where names.contains(browser.name) {
                let locks = browser.supportRoots.flatMap { browser.isFirefoxFamily ? Self.firefoxLocks(in: $0) : Self.chromiumLocks(in: $0) }
                group.addTask {
                    let apps = await restarter.quit(Set(locks.map(\.process)), browser.bundleIDs)
                    return ClosedBrowser(spec: browser, apps: apps, profiles: locks.map(\.folder))
                }
            }
            return await group.reduce(into: []) { $0.append($1) }
        }
    }

    /// Opens a browser with the tabs that it had. Each engine has its own way to ask for that once, whatever its settings say.
    private func reopen(_ browser: ClosedBrowser) {
        guard !browser.apps.isEmpty else { return }
        let arguments: [String]
        if browser.spec.isFirefoxFamily {
            browser.profiles.forEach(Self.restoreFirefoxTabsOnce)
            arguments = []
        } else if browser.spec.supportRoots.isEmpty {
            arguments = ["-AlwaysRestoreSessionAtLaunch", "YES"]
        } else {
            arguments = ["--restore-last-session"]
        }
        browser.apps.forEach { browserRestarter.open($0, arguments) }
    }

    /// Firefox sets the same preference before it restarts by itself, for example after an update, and clears it at the start.
    private static func restoreFirefoxTabsOnce(profile: String) {
        let fd = open("\(profile)/prefs.js", O_WRONLY | O_APPEND | O_NOFOLLOW)
        guard fd >= 0 else { return }
        defer { close(fd) }
        let line = "\nuser_pref(\"browser.sessionstore.resume_session_once\", true);\n"
        _ = write(fd, line, line.utf8.count)
    }

    /// Containers work with folders of this Mac too, and Docker tells about them at its socket. `curl` of macOS asks, because
    /// the tool of Docker can be in the home folder, and a program from there must not get the rights of this app.
    private static func foldersInUse(home: String) async -> FoldersInUse {
        let sockets = [".docker/run/docker.sock", ".orbstack/run/docker.sock", ".colima/default/docker.sock", ".rd/docker.sock"]
        var containers: [String] = []
        for socket in ["/var/run/docker.sock"] + sockets.map({ "\(home)/\($0)" }) where FileManager.default.fileExists(atPath: socket) {
            containers.append(await ShellRunner.run(
                executable: "/usr/bin/curl",
                arguments: ["-q", "--silent", "--noproxy", "*", "--unix-socket", socket, "http://localhost/containers/json"],
                timeoutSeconds: 1
            ).stdout)
        }
        return .current(containers: containers)
    }

    /// Hours can pass between the scan and the cleanup. An item offered because nobody uses it is skipped when that is no
    /// longer true, for a build when somebody is back at the project.
    private static func isStillUnused(_ item: CleanItem, foldersInUse: FoldersInUse, home: String) -> Bool {
        let path = normalizePath(item.path)
        guard let seen = item.unchangedSince else {
            // With any age a project may be in work, but its build does not go from under a program.
            return item.project == nil || !foldersInUse.contains(path)
        }
        if let project = item.project {
            return !foldersInUse.contains(project) && StaleProjectScanner.isQuiet(project, build: path, since: seen)
                && InstalledSoftwareIndex.lastLaunch(anywhereIn: path, home: home).map { $0 <= seen } ?? true
        }
        return !foldersInUse.contains(path)
            && LeftoverScanner.lastActivity(in: path, home: home, stopAfter: seen, maxEntries: .max).map { $0 <= seen } ?? false
    }

    func itemsInTrash() async -> [CleanItem] {
        await Self.scanTrash(home: home)
    }

    /// Returns true when `~/.Trash` exists as a directory but macOS denies enumeration (Full Disk Access missing).
    static func isTrashAccessDenied(home: String) -> Bool {
        let trashRoot = normalizePath("\(home)/.Trash")
        var st = stat()
        guard lstat(trashRoot, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFDIR,
              !hasSymlinkAncestor(path: trashRoot) else {
            return false
        }
        if let dir = opendir(trashRoot) {
            closedir(dir)
            return false
        }
        return errno == EPERM || errno == EACCES
    }

    /// Permanently empties `~/.Trash` using `isSafeTrashChild` and a single batched admin prompt if any items require root.
    func emptyTrash(
        onProgress: @escaping @Sendable (String, Double) -> Void
    ) async -> (freedBytes: Int64, removedCount: Int) {
        let homePath = self.home
        let items = await Self.scanTrash(home: homePath)
        guard !items.isEmpty else { return (0, 0) }

        var userItems: [CleanItem] = []
        var adminItems: [CleanItem] = []
        for item in items {
            let norm = Self.normalizePath(item.path)
            guard Self.isSafeTrashChild(norm, home: homePath) else { continue }
            if item.requiresAdmin || Self.needsAdminPrivilege(path: norm) {
                adminItems.append(item)
            } else {
                userItems.append(item)
            }
        }

        let totalWork = max(userItems.count + (adminItems.isEmpty ? 0 : 1), 1)
        let userResult = await Task.detached(priority: .userInitiated) {
            var freed: Int64 = 0
            var removed = 0
            var failedAdmin: [CleanItem] = []
            for (idx, item) in userItems.enumerated() {
                let norm = Self.normalizePath(item.path)
                onProgress(item.name, Double(idx) / Double(totalWork))
                guard Self.isSafeTrashChild(norm, home: homePath) else { continue }
                _ = ShellRunner.removeItem(atPath: norm, moveToTrash: false)
                if !Self.lstatExists(norm) {
                    freed += item.sizeBytes
                    removed += 1
                } else {
                    failedAdmin.append(item)
                }
            }
            return (freed, removed, failedAdmin)
        }.value

        var totalFreed = userResult.0
        var totalRemoved = userResult.1
        let pendingAdmin = adminItems + userResult.2
        if !pendingAdmin.isEmpty {
            onProgress("Emptying remaining Trash items...", Double(userItems.count) / Double(totalWork))
            let removedSet = await Self.removeAdminTrashItemsBatched(
                pendingAdmin.map { Self.normalizePath($0.path) },
                home: homePath
            )
            for item in pendingAdmin {
                if removedSet.contains(Self.normalizePath(item.path)) {
                    totalFreed += item.sizeBytes
                    totalRemoved += 1
                }
            }
        }
        onProgress("Trash emptied", 1.0)
        return (totalFreed, totalRemoved)
    }

    /// Removes explicit caller-selected paths (used by AI Cleanup & Care) with symlink, dataless,
    /// credential, EDR, PACE, safety-whitelist, and active-file protections enforced before deletion.
    func cleanPaths(
        _ items: [(name: String, path: String, sizeBytes: Int64)],
        moveToTrash: Bool,
        onProgress: @escaping @Sendable (String, Double) -> Void
    ) async -> (freedBytes: Int64, removedCount: Int) {
        let entries = items.map { AICleanupEntry(name: $0.name, path: $0.path, sizeBytes: $0.sizeBytes, isSelected: true) }
        return await cleanAIEntries(entries, moveToTrash: moveToTrash, onProgress: onProgress)
    }

    func cleanAIEntries(
        _ entries: [AICleanupEntry],
        moveToTrash: Bool,
        now: Date = Date(),
        onProgress: @escaping @Sendable (String, Double) -> Void
    ) async -> (freedBytes: Int64, removedCount: Int) {
        let homePath = self.home
        let snapshot = await RunningAppSnapshot.capture()
        let foldersInUse = await Self.foldersInUse(home: homePath)
        let guardEngine = SafeDeleteGuard(home: homePath)

        return await Task.detached(priority: .userInitiated) {
            var freed: Int64 = 0
            var removed = 0
            let total = max(entries.count, 1)

            for (idx, entry) in entries.enumerated() {
                onProgress(entry.name, Double(idx) / Double(total))
                var entryRemovedAny = false
                let paths = entry.allPaths
                let useBatchedTrash = moveToTrash && paths.count > 10
                let fm = FileManager.default
                let batchDir = useBatchedTrash
                    ? fm.temporaryDirectory.appendingPathComponent("mirix-ai-\(UUID().uuidString)", isDirectory: true)
                    : nil
                let createdBatch = batchDir.map { (try? fm.createDirectory(at: $0, withIntermediateDirectories: true)) != nil } ?? false
                var staged: [(src: String, dst: String, size: Int64)] = []

                for (pIdx, rawPath) in paths.enumerated() {
                    let norm = Self.normalizePath(rawPath)
                    guard Self.lstatExists(norm) else { continue }
                    let isTrashItem = Self.isInsideTrash(norm, home: homePath)

                    let brainConvDir = SafeDeleteGuard.antigravityBrainConversationDir(for: norm, home: homePath)
                    if let brainConvDir {
                        guard !foldersInUse.contains(brainConvDir),
                              Self.isDirectoryStale(atPath: brainConvDir, olderThanSeconds: Self.daySeconds, now: now) else {
                            continue
                        }
                    }

                    guard guardEngine.allowsPath(
                        norm,
                        snapshot: snapshot,
                        allowExplicitAICleanupSubpaths: true,
                        allowLocalICloudInstaller: false,
                        checkRunningOwner: brainConvDir == nil,
                        checkLiveFiles: !isTrashItem
                    ) else {
                        continue
                    }

                    let actualSize = paths.count == 1
                        ? entry.sizeBytes
                        : FastDiskScanner.directorySizeSingleThread(atPath: norm)

                    if createdBatch, let batchDir, !isTrashItem {
                        let leaf = (norm as NSString).lastPathComponent
                        let prefix = brainConvDir.map { String(($0 as NSString).lastPathComponent.prefix(8)) } ?? "\(pIdx)"
                        let dest = batchDir.appendingPathComponent("\(prefix)-\(pIdx)-\(leaf)").path
                        if rename(norm, dest) == 0 {
                            staged.append((norm, dest, actualSize))
                            continue
                        }
                    }

                    _ = ShellRunner.removeItem(atPath: norm, moveToTrash: moveToTrash && !isTrashItem)
                    if !Self.lstatExists(norm) {
                        freed += actualSize
                        entryRemovedAny = true
                    }
                }
                if createdBatch, let batchDir {
                    let batchResult = Self.trashStagedBatch(staged, batchDir: batchDir)
                    if batchResult.removedCount > 0 {
                        freed += batchResult.freedBytes
                        entryRemovedAny = true
                    }
                }
                if entryRemovedAny {
                    removed += 1
                }
            }
            return (freed, removed)
        }.value
    }

    func scanAICleanup(olderThanDays: Int, now: Date = Date()) async -> (toolCount: Int, groups: [AICleanupGroup]) {
        let effectiveDays = max(1, olderThanDays)
        let unusedThresholdDays = max(effectiveDays, 30)
        let homePath = self.home
        let snapshot = await RunningAppSnapshot.capture()
        let foldersInUse = await Self.foldersInUse(home: homePath)
        let guardEngine = SafeDeleteGuard(home: homePath)

        return await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            let appSupport = "\(homePath)/Library/Application Support"
            let userCaches = "\(homePath)/Library/Caches"
            let userLogs = "\(homePath)/Library/Logs"
            var detectedTools = Set<String>()
            var cacheToolNames = Set<String>()
            var cacheEntries: [AICleanupEntry] = []
            var oldSessionEntries: [AICleanupEntry] = []
            var worktreeEntries: [AICleanupEntry] = []
            var unusedToolGroups: [AICleanupGroup] = []

            var aiCacheTargets: [(tool: String, label: String, path: String, isSelected: Bool)] = []
            func appendElectronCaches(tool: String, appDirName: String, includeCachedData: Bool = true, includeDawn: Bool = true, includeSentry: Bool = false) {
                let base = "\(appSupport)/\(appDirName)"
                aiCacheTargets.append((tool, "\(tool) Cache", "\(base)/Cache", true))
                if includeCachedData {
                    aiCacheTargets.append((tool, "\(tool) Cached Data", "\(base)/CachedData", true))
                }
                aiCacheTargets.append((tool, "\(tool) Code Cache", "\(base)/Code Cache", true))
                aiCacheTargets.append((tool, "\(tool) GPU Cache", "\(base)/GPUCache", true))
                if includeDawn {
                    aiCacheTargets.append((tool, "\(tool) Dawn Graphite Cache", "\(base)/DawnGraphiteCache", true))
                    aiCacheTargets.append((tool, "\(tool) Dawn WebGPU Cache", "\(base)/DawnWebGPUCache", true))
                }
                if includeSentry {
                    aiCacheTargets.append((tool, "\(tool) Sentry Cache", "\(base)/sentry", true))
                }
                aiCacheTargets.append((tool, "\(tool) Logs", "\(base)/logs", true))
            }

            // AI IDEs and editors
            appendElectronCaches(tool: "Cursor", appDirName: "Cursor", includeSentry: true)
            aiCacheTargets.append(("Cursor", "Cursor Cached Profiles Data", "\(appSupport)/Cursor/CachedProfilesData", true))
            aiCacheTargets.append(("Cursor", "Cursor App Logs", "\(userLogs)/Cursor", true))
            aiCacheTargets.append(("Cursor", "Cursor Snapshots", "\(homePath)/.cursor/snapshots", true))

            appendElectronCaches(tool: "Windsurf", appDirName: "Windsurf")
            aiCacheTargets.append(("Windsurf", "Windsurf CLI Logs", "\(homePath)/.codeium/windsurf/logs", true))

            appendElectronCaches(tool: "Antigravity", appDirName: "Antigravity")
            aiCacheTargets.append(("Antigravity", "Antigravity Cache", "\(userCaches)/antigravity", true))
            aiCacheTargets.append(("Antigravity", "Antigravity App Logs", "\(userLogs)/Antigravity", true))
            aiCacheTargets.append(("Antigravity", "Antigravity CLI Cache", "\(homePath)/.gemini/antigravity/cache", true))
            aiCacheTargets.append(("Antigravity", "Antigravity CLI Logs", "\(homePath)/.gemini/antigravity/log", true))

            for editor in ["Kiro", "Trae", "Void", "PearAI", "Melty"] {
                appendElectronCaches(tool: editor, appDirName: editor)
            }

            aiCacheTargets.append(("Zed", "Zed AI & Build Cache", "\(userCaches)/dev.zed.Zed", true))
            aiCacheTargets.append(("Zed", "Zed Logs", "\(userLogs)/Zed", true))

            for (tool, dirName) in [
                ("VS Code", "Code"),
                ("VS Code Insiders", "Code - Insiders"),
                ("VSCodium", "VSCodium")
            ] {
                aiCacheTargets.append((tool, "\(tool) Extension VSIXs", "\(appSupport)/\(dirName)/CachedExtensionVSIXs", true))
                aiCacheTargets.append((tool, "\(tool) Logs", "\(appSupport)/\(dirName)/logs", true))
            }

            aiCacheTargets.append(("Fleet", "Fleet Logs", "\(userLogs)/JetBrains/Fleet", true))
            aiCacheTargets.append(("Nova", "Nova Cache", "\(userCaches)/com.panic.Nova", true))
            aiCacheTargets.append(("Nova", "Nova Logs", "\(userLogs)/Nova", true))
            aiCacheTargets.append(("Sublime Text", "Sublime Text Cache", "\(userCaches)/Sublime Text", true))
            aiCacheTargets.append(("Sublime Text", "Sublime Text 3 Cache", "\(userCaches)/Sublime Text 3", true))
            aiCacheTargets.append(("Sublime Text", "Sublime Text Data Cache", "\(appSupport)/Sublime Text/Cache", true))
            aiCacheTargets.append(("Sublime Text", "Sublime Text 3 Data Cache", "\(appSupport)/Sublime Text 3/Cache", true))
            aiCacheTargets.append(("Warp", "Warp Log", "\(userLogs)/warp.log", true))

            aiCacheTargets.append(("T3 Code", "T3 Code Caches", "\(homePath)/.t3/caches", true))
            aiCacheTargets.append(("T3 Code", "T3 Code Logs", "\(homePath)/.t3/userdata/logs", true))
            aiCacheTargets.append(("T3 Code", "T3 Code Browser Artifacts", "\(homePath)/.t3/userdata/browser-artifacts", true))
            aiCacheTargets.append(("T3 Code", "T3 Code App Cache", "\(userCaches)/com.t3tools.t3code", true))
            aiCacheTargets.append(("T3 Code", "T3 Code ShipIt Cache", "\(userCaches)/com.t3tools.t3code.ShipIt", true))
            aiCacheTargets.append(("T3 Code", "T3 Code Updater Cache", "\(userCaches)/t3code-updater", true))

            // Desktop AI apps (never touching auth, chats, or models)
            appendElectronCaches(tool: "Claude", appDirName: "Claude", includeCachedData: false)
            aiCacheTargets.append(("Claude", "Claude Desktop Logs", "\(userLogs)/Claude", true))
            aiCacheTargets.append(("Claude", "Claude ShipIt Cache", "\(userCaches)/com.anthropic.claudefordesktop.ShipIt", true))

            aiCacheTargets.append(("ChatGPT", "ChatGPT Desktop Cache", "\(userCaches)/com.openai.chat", true))
            aiCacheTargets.append(("ChatGPT", "ChatGPT Desktop Logs", "\(userLogs)/com.openai.chat", true))
            aiCacheTargets.append(("Perplexity", "Perplexity Cache", "\(userCaches)/ai.perplexity.mac", true))

            appendElectronCaches(tool: "LM Studio", appDirName: "LM Studio", includeCachedData: false, includeDawn: false)
            aiCacheTargets.append(("LM Studio", "LM Studio Temp", "\(homePath)/.lmstudio/tmp", true))

            for (tool, dirName) in [
                ("Jan", "Jan"),
                ("AnythingLLM", "anythingllm-desktop"),
                ("AnythingLLM", "AnythingLLM"),
                ("Cherry Studio", "CherryStudio"),
                ("Cherry Studio", "Cherry Studio"),
                ("Msty", "Msty")
            ] {
                appendElectronCaches(tool: tool, appDirName: dirName, includeCachedData: false, includeDawn: false)
            }

            // AI CLI agents
            let cliAndHeavyTargets: [(tool: String, label: String, path: String, isSelected: Bool)] = [
                ("Claude Code", "Claude CLI Debug Logs", "\(homePath)/.claude/debug", true),
                ("Claude Code", "Claude CLI Cache", "\(homePath)/.claude/cache", true),
                ("Claude Code", "Claude Shell Snapshots", "\(homePath)/.claude/shell-snapshots", true),
                ("Claude Code", "Claude Paste Cache", "\(homePath)/.claude/paste-cache", true),
                ("Claude Code", "Claude Todos Cache", "\(homePath)/.claude/todos", true),
                ("Claude Code", "Claude Session Env", "\(homePath)/.claude/session-env", true),
                ("Claude Code", "Claude CLI Node Cache", "\(homePath)/.cache/claude-cli-nodejs", true),
                ("Claude Code", "Claude CLI Library Cache", "\(userCaches)/claude-cli-nodejs", true),
                ("Codex", "Codex Logs", "\(homePath)/.codex/log", true),
                ("Codex", "Codex Cache", "\(homePath)/.codex/cache", true),
                ("Codex", "Codex Temp", "\(homePath)/.codex/tmp", true),
                ("Codex", "Codex App Cache", "\(userCaches)/Codex", true),
                ("Codex", "Codex App Logs", "\(userLogs)/com.openai.codex", true),
                ("Codex", "Codex Runtimes Cache", "\(homePath)/.cache/codex-runtimes", false),
                ("Gemini CLI", "Gemini CLI Logs", "\(homePath)/.gemini/logs", true),
                ("OpenCode", "OpenCode Logs", "\(homePath)/.local/share/opencode/log", true),
                ("OpenCode", "OpenCode Cache", "\(homePath)/.cache/opencode", true),
                ("Aider", "Aider Cache", "\(homePath)/.cache/aider", true),
                ("Continue", "Continue Logs", "\(homePath)/.continue/logs", true),
                ("Continue", "Continue Index", "\(homePath)/.continue/index", false),
                ("Goose", "Goose Logs", "\(homePath)/.local/share/goose/logs", true),
                ("Amp", "Amp Cache", "\(homePath)/.cache/amp", true),
                ("Kimi Code", "Kimi Temp", "\(homePath)/.kimi/tmp", true),
                ("Factory Droid", "Factory Logs", "\(homePath)/.factory/logs", true),
                ("GitHub Copilot CLI", "Copilot CLI Logs", "\(homePath)/.copilot/logs", true),
                ("Pi", "Pi Agent Logs", "\(homePath)/.pi/agent/logs", true),
                ("Ollama", "Ollama Temp Blobs", "\(homePath)/.ollama/tmp", true),

                // Heavy re-downloadable MCP / browser / ML caches (always unchecked by default)
                ("HuggingFace", "HuggingFace Hub Cache", "\(homePath)/.cache/huggingface", false),
                ("PyTorch", "PyTorch Cache", "\(homePath)/.cache/torch", false),
                ("Triton", "Triton Cache", "\(homePath)/.cache/triton", false),
                ("Whisper", "Whisper Cache", "\(homePath)/.cache/whisper", false),
                ("vLLM", "vLLM Cache", "\(homePath)/.cache/vllm", false),
                ("Puppeteer", "Puppeteer Browser Cache", "\(homePath)/.cache/puppeteer", false),
                ("Playwright", "Playwright Browser Cache", "\(userCaches)/ms-playwright", false),
                ("Playwright MCP", "Playwright MCP Browser Cache", "\(userCaches)/ms-playwright-mcp", false),
                ("Selenium", "Selenium Cache", "\(homePath)/.cache/selenium", false),
                ("Codebase Memory MCP", "Codebase Memory MCP Cache", "\(homePath)/.cache/codebase-memory-mcp", false),
                ("Pyright", "Pyright Python Cache", "\(homePath)/.cache/pyright-python", false),
                ("ccusage", "ccusage Cache", "\(homePath)/.cache/ccusage", false),
                ("Serena", "Serena Logs", "\(homePath)/.serena/logs", false),
                ("ComfyUI", "ComfyUI Cache", "\(userCaches)/ComfyUI", false),

                ("Xcode / Clang", "Clang Module Cache", "\(homePath)/Library/Developer/Xcode/DerivedData/ModuleCache.noindex", true)
            ]
            aiCacheTargets.append(contentsOf: cliAndHeavyTargets)
            // Gemini CLI calls the folder of a project temporary, but its chats, memory, plans and checkpoints are there too.
            for project in (try? fm.contentsOfDirectory(atPath: "\(homePath)/.gemini/tmp")) ?? [] where !project.hasPrefix(".") {
                aiCacheTargets.append(("Gemini CLI", "Gemini CLI Logs · \(project)", "\(homePath)/.gemini/tmp/\(project)/logs", true))
            }

            var seenCachePaths = Set<String>()
            for target in aiCacheTargets where Self.lstatExists(target.path) && !Self.isSymlink(target.path) {
                detectedTools.insert(target.tool)
                let norm = Self.normalizePath(target.path)
                guard seenCachePaths.insert(norm.lowercased()).inserted else { continue }
                guard guardEngine.allowsPath(
                    norm,
                    snapshot: snapshot,
                    allowExplicitAICleanupSubpaths: true,
                    allowLocalICloudInstaller: false,
                    checkRunningOwner: true
                ) else { continue }
                let size = FastDiskScanner.directorySizeSingleThread(atPath: norm)
                if size > 100_000 {
                    let age = Self.latestModificationAgeDays(of: norm, now: now, maxDepth: 3, failSafeOnMaxDepth: false) ?? Self.ageInDays(of: norm, now: now)
                    cacheToolNames.insert(target.tool)
                    cacheEntries.append(AICleanupEntry(
                        name: target.label,
                        path: norm,
                        sizeBytes: size,
                        ageDays: age,
                        isSelected: target.isSelected
                    ))
                }
            }

            // Antigravity raw command logs (.system_generated/{steps,tasks}) and .tempmediaStorage
            // in idle conversations (24h+), keeping chats, transcripts, and markdown artifacts intact.
            let antigravityBrainEntries = Self.scanAntigravityBrainCaches(
                home: homePath,
                guardEngine: guardEngine,
                snapshot: snapshot,
                foldersInUse: foldersInUse,
                now: now
            )
            if !antigravityBrainEntries.isEmpty {
                detectedTools.insert("Antigravity")
                cacheToolNames.insert("Antigravity")
                cacheEntries.append(contentsOf: antigravityBrainEntries)
            }

            let aiToolRoots: [(name: String, path: String, protectedRoot: Bool)] = [
                ("Claude Code", "\(homePath)/.claude", true),
                ("Codex", "\(homePath)/.codex", true),
                ("Cursor", "\(homePath)/.cursor", true),
                ("Gemini CLI", "\(homePath)/.gemini", true),
                ("Antigravity", "\(homePath)/.gemini/antigravity", true),
                ("T3 Code", "\(homePath)/.t3", true),
                ("Ollama", "\(homePath)/.ollama", false),
                ("OpenCode", "\(homePath)/.opencode", false),
                ("Aider", "\(homePath)/.aider", false),
                ("Continue", "\(homePath)/.continue", false),
                ("Windsurf", "\(homePath)/.codeium", false),
                ("Factory Droid", "\(homePath)/.factory", false),
                ("Kimi Code", "\(homePath)/.kimi", false),
                ("Qwen Code", "\(homePath)/.qwen", false),
                ("Amp", "\(homePath)/.amp", false),
                ("GitHub Copilot CLI", "\(homePath)/.copilot", false)
            ]

            var extraUnusedEntries: [AICleanupEntry] = []
            for tool in aiToolRoots where Self.lstatExists(tool.path) && !Self.isSymlink(tool.path) {
                detectedTools.insert(tool.name)
                guard !tool.protectedRoot else { continue }
                let norm = Self.normalizePath(tool.path)
                guard guardEngine.allowsPath(
                    norm,
                    snapshot: snapshot,
                    allowExplicitAICleanupSubpaths: true,
                    allowLocalICloudInstaller: false,
                    checkRunningOwner: true
                ) else { continue }
                guard let days = Self.latestModificationAgeDays(of: norm, now: now, maxDepth: 3, failSafeOnMaxDepth: true),
                      days >= unusedThresholdDays else {
                    continue
                }
                let size = FastDiskScanner.directorySizeSingleThread(atPath: norm)
                if size > 500_000 {
                    if unusedToolGroups.count < 3 {
                        unusedToolGroups.append(AICleanupGroup(
                            id: "unused_\(tool.name)",
                            section: .unusedTools,
                            title: tool.name,
                            subtitle: "Unused for \(days) days, uninstalled with its sessions and settings",
                            supportsAgeFilter: false,
                            entries: [
                                AICleanupEntry(name: tool.name, path: norm, sizeBytes: size, ageDays: days, isSelected: false)
                            ]
                        ))
                    } else {
                        extraUnusedEntries.append(AICleanupEntry(name: tool.name, path: norm, sizeBytes: size, ageDays: days, isSelected: false))
                    }
                }
            }

            // Old AI sessions (unchecked by default, filtered by effectiveDays using real file timestamps).
            var titles = AISessionTitles()
            var seenClaudeSessionDirs = Set<String>()
            for store in AISessionStore.all {
                let sessions = store.sessions(in: homePath)
                if !sessions.isEmpty { detectedTools.insert(store.tool) }
                for session in sessions {
                    let full = Self.normalizePath(session)
                    guard guardEngine.allowsPath(
                        full,
                        snapshot: snapshot,
                        allowExplicitAICleanupSubpaths: true,
                        allowLocalICloudInstaller: false,
                        checkRunningOwner: true
                    ) else { continue }
                    guard var days = Self.latestModificationAgeDays(of: full, now: now, maxDepth: 3), days >= effectiveDays else { continue }
                    var size = FastDiskScanner.directorySizeSingleThread(atPath: full)
                    var extraPaths: [String] = []

                    // Claude Code keeps subagents and tool-results in a sibling <session-uuid>/ directory.
                    if store.tool == "Claude Code", full.hasSuffix(".jsonl") {
                        let siblingDir = Self.normalizePath((full as NSString).deletingPathExtension)
                        let siblingName = (siblingDir as NSString).lastPathComponent
                        if UUID(uuidString: siblingName) != nil,
                           Self.isDirectoryNoFollow(siblingDir) {
                            seenClaudeSessionDirs.insert(siblingDir.lowercased())
                            guard guardEngine.allowsPath(
                                siblingDir,
                                snapshot: snapshot,
                                allowExplicitAICleanupSubpaths: true,
                                allowLocalICloudInstaller: false,
                                checkRunningOwner: true
                            ) else { continue }
                            guard let siblingDays = Self.latestModificationAgeDays(of: siblingDir, now: now, maxDepth: 4, failSafeOnMaxDepth: true) else {
                                continue
                            }
                            days = min(days, siblingDays)
                            guard days >= effectiveDays else { continue }
                            size += FastDiskScanner.directorySizeSingleThread(atPath: siblingDir)
                            extraPaths.append(siblingDir)
                        }
                    }

                    guard size > store.smallest else { continue }
                    oldSessionEntries.append(AICleanupEntry(
                        name: "\(store.label) · \(titles.title(of: full) ?? (full as NSString).lastPathComponent)",
                        path: full,
                        extraPaths: extraPaths,
                        sizeBytes: size,
                        ageDays: days,
                        isSelected: false
                    ))
                }
            }

            // Orphaned Claude session UUID directories left behind after their .jsonl was already deleted.
            let claudeProjectsRoot = "\(homePath)/.claude/projects"
            if Self.isDirectoryNoFollow(claudeProjectsRoot),
               let projects = try? fm.contentsOfDirectory(atPath: claudeProjectsRoot) {
                for project in projects where !project.hasPrefix(".") && project != "memory" {
                    let projectPath = "\(claudeProjectsRoot)/\(project)"
                    guard Self.isDirectoryNoFollow(projectPath),
                          let entries = try? fm.contentsOfDirectory(atPath: projectPath) else { continue }
                    for entry in entries where !entry.hasPrefix(".") && entry != "memory" {
                        guard UUID(uuidString: entry) != nil else { continue }
                        let dirPath = Self.normalizePath("\(projectPath)/\(entry)")
                        guard !seenClaudeSessionDirs.contains(dirPath.lowercased()),
                              Self.isDirectoryNoFollow(dirPath),
                              !Self.lstatExists("\(dirPath).jsonl") else { continue }
                        let hasSessionContent = Self.isDirectoryNoFollow("\(dirPath)/subagents")
                            || Self.isDirectoryNoFollow("\(dirPath)/tool-results")
                        guard hasSessionContent else { continue }
                        guard guardEngine.allowsPath(
                            dirPath,
                            snapshot: snapshot,
                            allowExplicitAICleanupSubpaths: true,
                            allowLocalICloudInstaller: false,
                            checkRunningOwner: true
                        ) else { continue }
                        guard let days = Self.latestModificationAgeDays(of: dirPath, now: now, maxDepth: 4, failSafeOnMaxDepth: true),
                              days >= effectiveDays else { continue }
                        let size = FastDiskScanner.directorySizeSingleThread(atPath: dirPath)
                        guard size > 10_000 else { continue }
                        detectedTools.insert("Claude Code")
                        oldSessionEntries.append(AICleanupEntry(
                            name: "Claude · orphan session (\(entry.prefix(8)))",
                            path: dirPath,
                            sizeBytes: size,
                            ageDays: days,
                            isSelected: false
                        ))
                    }
                }
            }

            // Completed worktrees and scratch folders (unchecked by default, filtered by effectiveDays).
            let worktreeRoots: [(tool: String, label: String, path: String)] = [
                ("Codex", "Codex", "\(homePath)/.codex/worktrees"),
                ("Claude Code", "Claude", "\(homePath)/.claude/worktrees"),
                ("T3 Code", "T3 Code", "\(homePath)/.t3/worktrees"),
                ("T3 Code", "T3 Scratch", "\(homePath)/.t3/scratch"),
                ("Antigravity", "Antigravity Scratch", "\(homePath)/.gemini/antigravity/scratch")
            ]
            for root in worktreeRoots {
                guard !Self.isSymlink(root.path),
                      let dirs = try? fm.contentsOfDirectory(atPath: root.path) else { continue }
                detectedTools.insert(root.tool)
                for d in dirs where !d.hasPrefix(".") {
                    let full = Self.normalizePath("\(root.path)/\(d)")
                    guard !Self.isSymlink(full),
                          guardEngine.allowsPath(
                              full,
                              snapshot: snapshot,
                              allowExplicitAICleanupSubpaths: true,
                              allowLocalICloudInstaller: false,
                              checkRunningOwner: true
                          ) else { continue }
                    guard let days = Self.latestModificationAgeDays(
                        of: full,
                        now: now,
                        maxDepth: 6,
                        maxEntries: 4096,
                        skipDirNames: ["node_modules", ".build", ".git", "target", "DerivedData"],
                        failSafeOnMaxDepth: true
                    ), days >= effectiveDays else {
                        continue
                    }
                    let size = FastDiskScanner.directorySizeSingleThread(atPath: full)
                    if size > 100_000 {
                        worktreeEntries.append(AICleanupEntry(
                            name: "\(root.label) · \(d)",
                            path: full,
                            sizeBytes: size,
                            ageDays: days,
                            isSelected: false
                        ))
                    }
                }
            }

            var groups: [AICleanupGroup] = []

            if !cacheEntries.isEmpty {
                let toolNames = cacheToolNames.sorted().prefix(4).joined(separator: ", ")
                groups.append(AICleanupGroup(
                    id: "ai_caches",
                    section: .caches,
                    title: "Caches and temporary files",
                    subtitle: "Caches from \(toolNames), rebuilt when needed",
                    supportsAgeFilter: false,
                    entries: cacheEntries.sorted { $0.sizeBytes > $1.sizeBytes }
                ))
            }

            groups.append(AICleanupGroup(
                id: "ai_old_sessions",
                section: .sessions,
                title: "Old AI sessions",
                subtitle: oldSessionEntries.isEmpty
                    ? "No sessions unopened for over \(effectiveDays) days"
                    : "\(oldSessionEntries.count) sessions not opened for over \(effectiveDays) days",
                supportsAgeFilter: true,
                entries: oldSessionEntries.sorted { $0.sizeBytes > $1.sizeBytes }
            ))

            if !worktreeEntries.isEmpty {
                groups.append(AICleanupGroup(
                    id: "ai_worktrees",
                    section: .sessions,
                    title: "Completed worktrees & scratch",
                    subtitle: "\(worktreeEntries.count) stale worktree and scratch folders older than \(effectiveDays) days",
                    supportsAgeFilter: false,
                    entries: worktreeEntries.sorted { $0.sizeBytes > $1.sizeBytes }
                ))
            }

            groups.append(contentsOf: unusedToolGroups)
            if !extraUnusedEntries.isEmpty {
                let names = extraUnusedEntries.map(\.name).joined(separator: ", ")
                groups.append(AICleanupGroup(
                    id: "ai_more_unused",
                    section: .unusedTools,
                    title: "\(extraUnusedEntries.count) more unused tools",
                    subtitle: "\(names), each with its sessions and settings",
                    supportsAgeFilter: false,
                    entries: extraUnusedEntries
                ))
            }

            return (max(detectedTools.count, 1), groups)
        }.value
    }

    // MARK: - Layer 5 Running Process & GUI App Snapshot

    private struct RunningAppSnapshot: Sendable {
        let bundleIDs: Set<String>
        let localizedNames: Set<String>
        let executableNames: Set<String>
        let processNames: Set<String>

        static func capture() async -> RunningAppSnapshot {
            let gui = await MainActor.run { () -> (Set<String>, Set<String>, Set<String>) in
                var bids = Set<String>()
                var names = Set<String>()
                var execs = Set<String>()
                for app in NSWorkspace.shared.runningApplications {
                    if let bid = app.bundleIdentifier?.lowercased(), !bid.isEmpty {
                        bids.insert(bid)
                    }
                    if let name = app.localizedName?.lowercased(), !name.isEmpty {
                        names.insert(name)
                    }
                    if let exec = app.executableURL?.lastPathComponent.lowercased(), !exec.isEmpty {
                        execs.insert(exec)
                    }
                }
                return (bids, names, execs)
            }
            let procNames = Self.captureBSDProcessNames()
            return RunningAppSnapshot(
                bundleIDs: gui.0,
                localizedNames: gui.1,
                executableNames: gui.2,
                processNames: procNames
            )
        }

        private static func captureBSDProcessNames() -> Set<String> {
            var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
            var size = 0
            guard sysctl(&mib, UInt32(mib.count), nil, &size, nil, 0) == 0, size > 0 else {
                return []
            }
            let stride = MemoryLayout<kinfo_proc>.stride
            let capacity = (size / stride) + 16
            var procs = Array(repeating: kinfo_proc(), count: capacity)
            var actualSize = capacity * stride
            guard sysctl(&mib, UInt32(mib.count), &procs, &actualSize, nil, 0) == 0 else {
                return []
            }
            let count = actualSize / stride
            var names = Set<String>()
            names.reserveCapacity(count)
            var nameBuf = [CChar](repeating: 0, count: 256)
            for i in 0..<count {
                let pid = procs[i].kp_proc.p_pid
                guard pid > 0 else { continue }
                let written = proc_name(pid, &nameBuf, UInt32(nameBuf.count))
                if written > 0 {
                    nameBuf[min(Int(written), nameBuf.count - 1)] = 0
                    let name = String(cString: nameBuf).lowercased()
                    if !name.isEmpty {
                        names.insert(name)
                    }
                }
            }
            return names
        }

        func isAnyRunning(bundleIDs ids: [String] = [], names: [String] = [], executables: [String] = []) -> Bool {
            for id in ids {
                let lower = id.lowercased()
                if bundleIDs.contains(lower) { return true }
            }
            for n in names {
                let lower = n.lowercased()
                if localizedNames.contains(lower) || executableNames.contains(lower) || processNames.contains(lower) {
                    return true
                }
            }
            for e in executables {
                let lower = e.lowercased()
                if executableNames.contains(lower) || processNames.contains(lower) {
                    return true
                }
            }
            return false
        }

        func isOwnerLikelyRunning(forIdentifier rawName: String) -> Bool {
            let lower = rawName.lowercased()
            if bundleIDs.contains(lower) || localizedNames.contains(lower) || executableNames.contains(lower) || processNames.contains(lower) {
                return true
            }
            if bundleIDs.contains(where: { lower == $0 || lower.hasPrefix($0 + ".") }) {
                return true
            }
            let stripped = lower.hasSuffix(".savedstate") ? String(lower.dropLast(".savedstate".count)) : lower
            if bundleIDs.contains(stripped) {
                return true
            }
            // Match base app token when identifier looks like `com.vendor.AppName` (avoid short generic tokens).
            let components = stripped.split(separator: ".")
            if components.count >= 3, let last = components.last, last.count >= 4 {
                let token = String(last)
                if token != "desktop" && token != "client" && token != "helper" && token != "agent" && token != "service" {
                    if localizedNames.contains(token) || executableNames.contains(token) || processNames.contains(token) {
                        return true
                    }
                }
            }
            return false
        }
    }

    // MARK: - 5-Layer SafeDeleteGuard

    private struct SafeDeleteGuard: Sendable {
        let home: String
        let lowerHome: String
        let lowerICloudDownloadsRoot: String
        let mobileDocumentsRoot: String
        let lowerMobileDocumentsRoot: String
        let defaultWhitelistPatterns: [String]
        let userWhitelistPatterns: [String]
        let userWhitelistLoadFailed: Bool
        let nonOverridablePatterns: [String]
        let browsers: [BrowserSpec]

        // Layer 4 exact roots (case-folded for APFS safety).
        private let credentialAndPIMRoots: [String]
        private let aiAgentUserDataRoots: [String]
        private let unconditionallyBlockedAIRoots: [String]
        private let explicitAICacheSubpaths: [String]
        private let explicitAISessionWorktreeRoots: [String]
        private let nonCacheDevStateRoots: [String]
        private let hardProtectedUserCacheRoots: [String]

        private static let protectedChromiumSubstrings: [String] = [
            "/local extension settings",
            "/sync extension settings",
            "/managed extension settings",
            "/extension state",
            "/extension rules",
            "/extension scripts",
            "/service worker/scriptcache",
            "/service worker/database"
        ]

        private static let protectedServiceWorkerDomains: [String] = [
            "capcut.com",
            "photopea.com",
            "pixlr.com",
            "docs.google.com",
            "sheets.google.com",
            "slides.google.com",
            "drive.google.com",
            "mail.google.com",
            "github.com",
            "gitlab.com",
            "codepen.io",
            "codesandbox.io",
            "replit.com",
            "stackblitz.com",
            "notion.so",
            "figma.com",
            "linear.app",
            "excalidraw.com"
        ]

        private static let paceAudioBundleTokens: [String] = [
            "com.avid.",
            "com.paceap.",
            "com.native-instruments",
            "com.fabfilter.",
            "com.izotope."
        ]

        private static let paceAudioPathTokens: [String] = [
            "ilok",
            "coreaudio",
            "/library/audio/plug-ins",
            "native instruments",
            "izotope",
            "pace anti-piracy",
            "pace license"
        ]

        private static let edrPrefixes: [String] = [
            "com.crowdstrike.",
            "com.sentinelone.",
            "com.sentinel-labs.",
            "com.eset.",
            "com.jamf.",
            "com.jamfsoftware.",
            "com.alibaba.security.",
            "com.paloaltonetworks.",
            "com.cisco.anyconnect",
            "com.cisco.secureclient"
        ]

        private static let passwordManagerTokens: [String] = [
            "1password",
            "bitwarden",
            "keepassxc"
        ]

        private static let protectedSystemPrefixes: [String] = [
            "com.apple.systempreferences",
            "com.apple.systemsettings",
            "com.apple.controlcenter",
            "com.apple.finder",
            "com.apple.dock",
            "com.apple.notes",
            "com.apple.networkextension",
            "com.apple.e5rt",
            "com.apple.fontregistry",
            "com.apple.spotlight",
            "com.apple.cloudkit"
        ]

        private static let protectedSystemComponentNames: Set<String> = [
            "systemsettings",
            "controlcenter",
            "finder",
            "dock",
            "networkextension"
        ]

        init(home: String) {
            self.home = home
            let listed = CleanService.browserSpecs(home: home)
            self.browsers = listed + CleanService.unlistedBrowserSpecs(home: home, listed: listed)
            let lowerHome = home.lowercased()
            self.lowerHome = lowerHome
            self.mobileDocumentsRoot = "\(home)/Library/Mobile Documents"
            self.lowerMobileDocumentsRoot = "\(lowerHome)/library/mobile documents"
            self.lowerICloudDownloadsRoot = "\(lowerHome)/library/mobile documents/com~apple~clouddocs/downloads"

            // Layer 2: default whitelist entries (case-folded for APFS matching).
            self.defaultWhitelistPatterns = [
                "\(home)/Library/Caches/ms-playwright",
                "\(home)/Library/Caches/ComfyUI",
                "\(home)/Library/Caches/camoufox*",
                "\(home)/Library/Caches/Cypress*",
                "\(home)/.gradle/caches/*",
                "\(home)/.gradle/daemon/*",
                "\(home)/.ollama/models/*",
                "\(home)/Library/Caches/com.nssurge.surge-mac/*",
                "\(home)/Library/Application Support/com.nssurge.surge-mac/*",
                "\(home)/Library/Caches/org.R-project.R/R/renv/*",
                "\(home)/Library/Caches/JetBrains*",
                "\(home)/Library/Caches/com.jetbrains.toolbox*",
                "\(home)/Library/Caches/tealdeer/tldr-pages",
                "\(home)/Library/Caches/tlrc",
                "\(home)/Library/Application Support/JetBrains*",
                "\(home)/Library/Caches/com.apple.finder",
                "\(home)/Library/Mobile Documents*"
            ].map { $0.lowercased() }

            let loaded = Self.loadOptionalUserWhitelist(home: home)
            self.userWhitelistPatterns = loaded.patterns
            self.userWhitelistLoadFailed = loaded.loadFailed

            // Layer 3: non-overridable safety whitelist entries (case-folded for APFS matching).
            self.nonOverridablePatterns = [
                "\(home)/Library/Caches/com.apple.FontRegistry*",
                "\(home)/Library/Caches/com.apple.spotlight*",
                "\(home)/Library/Caches/CloudKit*",
                "\(home)/Library/Caches/kitty",
                "\(home)/Library/Caches/pypoetry/virtualenvs*",
                "\(home)/Library/Caches/org.R-project.R/R/renv/*",
                "\(home)/Library/Caches/pnpm/dlx*",
                "\(home)/Library/Caches/pdm/packages*",
                "\(home)/Library/Caches/pdm/plugins*",
                "\(home)/Library/Caches/llama.cpp",
                "\(home)/Library/Caches/Buzz"
            ].map { $0.lowercased() }

            self.hardProtectedUserCacheRoots = [
                "ms-playwright-mcp",
                "deno",
                "mbx",
                "coursier",
                "cua-driver",
                "org.zellij-contributors.zellij",
                "docker-secrets-engine",
                "gippseudonymousid",
                "cctclearcutlogger",
                "com.apple.containermanagerd",
                "com.apple.homed",
                "com.apple.homekit",
                "com.apple.ap.adprivacyd",
                "familycircle"
            ].map { "\(lowerHome)/library/caches/\($0)" }

            self.credentialAndPIMRoots = [
                "\(lowerHome)/.ssh",
                "\(lowerHome)/.gnupg",
                "\(lowerHome)/.aws",
                "\(lowerHome)/library/accounts",
                "\(lowerHome)/library/keychains",
                "\(lowerHome)/library/mail",
                "\(lowerHome)/library/calendars",
                "\(lowerHome)/library/contacts"
            ]

            self.aiAgentUserDataRoots = [
                "\(lowerHome)/.claude",
                "\(lowerHome)/.claude.json",
                "\(lowerHome)/claude",
                "\(lowerHome)/.codex",
                "\(lowerHome)/.grok/sessions",
                "\(lowerHome)/.gemini",
                "\(lowerHome)/.t3",
                "\(lowerHome)/library/logs/com.openai.codex"
            ]

            self.unconditionallyBlockedAIRoots = [
                "\(lowerHome)/.gemini/antigravity/conversations",
                "\(lowerHome)/.gemini/antigravity/brain",
                "\(lowerHome)/.gemini/antigravity/bin",
                "\(lowerHome)/.gemini/antigravity/builtin",
                "\(lowerHome)/.gemini/antigravity/mcp",
                "\(lowerHome)/.gemini/antigravity/annotations",
                "\(lowerHome)/.gemini/antigravity/conversation_summaries.db",
                "\(lowerHome)/.claude/file-history",
                "\(lowerHome)/.claude/history.jsonl",
                "\(lowerHome)/.codex/auth.json",
                "\(lowerHome)/.t3/userdata/providers",
                "\(lowerHome)/.t3/userdata/attachments",
                "\(lowerHome)/.t3/projects",
                "\(lowerHome)/.t3/tools",
                "\(lowerHome)/.t3/bin"
            ]

            self.explicitAICacheSubpaths = [
                "\(lowerHome)/.gemini/logs",
                "\(lowerHome)/.gemini/antigravity/cache",
                "\(lowerHome)/.gemini/antigravity/log",
                "\(lowerHome)/.claude/debug",
                "\(lowerHome)/.claude/cache",
                "\(lowerHome)/.claude/shell-snapshots",
                "\(lowerHome)/.claude/paste-cache",
                "\(lowerHome)/.claude/todos",
                "\(lowerHome)/.claude/session-env",
                "\(lowerHome)/.codex/log",
                "\(lowerHome)/.codex/cache",
                "\(lowerHome)/.codex/tmp",
                "\(lowerHome)/library/logs/com.openai.codex",
                "\(lowerHome)/.t3/caches",
                "\(lowerHome)/.t3/userdata/logs",
                "\(lowerHome)/.t3/userdata/browser-artifacts"
            ]

            self.explicitAISessionWorktreeRoots = [
                "\(lowerHome)/.codex/sessions",
                "\(lowerHome)/.codex/worktrees",
                "\(lowerHome)/.claude/worktrees",
                "\(lowerHome)/.t3/worktrees",
                "\(lowerHome)/.t3/scratch",
                "\(lowerHome)/.gemini/antigravity/scratch"
            ]

            self.nonCacheDevStateRoots = [
                "\(lowerHome)/.prometheus/data",
                "\(lowerHome)/.jupyter/runtime",
                "\(lowerHome)/.yarn/berry/cache",
                "\(lowerHome)/.npm/_npx",
                "\(lowerHome)/.orbstack",
                "\(lowerHome)/library/unity",
                "\(lowerHome)/library/application support/epic"
            ]
        }

        private static func loadOptionalUserWhitelist(home: String) -> (patterns: [String], loadFailed: Bool) {
            let candidates = [
                "\(home)/.config/mirix/whitelist",
                "\(home)/.config/mole/whitelist"
            ]
            var patterns: [String] = []
            var seen = Set<String>()
            var loadFailed = false

            for file in candidates {
                var lst = stat()
                if lstat(file, &lst) != 0 {
                    if errno == ENOENT {
                        continue
                    }
                    loadFailed = true
                    continue
                }
                // Follow valid symlinks to regular files; fail closed on broken symlinks or non-regular files.
                var st = stat()
                guard stat(file, &st) == 0,
                      (st.st_mode & S_IFMT) == S_IFREG else {
                    loadFailed = true
                    continue
                }
                let content: String
                do {
                    content = try String(contentsOfFile: file, encoding: .utf8)
                } catch {
                    loadFailed = true
                    continue
                }

                for rawLine in content.components(separatedBy: .newlines) {
                    let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
                    if trimmed == "FINDER_METADATA" || trimmed == "DS_STORE" { continue }

                    var expanded = trimmed
                    if expanded == "~" {
                        expanded = home
                    } else if expanded.hasPrefix("~/") {
                        expanded = home + String(expanded.dropFirst(1))
                    } else if expanded == "$HOME" || expanded == "${HOME}" {
                        expanded = home
                    } else if expanded.hasPrefix("${HOME}/") {
                        expanded = home + String(expanded.dropFirst("${HOME}".count))
                    } else if expanded.hasPrefix("$HOME/") {
                        expanded = home + String(expanded.dropFirst("$HOME".count))
                    }
                    expanded = expanded.replacingOccurrences(of: "${HOME}", with: home)
                    if expanded.contains("$HOME") {
                        expanded = expanded.replacingOccurrences(
                            of: #"\$HOME(?=/|$)"#,
                            with: home,
                            options: .regularExpression
                        )
                    }
                    while expanded.contains("//") {
                        expanded = expanded.replacingOccurrences(of: "//", with: "/")
                    }
                    while expanded.count > 1 && expanded.hasSuffix("/") {
                        expanded.removeLast()
                    }
                    guard expanded.hasPrefix("/"),
                          expanded.rangeOfCharacter(from: .controlCharacters) == nil,
                          !expanded.contains("\0") else {
                        continue
                    }
                    let lower = expanded.lowercased()
                    if seen.insert(lower).inserted {
                        patterns.append(lower)
                    }
                }
            }
            return (patterns, loadFailed)
        }

        /// Matches only regenerable raw command logs and temp media inside an Antigravity brain UUID folder:
        /// `<brainRoot>/<uuid>/.system_generated/{steps,tasks}` or `<brainRoot>/<uuid>/.tempmediaStorage`.
        /// Never matches conversations, markdown artifacts, transcripts, or scratch.
        static func antigravityBrainConversationDir(for rawPath: String, home: String) -> String? {
            let norm = CleanService.normalizePath(rawPath)
            let normHome = CleanService.normalizePath(home)
            let lowerPath = norm.lowercased()
            let lowerHome = normHome.lowercased()
            let allowedSuffixes = [
                "/.system_generated/steps",
                "/.system_generated/tasks",
                "/.tempmediastorage"
            ]
            guard let matchedSuffix = allowedSuffixes.first(where: { lowerPath.hasSuffix($0) }) else {
                return nil
            }
            let convLower = String(lowerPath.dropLast(matchedSuffix.count))
            let convOriginal = String(norm.dropLast(matchedSuffix.count))
            let uuidPart = (convLower as NSString).lastPathComponent
            guard UUID(uuidString: uuidPart) != nil else { return nil }
            let brainLower = (convLower as NSString).deletingLastPathComponent

            if brainLower == "\(lowerHome)/.gemini/antigravity/brain" {
                return convOriginal
            }
            let t3Prefix = "\(lowerHome)/.t3/userdata/providers/antigravity/"
            if brainLower.hasPrefix(t3Prefix) && brainLower.hasSuffix("/antigravity-acp/brain") {
                let profile = String(brainLower.dropFirst(t3Prefix.count).dropLast("/antigravity-acp/brain".count))
                if !profile.isEmpty && !profile.contains("/") && !profile.hasPrefix(".") {
                    return convOriginal
                }
            }
            return nil
        }

        func isUserWhitelisted(_ rawPath: String) -> Bool {
            guard !userWhitelistPatterns.isEmpty else { return false }
            return Self.matchesAnyPattern(lowerPath: CleanService.normalizePath(rawPath).lowercased(), lowerPatterns: userWhitelistPatterns)
        }

        func allowsPath(
            _ rawPath: String,
            snapshot: RunningAppSnapshot,
            allowExplicitAICleanupSubpaths: Bool = false,
            allowLocalICloudInstaller: Bool = false,
            allowUnusedData: Bool = false,
            checkRunningOwner: Bool = true,
            checkLiveFiles: Bool = true
        ) -> Bool {
            // Fail closed if an existing user whitelist could not be loaded or read.
            guard !userWhitelistLoadFailed else { return false }

            // Layer 1: Path sanity, critical system subtrees, symlink guard, SF_DATALESS, Mobile Documents.
            guard rawPath.hasPrefix("/"),
                  !rawPath.contains("\0"),
                  !rawPath.contains("\n"),
                  !rawPath.contains("\r"),
                  rawPath.rangeOfCharacter(from: .controlCharacters) == nil else {
                return false
            }
            let components = rawPath.split(separator: "/")
            if components.contains("..") || components.contains(".") {
                return false
            }
            let path = CleanService.normalizePath(rawPath)
            guard ShellRunner.isSafeRemovalPath(path),
                  !CleanService.isCriticalSystemDeletionPath(path, home: home) else {
                return false
            }

            var st = stat()
            guard lstat(path, &st) == 0 else { return false }
            let mode = st.st_mode & S_IFMT
            if mode == S_IFLNK || mode == S_IFSOCK { return false }
            if (st.st_flags & CleanService.sfDataless) != 0 { return false }
            if CleanService.hasSymlinkAncestor(path: path) { return false }

            let lowerPath = path.lowercased()
            let lowerName = (lowerPath as NSString).lastPathComponent
            let lowerComponents = lowerPath.split(separator: "/").map(String.init)

            let isICloudPath = lowerPath == lowerMobileDocumentsRoot || lowerPath.hasPrefix(lowerMobileDocumentsRoot + "/")
            let isPermittedICloudInstaller = allowLocalICloudInstaller
                && mode == S_IFREG
                && lowerPath.hasPrefix(lowerICloudDownloadsRoot + "/")
            if isICloudPath && !isPermittedICloudInstaller {
                return false
            }

            let playwrightRoots = [
                "\(lowerHome)/library/caches/ms-playwright",
                "\(lowerHome)/library/caches/ms-playwright-mcp"
            ]
            let isAllowedPlaywrightCache = allowExplicitAICleanupSubpaths && playwrightRoots.contains {
                lowerPath == $0 || lowerPath.hasPrefix($0 + "/")
            }
            let comfyUICacheRoot = "\(lowerHome)/library/caches/comfyui"
            let isAllowedComfyUICache = allowExplicitAICleanupSubpaths && (
                lowerPath == comfyUICacheRoot || lowerPath.hasPrefix(comfyUICacheRoot + "/")
            )

            // Settings of an IDE version that is not installed. The rest of the JetBrains folder stays protected.
            let isUnusedIDEFolder = allowUnusedData
                && LeftoverScanner.isVersionedIDEFolder((path as NSString).lastPathComponent)
                && lowerComponents.dropLast().last == "jetbrains"

            // Layer 2: default whitelist patterns + optional user patterns (case-folded).
            if !isPermittedICloudInstaller && !isAllowedPlaywrightCache && !isAllowedComfyUICache && !isUnusedIDEFolder {
                if Self.matchesAnyPattern(lowerPath: lowerPath, lowerPatterns: defaultWhitelistPatterns) {
                    return false
                }
            }
            if Self.matchesAnyPattern(lowerPath: lowerPath, lowerPatterns: userWhitelistPatterns) {
                return false
            }

            let resolvedContainerID = CleanService.containerMetadataIdentifier(forPath: path, home: home)
            let lowerContainerID = resolvedContainerID?.lowercased()
            if let lowerContainerID {
                let virtualContainerPath = "\(lowerHome)/library/containers/\(lowerContainerID)"
                if Self.matchesAnyPattern(lowerPath: virtualContainerPath, lowerPatterns: defaultWhitelistPatterns)
                    || Self.matchesAnyPattern(lowerPath: virtualContainerPath, lowerPatterns: userWhitelistPatterns) {
                    return false
                }
            }

            // Layer 3: non-overridable safety whitelist patterns (ALWAYS blocked, case-folded).
            if Self.matchesAnyPattern(lowerPath: lowerPath, lowerPatterns: nonOverridablePatterns) {
                return false
            }

            // Layer 4: Hard protections (case-folded for APFS).
            for root in hardProtectedUserCacheRoots {
                if isAllowedPlaywrightCache && root.hasSuffix("/ms-playwright-mcp") {
                    continue
                }
                if lowerPath == root || lowerPath.hasPrefix(root + "/") || root.hasPrefix(lowerPath + "/") {
                    return false
                }
            }

            // Credentials & PIM.
            for root in credentialAndPIMRoots {
                if lowerPath == root || lowerPath.hasPrefix(root + "/") || root.hasPrefix(lowerPath + "/") {
                    return false
                }
            }
            if lowerComponents.contains(".ssh") || lowerComponents.contains(".gnupg") || lowerComponents.contains(".aws") {
                return false
            }

            // AI coding agent user data.
            if !allowExplicitAICleanupSubpaths {
                for root in aiAgentUserDataRoots {
                    if lowerPath == root || lowerPath.hasPrefix(root + "/") || root.hasPrefix(lowerPath + "/") {
                        return false
                    }
                }
            } else {
                // Keep ancestor protection so top-level dirs like ~/.gemini can never wipe ~/.gemini/antigravity.
                for root in aiAgentUserDataRoots where root.hasPrefix(lowerPath + "/") {
                    return false
                }
                // Unconditionally block non-rebuildable AI state/history/auth roots,
                // except explicitly scoped Antigravity raw command logs & temp media inside brain/<uuid>/.
                let isAllowedAntigravityBrainCache = Self.antigravityBrainConversationDir(for: path, home: home) != nil
                if !isAllowedAntigravityBrainCache {
                    for root in unconditionallyBlockedAIRoots {
                        if lowerPath == root || lowerPath.hasPrefix(root + "/") || root.hasPrefix(lowerPath + "/") {
                            return false
                        }
                    }
                }
                // Unconditionally block ~/.codex/state_*.sqlite* and ~/.t3/userdata/statev2.sqlite* and conversation_summaries.db*.
                if lowerPath.hasPrefix("\(lowerHome)/.codex/") && fnmatch("state_*.sqlite*", lowerName, FNM_CASEFOLD) == 0 {
                    return false
                }
                if lowerPath.hasPrefix("\(lowerHome)/.t3/userdata/") && fnmatch("statev2.sqlite*", lowerName, FNM_CASEFOLD) == 0 {
                    return false
                }
                if lowerPath.hasPrefix("\(lowerHome)/.gemini/antigravity/") && fnmatch("conversation_summaries.db*", lowerName, FNM_CASEFOLD) == 0 {
                    return false
                }

                // Inside aiAgentUserDataRoots, permit only strict safe cache subpaths, scoped session/worktree descendants,
                // Antigravity raw command logs/temp media, or Claude transcripts & their sibling UUID session dirs (never memory/).
                let touchesProtectedAIRoot = aiAgentUserDataRoots.contains {
                    lowerPath == $0 || lowerPath.hasPrefix($0 + "/")
                }
                if touchesProtectedAIRoot {
                    let isAllowedCache = explicitAICacheSubpaths.contains {
                        lowerPath == $0 || lowerPath.hasPrefix($0 + "/")
                    }
                    let isAllowedSessionOrWorktree = explicitAISessionWorktreeRoots.contains {
                        lowerPath.hasPrefix($0 + "/")
                    }
                    let claudeProjectsPrefix = "\(lowerHome)/.claude/projects/"
                    let isAllowedClaudeTranscript: Bool = {
                        guard lowerPath.hasPrefix(claudeProjectsPrefix) else { return false }
                        let tail = String(lowerPath.dropFirst(claudeProjectsPrefix.count))
                        let tailParts = tail.split(separator: "/")
                        guard tailParts.count == 2, tailParts[0] != "memory", tailParts[1] != "memory" else {
                            return false
                        }
                        if mode == S_IFREG && lowerName.hasSuffix(".jsonl") {
                            return true
                        }
                        if mode == S_IFDIR && UUID(uuidString: lowerName) != nil {
                            return true
                        }
                        return false
                    }()
                    let isAllowedGeminiPath = ["chats/session-*", "logs"].contains {
                        fnmatch("\(lowerHome)/.gemini/tmp/*/\($0)", lowerPath, FNM_PATHNAME) == 0
                    }
                    if !isAllowedCache && !isAllowedSessionOrWorktree && !isAllowedClaudeTranscript && !isAllowedGeminiPath && !isAllowedAntigravityBrainCache {
                        return false
                    }
                }
            }

            // Non-cache dev state (and ancestors so ~/.npm or ~/.yarn is never wiped wholesale).
            for root in nonCacheDevStateRoots {
                if lowerPath == root || lowerPath.hasPrefix(root + "/") || root.hasPrefix(lowerPath + "/") {
                    return false
                }
            }
            if lowerPath.contains("group.dev.kdrag0n.orbstack") {
                return false
            }

            // Chromium extension & Service Worker state.
            for forbidden in Self.protectedChromiumSubstrings {
                if lowerPath.contains(forbidden) || lowerPath.hasSuffix(String(forbidden.dropFirst())) {
                    return false
                }
            }
            if lowerPath.hasSuffix("/service worker") || lowerPath.hasSuffix("/service worker/cachestorage") {
                return false
            }
            if lowerPath.contains("/service worker/cachestorage/") {
                if Self.isProtectedServiceWorkerCacheEntry(path: path) {
                    return false
                }
            }

            // Compiled ML model caches & critical Apple components.
            if mode == S_IFDIR && CleanService.lstatExists("\(path)/com.apple.e5rt.e5bundlecache") {
                return false
            }
            if lowerPath.contains("/com.apple.e5rt.e5bundlecache") {
                return false
            }
            for prefix in Self.protectedSystemPrefixes {
                if lowerName.hasPrefix(prefix)
                    || lowerComponents.contains(where: { $0.hasPrefix(prefix) })
                    || (lowerContainerID?.hasPrefix(prefix) == true) {
                    return false
                }
            }
            if Self.protectedSystemComponentNames.contains(lowerName) {
                return false
            }

            // PACE / iLok / Audio DRM (strip /Users/<user> prefix so usernames like "david" never trigger).
            let audioCheckPath = Self.stripUsersHomePrefix(lowerPath, lowerHome: lowerHome)
            let audioComponents = audioCheckPath.split(separator: "/").map(String.init)
            for token in Self.paceAudioBundleTokens {
                if audioComponents.contains(where: { $0.hasPrefix(token) || $0.contains(".\(token)") })
                    || (lowerContainerID.map { $0.hasPrefix(token) || $0.contains(".\(token)") } == true) {
                    return false
                }
            }
            for token in Self.paceAudioPathTokens {
                if audioCheckPath.contains(token) {
                    return false
                }
            }

            // Endpoint Security / EDR prefixes.
            for prefix in Self.edrPrefixes {
                if lowerName.hasPrefix(prefix)
                    || lowerComponents.contains(where: { $0.hasPrefix(prefix) })
                    || (lowerContainerID?.hasPrefix(prefix) == true) {
                    return false
                }
            }

            // Password managers (never block downloaded installer archives inside Homebrew's download cache).
            let brewDownloadsPrefix = "\(lowerHome)/library/caches/homebrew/downloads/"
            let isHomebrewDownloadArchive = mode == S_IFREG
                && lowerPath.hasPrefix(brewDownloadsPrefix)
                && !lowerPath.dropFirst(brewDownloadsPrefix.count).contains("/")
                && !lowerName.hasSuffix(".incomplete")
            if !isHomebrewDownloadArchive {
                for token in Self.passwordManagerTokens {
                    if lowerName.contains(token)
                        || lowerComponents.contains(where: { $0.contains(token) })
                        || (lowerContainerID?.contains(token) == true) {
                        return false
                    }
                }
            }

            // Layer 4/5 filesystem checks: live UNIX sockets, active SQLite sidecars, compiled model caches.
            // Unused data is proven idle by its age instead: a removed app leaves its database journals behind forever.
            if checkLiveFiles && !allowUnusedData {
                if mode == S_IFDIR {
                    if CleanService.containsLiveSocketOrActiveSQLite(atPath: path, maxDepth: 2) {
                        return false
                    }
                } else if CleanService.fileHasActiveSQLiteSidecar(atPath: path) {
                    return false
                }
            }

            // Layer 5: Running-app & lock guard (checks both path owner and leaf identifier).
            if checkRunningOwner {
                if CleanService.isPathOwnerRunning(path: path, home: home, browsers: browsers, snapshot: snapshot) {
                    return false
                }
            }

            return true
        }

        private static func stripUsersHomePrefix(_ lowerPath: String, lowerHome: String) -> String {
            if lowerPath == lowerHome {
                return "/"
            }
            if lowerPath.hasPrefix(lowerHome + "/") {
                return String(lowerPath.dropFirst(lowerHome.count))
            }
            if lowerPath.hasPrefix("/users/") {
                let parts = lowerPath.split(separator: "/", omittingEmptySubsequences: true)
                if parts.count >= 2 && parts[0] == "users" {
                    if parts.count == 2 { return "/" }
                    return "/" + parts.dropFirst(2).joined(separator: "/")
                }
            }
            return lowerPath
        }

        static func isProtectedServiceWorkerCacheEntry(path: String) -> Bool {
            let lower = path.lowercased()
            for domain in protectedServiceWorkerDomains {
                if lower.contains(domain) { return true }
            }
            // Chromium stores origins inside `CacheStorage/<hash>/index.txt`; fail closed if path shape or file is unexpected.
            guard let range = path.range(of: "/Service Worker/CacheStorage/", options: .caseInsensitive) else {
                return true
            }
            let tail = String(path[range.upperBound...])
            guard let firstComponent = tail.split(separator: "/").first, !firstComponent.isEmpty else {
                return true
            }
            let originDir = String(path[..<range.upperBound]) + String(firstComponent)
            let indexPath = "\(originDir)/index.txt"
            let fd = open(indexPath, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
            guard fd >= 0 else {
                return true
            }
            defer { close(fd) }
            var st = stat()
            guard fstat(fd, &st) == 0,
                  (st.st_mode & S_IFMT) == S_IFREG,
                  (st.st_flags & CleanService.sfDataless) == 0 else {
                return true
            }
            let maxRead = 65_536
            var buf = [UInt8](repeating: 0, count: maxRead)
            let bytesRead = read(fd, &buf, maxRead)
            guard bytesRead > 0 else {
                return true
            }
            let text = String(decoding: buf[0..<bytesRead], as: UTF8.self).lowercased()
            for domain in protectedServiceWorkerDomains {
                if text.contains(domain) { return true }
            }
            return false
        }

        private static func matchesAnyPattern(lowerPath: String, lowerPatterns: [String]) -> Bool {
            for pattern in lowerPatterns {
                if matchesPattern(lowerPath: lowerPath, lowerPattern: pattern) {
                    return true
                }
            }
            return false
        }

        private static func matchesPattern(lowerPath: String, lowerPattern: String) -> Bool {
            if fnmatch(lowerPattern, lowerPath, FNM_CASEFOLD | FNM_PATHNAME) == 0 {
                return true
            }
            let hasGlob = lowerPattern.contains("*") || lowerPattern.contains("?") || lowerPattern.contains("[")
            if !hasGlob {
                // Exact directory pattern protects itself, its descendants, and its ancestors.
                return lowerPath == lowerPattern
                    || lowerPath.hasPrefix(lowerPattern + "/")
                    || lowerPattern.hasPrefix(lowerPath + "/")
            }

            // Segment-by-segment glob matching covering exact, descendant, and ancestor matches.
            let pathSegs = lowerPath.split(separator: "/").map(String.init)
            let patSegs = lowerPattern.split(separator: "/").map(String.init)
            guard !pathSegs.isEmpty && !patSegs.isEmpty else { return false }

            let commonCount = min(pathSegs.count, patSegs.count)
            for i in 0..<commonCount {
                if fnmatch(patSegs[i], pathSegs[i], FNM_CASEFOLD) != 0 {
                    return false
                }
            }
            // All shared prefix segments matched: exact (==), ancestor (<), or descendant (>).
            return true
        }
    }

    // MARK: - Category 1 (Part A): Trash

    private static func scanTrash(home: String) async -> [CleanItem] {
        let dir = normalizePath("\(home)/.Trash")
        var trashSt = stat()
        guard lstat(dir, &trashSt) == 0,
              (trashSt.st_mode & S_IFMT) == S_IFDIR,
              !hasSymlinkAncestor(path: dir),
              let entries = try? FileManager.default.contentsOfDirectory(atPath: dir) else {
            return []
        }

        var candidates: [String] = []
        for entry in entries where entry != ".DS_Store" && entry != ".localized" {
            let full = "\(dir)/\(entry)"
            guard isSafeTrashChild(full, home: home) else { continue }
            candidates.append(full)
        }

        let sizes = await parallelSizes(paths: candidates)
        var items: [CleanItem] = []
        for (path, size) in zip(candidates, sizes) where size >= 0 {
            let name = (path as NSString).lastPathComponent
            items.append(CleanItem(
                name: name,
                path: path,
                sizeBytes: size,
                detail: "~/.Trash/\(name)",
                requiresAdmin: needsAdminPrivilege(path: path),
                action: .removePath,
                isSelected: true
            ))
        }
        return items.sorted { $0.sizeBytes > $1.sizeBytes }
    }

    // MARK: - Category 1 (Part C): Temporary Files (/private/tmp & $TMPDIR)

    private static func scanTempFiles(
        home: String,
        sysTmp: String = "/private/tmp",
        now: Date = Date(),
        foldersInUse: FoldersInUse,
        guardEngine: SafeDeleteGuard,
        snapshot: RunningAppSnapshot
    ) async -> [CleanItem] {
        let fm = FileManager.default
        let tenMinutes: TimeInterval = 600
        let sixtyMinutes: TimeInterval = 3600
        let claudeTmpDirName = "claude-\(geteuid())"
        var pending: [(name: String, path: String, detail: String, requiresAdmin: Bool, minBytes: Int64)] = []

        // 1. /private/tmp direct children
        if isDirectoryNoFollow(sysTmp), let entries = try? fm.contentsOfDirectory(atPath: sysTmp) {
            for entry in entries {
                if entry.hasPrefix(".") || entry.hasPrefix("com.apple.launchd.") || entry == "powerlog" {
                    continue
                }
                let full = normalizePath("\(sysTmp)/\(entry)")
                var st = stat()
                guard lstat(full, &st) == 0 else { continue }
                let mode = st.st_mode & S_IFMT
                if mode == S_IFLNK || mode == S_IFSOCK || (st.st_flags & sfDataless) != 0 {
                    continue
                }
                let minAge = st.st_uid != geteuid() ? daySeconds : tenMinutes
                let age = ageSeconds(of: full, now: now)
                if mode == S_IFDIR {
                    let wholeDirStale = !foldersInUse.contains(full) && isDirectoryStale(atPath: full, olderThanSeconds: minAge, now: now)
                    if !wholeDirStale {
                        // Claude Code stores per-project/session scratch dirs under /private/tmp/claude-<uid>/.
                        // While one session is active, inspect older inactive project/session subfolders inside.
                        if entry == claudeTmpDirName, st.st_uid == geteuid(),
                           let projects = try? fm.contentsOfDirectory(atPath: full) {
                            for project in projects where !project.hasPrefix(".") {
                                let projPath = normalizePath("\(full)/\(project)")
                                guard isDirectoryNoFollow(projPath) else { continue }
                                if !foldersInUse.contains(projPath),
                                   isDirectoryStale(atPath: projPath, olderThanSeconds: sixtyMinutes, now: now),
                                   guardEngine.allowsPath(projPath, snapshot: snapshot, checkRunningOwner: false, checkLiveFiles: true) {
                                    let projAge = ageSeconds(of: projPath, now: now)
                                    pending.append(("Claude Temp · \(project)", projPath, "\(projPath) · \(formatAge(seconds: projAge))", false, 100_000))
                                    continue
                                }
                                guard let sessions = try? fm.contentsOfDirectory(atPath: projPath) else { continue }
                                for session in sessions where !session.hasPrefix(".") {
                                    let sessPath = normalizePath("\(projPath)/\(session)")
                                    guard isDirectoryNoFollow(sessPath),
                                          !foldersInUse.contains(sessPath),
                                          isDirectoryStale(atPath: sessPath, olderThanSeconds: sixtyMinutes, now: now),
                                          guardEngine.allowsPath(sessPath, snapshot: snapshot, checkRunningOwner: false, checkLiveFiles: true) else {
                                        continue
                                    }
                                    let sessAge = ageSeconds(of: sessPath, now: now)
                                    pending.append(("Claude Session Temp · \(session)", sessPath, "\(sessPath) · \(formatAge(seconds: sessAge))", false, 100_000))
                                }
                            }
                        }
                        continue
                    }
                } else {
                    guard age >= minAge else { continue }
                }
                guard guardEngine.allowsPath(full, snapshot: snapshot, checkRunningOwner: true, checkLiveFiles: true) else {
                    continue
                }
                let ageLabel = formatAge(seconds: age)
                pending.append((entry, full, "\(full) · \(ageLabel)", needsAdminPrivilege(path: full), 1))
            }
        }

        // 2. User $TMPDIR (normalized under /private/var/folders/.../T)
        if let rawTmp = canonicalizePath(NSTemporaryDirectory()),
           rawTmp != sysTmp,
           isDirectoryNoFollow(rawTmp),
           let entries = try? fm.contentsOfDirectory(atPath: rawTmp) {
            for entry in entries {
                if entry.hasPrefix(".") || entry.hasPrefix("com.apple.") || entry == "TemporaryItems" {
                    continue
                }
                let full = normalizePath("\(rawTmp)/\(entry)")
                var st = stat()
                guard lstat(full, &st) == 0 else { continue }
                let mode = st.st_mode & S_IFMT
                if mode == S_IFLNK || mode == S_IFSOCK || (st.st_flags & sfDataless) != 0 {
                    continue
                }
                let age = ageSeconds(of: full, now: now)
                if mode == S_IFDIR {
                    guard !foldersInUse.contains(full), isDirectoryStale(atPath: full, olderThanSeconds: sixtyMinutes, now: now) else { continue }
                } else {
                    guard age >= sixtyMinutes else { continue }
                }
                guard guardEngine.allowsPath(full, snapshot: snapshot, checkRunningOwner: true, checkLiveFiles: true) else {
                    continue
                }
                let ageLabel = formatAge(seconds: age)
                pending.append((entry, full, "\(ShellRunner.displayPath(full)) · \(ageLabel)", needsAdminPrivilege(path: full), 100_000))
            }
        }

        var seen = Set<String>()
        let unique = pending.filter { seen.insert(normalizePath($0.path).lowercased()).inserted }
        let sizes = await parallelSizes(paths: unique.map(\.path))
        var items: [CleanItem] = []
        for (entry, size) in zip(unique, sizes) where size >= entry.minBytes {
            items.append(CleanItem(
                name: entry.name,
                path: entry.path,
                sizeBytes: size,
                detail: entry.detail,
                requiresAdmin: entry.requiresAdmin,
                action: .removePath,
                isSelected: false
            ))
        }
        return items.sorted { $0.sizeBytes > $1.sizeBytes }
    }

    // MARK: - Category 2: Browser Caches (15 Browsers, Everything Built Like Chromium or Firefox + Incomplete Downloads)

    private struct BrowserSpec: Sendable {
        let name: String
        let bundleIDs: [String]
        let processNames: [String]
        let cacheRoots: [String]
        let supportRoots: [String]
        let isFirefoxFamily: Bool
        let claimCacheParents: [String]

        func owns(_ path: String) -> Bool {
            let lowerPath = path.lowercased()
            let sparkleRoots = claimCacheParents.map { "\($0)/org.sparkle-project.Sparkle" }
            return (cacheRoots + supportRoots + sparkleRoots).contains { root in
                let lowerRoot = root.lowercased()
                return lowerPath == lowerRoot || lowerPath.hasPrefix(lowerRoot + "/")
            }
        }
    }

    private struct NamedAppSpec {
        let label: String
        let bundleIDs: [String]
        let procNames: [String]
        let supportDir: String?
        let cachePaths: [String]
        let extraSupportPaths: [String]
    }

    private static func browserSpecs(home: String) -> [BrowserSpec] {
        let caches = "\(home)/Library/Caches"
        let support = "\(home)/Library/Application Support"
        return [
            BrowserSpec(
                name: "Safari",
                bundleIDs: ["com.apple.Safari"],
                processNames: ["Safari"],
                cacheRoots: [
                    "\(caches)/com.apple.Safari",
                    "\(home)/Library/Containers/com.apple.Safari/Data/Library/Caches/com.apple.Safari"
                ],
                supportRoots: [],
                isFirefoxFamily: false,
                claimCacheParents: ["\(caches)/com.apple.Safari"]
            ),
            BrowserSpec(
                name: "Chrome",
                bundleIDs: ["com.google.Chrome", "com.google.Chrome.canary"],
                processNames: ["Google Chrome"],
                cacheRoots: ["\(caches)/Google/Chrome"],
                supportRoots: ["\(support)/Google/Chrome"],
                isFirefoxFamily: false,
                claimCacheParents: ["\(caches)/Google/Chrome"]
            ),
            BrowserSpec(
                name: "Chromium",
                bundleIDs: ["org.chromium.Chromium"],
                processNames: ["Chromium"],
                cacheRoots: ["\(caches)/Chromium"],
                supportRoots: ["\(support)/Chromium"],
                isFirefoxFamily: false,
                claimCacheParents: ["\(caches)/Chromium"]
            ),
            BrowserSpec(
                name: "Edge",
                bundleIDs: ["com.microsoft.edgemac"],
                processNames: ["Microsoft Edge"],
                cacheRoots: ["\(caches)/com.microsoft.edgemac", "\(caches)/Microsoft Edge"],
                supportRoots: ["\(support)/Microsoft Edge"],
                isFirefoxFamily: false,
                claimCacheParents: ["\(caches)/com.microsoft.edgemac", "\(caches)/Microsoft Edge"]
            ),
            BrowserSpec(
                name: "Brave",
                bundleIDs: ["com.brave.Browser"],
                processNames: ["Brave Browser"],
                cacheRoots: ["\(caches)/BraveSoftware/Brave-Browser"],
                supportRoots: ["\(support)/BraveSoftware/Brave-Browser"],
                isFirefoxFamily: false,
                claimCacheParents: ["\(caches)/BraveSoftware/Brave-Browser", "\(caches)/BraveSoftware"]
            ),
            BrowserSpec(
                name: "Arc",
                bundleIDs: ["company.thebrowser.Browser"],
                processNames: ["Arc"],
                cacheRoots: ["\(caches)/company.thebrowser.Browser", "\(caches)/Arc"],
                supportRoots: ["\(support)/Arc", "\(support)/Arc/User Data"],
                isFirefoxFamily: false,
                claimCacheParents: ["\(caches)/company.thebrowser.Browser", "\(caches)/Arc"]
            ),
            BrowserSpec(
                name: "Dia",
                bundleIDs: ["company.thebrowser.dia"],
                processNames: ["Dia"],
                cacheRoots: ["\(caches)/company.thebrowser.dia", "\(caches)/Dia/User Data"],
                supportRoots: ["\(support)/Dia/User Data"],
                isFirefoxFamily: false,
                claimCacheParents: ["\(caches)/company.thebrowser.dia", "\(caches)/Dia/User Data", "\(caches)/Dia"]
            ),
            BrowserSpec(
                name: "Helium",
                bundleIDs: ["net.imput.helium"],
                processNames: ["Helium"],
                cacheRoots: ["\(caches)/net.imput.helium"],
                supportRoots: ["\(support)/net.imput.helium"],
                isFirefoxFamily: false,
                claimCacheParents: ["\(caches)/net.imput.helium"]
            ),
            BrowserSpec(
                name: "Yandex",
                bundleIDs: ["ru.yandex.desktop.yandex-browser"],
                processNames: ["Yandex", "Yandex Browser"],
                cacheRoots: ["\(caches)/Yandex/YandexBrowser"],
                supportRoots: ["\(support)/Yandex/YandexBrowser"],
                isFirefoxFamily: false,
                claimCacheParents: ["\(caches)/Yandex/YandexBrowser", "\(caches)/Yandex"]
            ),
            BrowserSpec(
                name: "Vivaldi",
                bundleIDs: ["com.vivaldi.Vivaldi"],
                processNames: ["Vivaldi"],
                cacheRoots: ["\(caches)/com.vivaldi.Vivaldi", "\(caches)/Vivaldi"],
                supportRoots: ["\(support)/Vivaldi"],
                isFirefoxFamily: false,
                claimCacheParents: ["\(caches)/com.vivaldi.Vivaldi", "\(caches)/Vivaldi"]
            ),
            BrowserSpec(
                name: "Opera",
                bundleIDs: ["com.operasoftware.Opera"],
                processNames: ["Opera"],
                cacheRoots: ["\(caches)/com.operasoftware.Opera"],
                supportRoots: ["\(support)/com.operasoftware.Opera"],
                isFirefoxFamily: false,
                claimCacheParents: ["\(caches)/com.operasoftware.Opera"]
            ),
            BrowserSpec(
                name: "Orion",
                bundleIDs: ["com.kagi.kagimacOS"],
                processNames: ["Orion"],
                cacheRoots: ["\(caches)/com.kagi.kagimacOS"],
                supportRoots: [],
                isFirefoxFamily: false,
                claimCacheParents: ["\(caches)/com.kagi.kagimacOS"]
            ),
            BrowserSpec(
                name: "Firefox",
                bundleIDs: ["org.mozilla.firefox"],
                processNames: ["Firefox"],
                cacheRoots: ["\(caches)/Firefox"],
                supportRoots: ["\(support)/Firefox"],
                isFirefoxFamily: true,
                claimCacheParents: ["\(caches)/Firefox"]
            ),
            BrowserSpec(
                name: "Zen",
                bundleIDs: ["app.zen-browser.zen"],
                processNames: ["zen", "Zen", "Zen Browser"],
                cacheRoots: ["\(caches)/zen"],
                supportRoots: ["\(support)/zen"],
                isFirefoxFamily: true,
                claimCacheParents: ["\(caches)/zen"]
            ),
            BrowserSpec(
                name: "Ardia",
                bundleIDs: ["com.ardia.browser"],
                processNames: ["Ardia"],
                cacheRoots: ["\(caches)/com.ardia.browser/Chromium"],
                supportRoots: ["\(support)/com.ardia.browser/Chromium", "\(support)/Ardia"],
                isFirefoxFamily: false,
                claimCacheParents: ["\(caches)/com.ardia.browser/Chromium", "\(caches)/com.ardia.browser"]
            )
        ]
    }

    /// Betas, forks and new browsers. Their folders are laid out like those of Chromium or Firefox, and both engines keep the
    /// cache of "Application Support/X" in "Caches/X".
    private static func unlistedBrowserSpecs(home: String, listed: [BrowserSpec]) -> [BrowserSpec] {
        let support = "\(home)/Library/Application Support"
        let listedRoots = Set(listed.flatMap(\.supportRoots).map { $0.lowercased() })
        var specs: [BrowserSpec] = []
        var folders = [(path: support, depth: 1)]
        while let folder = folders.popLast() {
            for entry in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where !entry.hasPrefix(".") {
                let path = "\(folder.path)/\(entry)"
                guard !listedRoots.contains(path.lowercased()), isDirectoryNoFollow(path) else { continue }
                let isFirefox = lstatExists("\(path)/profiles.ini") && isDirectoryNoFollow("\(path)/Profiles")
                let isChromium = lstatExists("\(path)/Local State")
                    && ["Default", "Profile 1"].contains { lstatExists("\(path)/\($0)/Preferences") }
                guard isFirefox || isChromium else {
                    if folder.depth < 3 { folders.append((path, folder.depth + 1)) }
                    continue
                }
                let cache = "\(home)/Library/Caches\(path.dropFirst(support.count))"
                let parentCache = (cache as NSString).deletingLastPathComponent
                let leafName = (cache as NSString).lastPathComponent
                let claimParents = (["Chromium", "User Data"].contains(leafName) && parentCache != "\(home)/Library/Caches")
                    ? [cache, parentCache]
                    : [cache]
                specs.append(BrowserSpec(
                    name: browserName(folder: path.dropFirst(support.count)),
                    bundleIDs: [],
                    processNames: [],
                    cacheRoots: [cache],
                    supportRoots: [path],
                    isFirefoxFamily: isFirefox,
                    claimCacheParents: claimParents
                ))
            }
        }
        return specs
    }

    /// "Google/Chrome Beta" is Chrome Beta, "com.operasoftware.OperaGX" is OperaGX.
    private static func browserName(folder: Substring) -> String {
        let parts = folder.split(separator: "/").map(String.init)
        let name = parts.last { !["User Data", "browser-data", "host", "Chromium"].contains($0) } ?? parts.last ?? ""
        let words = name.split(separator: ".")
        return words.count > 2 ? String(words[words.count - 1]) : name
    }

    /// True while the browser works with its folders. A lock tells it for every browser, a name only for the listed ones.
    private static func isOpen(_ spec: BrowserSpec, snapshot: RunningAppSnapshot) -> Bool {
        snapshot.isAnyRunning(bundleIDs: spec.bundleIDs, names: spec.processNames)
            || spec.supportRoots.contains { spec.isFirefoxFamily ? hasFirefoxParentLock(in: $0) : hasLiveChromiumSingletonLock(at: $0) }
    }

    private static func namedAppSpecs(home: String) -> [NamedAppSpec] {
        let caches = "\(home)/Library/Caches"
        let support = "\(home)/Library/Application Support"
        return [
            NamedAppSpec(label: "VS Code", bundleIDs: ["com.microsoft.VSCode"], procNames: ["Code", "Visual Studio Code"], supportDir: "\(support)/Code", cachePaths: ["\(caches)/com.microsoft.VSCode"], extraSupportPaths: []),
            NamedAppSpec(label: "Cursor", bundleIDs: ["com.todesktop.230313mzl4w4u92"], procNames: ["Cursor"], supportDir: "\(support)/Cursor", cachePaths: ["\(caches)/com.todesktop.230313mzl4w4u92"], extraSupportPaths: []),
            NamedAppSpec(label: "Zed", bundleIDs: ["dev.zed.Zed"], procNames: ["Zed", "zed"], supportDir: nil, cachePaths: ["\(caches)/dev.zed.Zed"], extraSupportPaths: []),
            NamedAppSpec(label: "Discord", bundleIDs: ["com.hnc.Discord"], procNames: ["Discord"], supportDir: "\(support)/discord", cachePaths: ["\(caches)/com.hnc.Discord"], extraSupportPaths: []),
            NamedAppSpec(label: "Slack", bundleIDs: ["com.tinyspeck.slackmacgap"], procNames: ["Slack"], supportDir: "\(support)/Slack", cachePaths: ["\(caches)/com.tinyspeck.slackmacgap"], extraSupportPaths: []),
            NamedAppSpec(label: "Zoom", bundleIDs: ["us.zoom.xos"], procNames: ["zoom.us"], supportDir: "\(support)/zoom.us", cachePaths: ["\(caches)/us.zoom.xos"], extraSupportPaths: []),
            NamedAppSpec(label: "Telegram", bundleIDs: ["ru.keepcoder.Telegram"], procNames: ["Telegram", "Telegram Desktop"], supportDir: "\(support)/Telegram Desktop", cachePaths: ["\(caches)/ru.keepcoder.Telegram"], extraSupportPaths: []),
            NamedAppSpec(label: "Figma", bundleIDs: ["com.figma.Desktop"], procNames: ["Figma"], supportDir: "\(support)/Figma", cachePaths: ["\(caches)/com.figma.Desktop"], extraSupportPaths: []),
            NamedAppSpec(label: "Notion", bundleIDs: ["notion.id"], procNames: ["Notion"], supportDir: "\(support)/Notion", cachePaths: ["\(caches)/notion.id"], extraSupportPaths: []),
            NamedAppSpec(label: "Obsidian", bundleIDs: ["md.obsidian"], procNames: ["Obsidian"], supportDir: "\(support)/obsidian", cachePaths: ["\(caches)/md.obsidian"], extraSupportPaths: []),
            NamedAppSpec(label: "Steam", bundleIDs: ["com.valvesoftware.steam"], procNames: ["steam_osx", "Steam"], supportDir: nil, cachePaths: ["\(caches)/com.valvesoftware.steam"], extraSupportPaths: [
                "\(support)/Steam/appcache",
                "\(support)/Steam/depotcache"
            ])
        ]
    }

    private static func isPathOwnerRunning(path: String, home: String, browsers: [BrowserSpec], snapshot: RunningAppSnapshot) -> Bool {
        let lowerPath = path.lowercased()
        let lowerHome = home.lowercased()

        // 1. Browser specs (bundleID, process name, Chromium SingletonLock / Firefox parentlock).
        if let browser = browsers.first(where: { $0.owns(path) }) {
            return isOpen(browser, snapshot: snapshot)
        }

        // 2. Named Electron/desktop app specs.
        for app in namedAppSpecs(home: home) {
            var roots = app.cachePaths + app.extraSupportPaths
            if let sDir = app.supportDir { roots.append(sDir) }
            if roots.contains(where: {
                let lowerRoot = $0.lowercased()
                return lowerPath == lowerRoot || lowerPath.hasPrefix(lowerRoot + "/")
            }) {
                if snapshot.isAnyRunning(bundleIDs: app.bundleIDs, names: app.procNames) {
                    return true
                }
                if let sDir = app.supportDir, hasLiveChromiumSingletonLock(at: sDir) {
                    return true
                }
                return false
            }
        }

        // 3. Generic ~/Library/Application Support/<App>/...
        let supportPrefix = "\(home)/Library/Application Support/"
        if let range = path.range(of: supportPrefix, options: [.anchored, .caseInsensitive]) {
            let tail = path[range.upperBound...]
            if let appName = tail.split(separator: "/").first {
                let appDir = String(path[..<appName.endIndex])
                if snapshot.isOwnerLikelyRunning(forIdentifier: String(appName)) || hasLiveChromiumSingletonLock(at: appDir) {
                    return true
                }
                return false
            }
        }

        // 4. Sandbox containers: ~/Library/Containers/<bundleID>/...
        let lowerContainersPrefix = "\(lowerHome)/library/containers/"
        if lowerPath.hasPrefix(lowerContainersPrefix) {
            let tail = String(lowerPath.dropFirst(lowerContainersPrefix.count))
            if let containerID = tail.split(separator: "/").first {
                if let metaID = containerMetadataIdentifier(forPath: path, home: home) {
                    return snapshot.isOwnerLikelyRunning(forIdentifier: metaID)
                }
                return snapshot.isOwnerLikelyRunning(forIdentifier: String(containerID))
            }
        }

        // 5. Messages & Mail Downloads.
        if lowerPath.hasPrefix("\(lowerHome)/library/messages/") {
            return snapshot.isAnyRunning(bundleIDs: ["com.apple.MobileSMS"], names: ["Messages"])
        }
        if lowerPath.hasPrefix("\(lowerHome)/library/mail downloads/") || lowerPath.hasPrefix("\(lowerHome)/library/containers/com.apple.mail/data/library/mail downloads/") {
            return snapshot.isAnyRunning(bundleIDs: ["com.apple.mail"], names: ["Mail"])
        }

        // 6. AI tool & developer tool guards (case-insensitive for APFS).
        if lowerPath.hasPrefix("\(lowerHome)/.gemini/antigravity/")
            || lowerPath.hasPrefix("\(lowerHome)/library/logs/antigravity")
            || lowerPath.hasPrefix("\(lowerHome)/library/caches/antigravity")
            || lowerPath.hasPrefix("\(lowerHome)/library/application support/antigravity/") {
            return snapshot.isAnyRunning(names: ["Antigravity", "antigravity"])
        }
        if lowerPath.hasPrefix("\(lowerHome)/.gemini/") {
            return snapshot.isAnyRunning(names: ["gemini"])
        }
        if lowerPath.hasPrefix("\(lowerHome)/.claude/")
            || lowerPath.hasPrefix("\(lowerHome)/library/application support/claude/")
            || lowerPath.hasPrefix("\(lowerHome)/library/logs/claude")
            || lowerPath.hasPrefix("\(lowerHome)/library/caches/com.anthropic.claudefordesktop") {
            return snapshot.isAnyRunning(bundleIDs: ["com.anthropic.claudefordesktop"], names: ["claude", "Claude"])
        }
        if lowerPath.hasPrefix("\(lowerHome)/.codex/")
            || lowerPath.hasPrefix("\(lowerHome)/library/logs/com.openai.codex")
            || lowerPath.hasPrefix("\(lowerHome)/library/caches/codex") {
            return snapshot.isAnyRunning(bundleIDs: ["com.openai.codex"], names: ["codex"])
        }
        if lowerPath.hasPrefix("\(lowerHome)/.t3/")
            || lowerPath.hasPrefix("\(lowerHome)/library/caches/com.t3tools.t3code")
            || lowerPath.hasPrefix("\(lowerHome)/library/caches/t3code-updater") {
            return snapshot.isAnyRunning(bundleIDs: ["com.t3tools.t3code"], names: ["T3 Code", "t3code"])
        }
        if lowerPath == "\(lowerHome)/.cursor" || lowerPath.hasPrefix("\(lowerHome)/.cursor/") {
            return snapshot.isAnyRunning(bundleIDs: ["com.todesktop.230313mzl4w4u92"], names: ["Cursor"])
        }
        if lowerPath == "\(lowerHome)/.codeium"
            || lowerPath.hasPrefix("\(lowerHome)/.codeium/")
            || lowerPath.hasPrefix("\(lowerHome)/library/application support/windsurf/") {
            return snapshot.isAnyRunning(names: ["Windsurf", "windsurf", "codeium"])
        }
        if lowerPath.hasPrefix("\(lowerHome)/.ollama/") {
            return snapshot.isAnyRunning(names: ["ollama"])
        }
        if lowerPath.hasPrefix("\(lowerHome)/library/caches/go-build") || lowerPath.hasPrefix("\(lowerHome)/go/pkg/mod/cache") {
            return snapshot.isAnyRunning(names: ["go", "gopls"])
        }
        if lowerPath.hasPrefix("\(lowerHome)/.cargo/registry/cache") || lowerPath.hasPrefix("\(lowerHome)/.rustup/downloads") {
            return snapshot.isAnyRunning(names: ["cargo", "rustup"])
        }
        if lowerPath.hasPrefix("\(lowerHome)/.cargo/registry/src") || lowerPath.hasPrefix("\(lowerHome)/.cargo/git/") {
            return snapshot.isAnyRunning(names: ["cargo", "rustup", "rustc", "rust-analyzer"])
        }
        if lowerPath.hasPrefix("\(lowerHome)/library/developer/xcode/deriveddata")
            || lowerPath.hasPrefix("\(lowerHome)/library/caches/com.apple.dt.xcode")
            || lowerPath.hasPrefix("\(lowerHome)/library/developer/coresimulator/caches")
            || lowerPath.hasPrefix("/library/developer/coresimulator/caches") {
            return snapshot.isAnyRunning(bundleIDs: ["com.apple.dt.Xcode"], names: ["Xcode", "xcodebuild", "Simulator"])
        }
        if lowerPath.hasPrefix("\(lowerHome)/.docker/buildx/cache") {
            return snapshot.isAnyRunning(bundleIDs: ["com.docker.docker"], names: ["docker", "com.docker.backend"])
        }
        if lowerPath.hasPrefix("\(lowerHome)/library/caches/homebrew/") {
            return snapshot.isAnyRunning(names: ["brew"])
        }
        if lowerPath.hasPrefix("\(lowerHome)/.npm/") || lowerPath.hasPrefix("\(lowerHome)/library/caches/pnpm/")
            || lowerPath.hasPrefix("\(lowerHome)/.bun/install/cache") || lowerPath.hasPrefix("\(lowerHome)/library/caches/yarn") {
            return snapshot.isAnyRunning(names: ["npm", "pnpm", "yarn", "bun"])
        }

        // 7. Generic ~/Library/{Caches,Logs,Saved Application State}/<owner>
        let lowerGenericRoots = [
            "\(lowerHome)/library/caches/",
            "\(lowerHome)/library/logs/",
            "\(lowerHome)/library/saved application state/"
        ]
        for root in lowerGenericRoots where lowerPath.hasPrefix(root) {
            let tail = String(lowerPath.dropFirst(root.count))
            if let owner = tail.split(separator: "/").first {
                return snapshot.isOwnerLikelyRunning(forIdentifier: String(owner))
            }
        }

        let leaf = (lowerPath as NSString).lastPathComponent
        let normalizedLeaf = leaf.hasPrefix(".") ? String(leaf.dropFirst()) : leaf
        return snapshot.isOwnerLikelyRunning(forIdentifier: normalizedLeaf)
    }

    private static func scanBrowsers(
        home: String,
        now: Date = Date(),
        guardEngine: SafeDeleteGuard,
        snapshot: RunningAppSnapshot
    ) async -> (items: [CleanItem], claimedPrefixes: Set<String>) {
        let fm = FileManager.default

        let chromiumLeafNames = [
            "Code Cache",
            "GPUCache",
            "DawnCache",
            "DawnGraphiteCache",
            "DawnWebGPUCache",
            "GrShaderCache",
            "GraphiteDawnCache",
            "ShaderCache",
            "Crashpad/completed"
        ]
        let firefoxCacheLeaves = [
            "cache2",
            "startupCache",
            "thumbnails",
            "OfflineCache",
            "safebrowsing",
            "jumpListCache",
            "shader-cache"
        ]

        var claimed = Set<String>()
        var pending: [(name: String, path: String, detail: String)] = []

        for spec in guardEngine.browsers {
            for p in spec.claimCacheParents {
                claimed.insert(normalizePath(p))
            }
            for sRoot in spec.supportRoots {
                claimed.insert(normalizePath(sRoot))
            }

            // An open browser is listed as well. The cleanup asks to quit it first and skips it while it is open.
            let note = isOpen(spec, snapshot: snapshot) ? "open now · " : ""

            // 1. Direct browser cache roots in ~/Library/Caches/...
            for cRoot in spec.cacheRoots where lstatExists(cRoot) && !isSymlink(cRoot) {
                if let children = try? fm.contentsOfDirectory(atPath: cRoot), !children.isEmpty {
                    for child in children where !child.hasPrefix(".") {
                        let full = "\(cRoot)/\(child)"
                        // Firefox-family profiles store remote-settings SQLite sidecars (.sql-wal/.sql-shm)
                        // beside cache2/startupCache, so target regenerable per-profile cache subfolders instead
                        // of rejecting the whole Profiles directory.
                        if spec.isFirefoxFamily, child == "Profiles", isDirectoryNoFollow(full) {
                            if let profiles = try? fm.contentsOfDirectory(atPath: full) {
                                for prof in profiles where !prof.hasPrefix(".") {
                                    let profDir = "\(full)/\(prof)"
                                    guard isDirectoryNoFollow(profDir) else { continue }
                                    let profParts = prof.split(separator: ".", maxSplits: 1)
                                    let profLabel = profParts.count == 2 ? String(profParts[1]) : prof
                                    for leaf in firefoxCacheLeaves {
                                        let leafPath = "\(profDir)/\(leaf)"
                                        guard lstatExists(leafPath), !isSymlink(leafPath),
                                              guardEngine.allowsPath(leafPath, snapshot: snapshot, checkRunningOwner: false) else {
                                            continue
                                        }
                                        pending.append(("\(spec.name) (\(profLabel)) \(leaf)", leafPath, note + ShellRunner.displayPath(leafPath)))
                                    }
                                }
                            }
                            continue
                        }
                        guard guardEngine.allowsPath(full, snapshot: snapshot, checkRunningOwner: false) else {
                            continue
                        }
                        pending.append(("\(spec.name) · \(child)", full, note + ShellRunner.displayPath(full)))
                    }
                }
            }

            // 1b. Sparkle update caches placed in claimed parent cache folders (e.g. Caches/<bundleID>/org.sparkle-project.Sparkle
            // when cacheRoots points deeper into a Chromium/User Data subfolder). Wait 1h so active downloads are untouched.
            let lowerCacheRoots = Set(spec.cacheRoots.map { normalizePath($0).lowercased() })
            for parent in spec.claimCacheParents where !lowerCacheRoots.contains(normalizePath(parent).lowercased()) {
                let sparkle = "\(parent)/org.sparkle-project.Sparkle"
                guard isDirectoryNoFollow(sparkle),
                      isDirectoryStale(atPath: sparkle, olderThanSeconds: 3600, now: now),
                      guardEngine.allowsPath(sparkle, snapshot: snapshot, checkRunningOwner: false) else {
                    continue
                }
                pending.append(("\(spec.name) · Sparkle Update Cache", sparkle, note + ShellRunner.displayPath(sparkle)))
            }

            // 2. Profile / support regenerable caches
            for sRoot in spec.supportRoots where lstatExists(sRoot) && !isSymlink(sRoot) {
                if spec.isFirefoxFamily {
                    let profilesDir = "\(sRoot)/Profiles"
                    guard !isSymlink(profilesDir),
                          let profiles = try? fm.contentsOfDirectory(atPath: profilesDir) else { continue }
                    for prof in profiles {
                        let cache2 = "\(profilesDir)/\(prof)/cache2"
                        guard lstatExists(cache2),
                              guardEngine.allowsPath(cache2, snapshot: snapshot, checkRunningOwner: false) else {
                            continue
                        }
                        pending.append(("\(spec.name) Profile Cache", cache2, note + ShellRunner.displayPath(cache2)))
                    }
                } else {
                    // Top-level Chromium shader/crash leaves
                    for leaf in chromiumLeafNames {
                        let full = "\(sRoot)/\(leaf)"
                        if lstatExists(full),
                           guardEngine.allowsPath(full, snapshot: snapshot, checkRunningOwner: false) {
                            pending.append(("\(spec.name) \(leaf)", full, note + ShellRunner.displayPath(full)))
                        }
                    }

                    // Profile-level regenerable leaves and unprotected Service Worker CacheStorage origins.
                    guard let entries = try? fm.contentsOfDirectory(atPath: sRoot) else { continue }
                    for entry in entries {
                        let profileDir = "\(sRoot)/\(entry)"
                        guard isDirectoryNoFollow(profileDir), isChromiumProfileDirName(entry) else { continue }

                        for leaf in chromiumLeafNames where leaf != "Crashpad/completed" {
                            let full = "\(profileDir)/\(leaf)"
                            if lstatExists(full),
                               guardEngine.allowsPath(full, snapshot: snapshot, checkRunningOwner: false) {
                                pending.append(("\(spec.name) (\(entry)) \(leaf)", full, note + ShellRunner.displayPath(full)))
                            }
                        }

                        let cacheStorage = "\(profileDir)/Service Worker/CacheStorage"
                        guard isDirectoryNoFollow(cacheStorage),
                              let origins = try? fm.contentsOfDirectory(atPath: cacheStorage) else { continue }
                        for origin in origins where !origin.hasPrefix(".") {
                            let originPath = "\(cacheStorage)/\(origin)"
                            guard isDirectoryNoFollow(originPath),
                                  !SafeDeleteGuard.isProtectedServiceWorkerCacheEntry(path: originPath),
                                  let cacheDirs = try? fm.contentsOfDirectory(atPath: originPath) else { continue }
                            // Target depth-2 UUID cache dirs so index.txt stays intact.
                            for cacheDir in cacheDirs where !cacheDir.hasPrefix(".") && cacheDir.lowercased() != "index.txt" {
                                let cachePath = "\(originPath)/\(cacheDir)"
                                guard isDirectoryNoFollow(cachePath),
                                      guardEngine.allowsPath(cachePath, snapshot: snapshot, checkRunningOwner: false) else {
                                    continue
                                }
                                pending.append(("\(spec.name) SW Cache", cachePath, note + ShellRunner.displayPath(cachePath)))
                            }
                        }
                    }
                }
            }
        }

        // 3. Incomplete downloads older than 24 hours in ~/Downloads.
        let downloadsDir = "\(home)/Downloads"
        let incompleteExts: Set<String> = ["download", "crdownload", "part"]
        if !isSymlink(downloadsDir), let entries = try? fm.contentsOfDirectory(atPath: downloadsDir) {
            for entry in entries where !entry.hasPrefix(".") {
                let ext = (entry as NSString).pathExtension.lowercased()
                guard incompleteExts.contains(ext) else { continue }
                let full = "\(downloadsDir)/\(entry)"
                let isOld: Bool
                if isDirectoryNoFollow(full) {
                    isOld = isDirectoryStale(atPath: full, olderThanSeconds: daySeconds, now: now)
                } else {
                    isOld = ageSeconds(of: full, now: now) >= daySeconds
                }
                guard isOld,
                      guardEngine.allowsPath(full, snapshot: snapshot, checkRunningOwner: false) else {
                    continue
                }
                pending.append(("Incomplete Download · \(entry)", full, ShellRunner.displayPath(full)))
            }
        }

        let dedupedPending = deduplicatePending(pending)
        let sizes = await parallelSizes(paths: dedupedPending.map(\.path))
        var items: [CleanItem] = []
        for (entry, size) in zip(dedupedPending, sizes) where size > 0 {
            items.append(CleanItem(
                name: entry.name,
                path: entry.path,
                sizeBytes: size,
                detail: entry.detail,
                requiresAdmin: false,
                action: .removePath,
                isSelected: true
            ))
        }
        return (items.sorted { $0.sizeBytes > $1.sizeBytes }, claimed)
    }

    // MARK: - Category 3: App & Sandbox Caches

    private static func scanAppAndSandboxCaches(
        home: String,
        now: Date = Date(),
        foldersInUse: FoldersInUse,
        guardEngine: SafeDeleteGuard,
        snapshot: RunningAppSnapshot
    ) async -> (items: [CleanItem], claimedPrefixes: Set<String>) {
        let fm = FileManager.default
        let caches = "\(home)/Library/Caches"
        let support = "\(home)/Library/Application Support"
        var claimed = Set<String>()
        var pending: [(name: String, path: String, detail: String)] = []

        // 1. Apple daemon caches (safe regenerable subset).
        let exactDaemonCaches: [(label: String, name: String)] = [
            ("WebKit Networking Cache", "com.apple.WebKit.Networking"),
            ("Photo Analysis Cache", "com.apple.photoanalysisd"),
            ("GeoServices Map Cache", "GeoServices"),
            ("Siri / Suggestions Cache", "com.apple.parsecd"),
            ("Help Cache", "com.apple.helpd"),
            ("Media Analysis Cache", "com.apple.mediaanalysisd"),
            ("CacheDelete Temp", "com.apple.cache_delete"),
            ("Safe Browsing Cache", "com.apple.Safari.SafeBrowsing")
        ]
        for daemon in exactDaemonCaches {
            let full = "\(caches)/\(daemon.name)"
            claimed.insert(normalizePath(full))
            guard lstatExists(full), !isSymlink(full),
                  guardEngine.allowsPath(full, snapshot: snapshot, checkRunningOwner: true) else { continue }
            pending.append((daemon.label, full, ShellRunner.displayPath(full)))
        }
        if !isSymlink(caches), let cacheEntries = try? fm.contentsOfDirectory(atPath: caches) {
            for entry in cacheEntries where entry.hasPrefix("com.apple.QuickLook") {
                let full = "\(caches)/\(entry)"
                claimed.insert(normalizePath(full))
                guard guardEngine.allowsPath(full, snapshot: snapshot, checkRunningOwner: true) else { continue }
                pending.append(("QuickLook Cache", full, ShellRunner.displayPath(full)))
            }
        }

        // 2. Named apps & Electron/Chromium regenerable leaves (never steamapps or AI models).
        let electronLeaves = [
            "Cache",
            "Code Cache",
            "GPUCache",
            "DawnCache",
            "DawnGraphiteCache",
            "DawnWebGPUCache",
            "GrShaderCache",
            "GraphiteDawnCache",
            "ShaderCache",
            "Crashpad/completed"
        ]

        let namedApps = namedAppSpecs(home: home)

        var handledSupportDirs = Set<String>([
            "Google", "Chromium", "Microsoft Edge", "BraveSoftware", "Arc", "Dia",
            "net.imput.helium", "Yandex", "Vivaldi", "com.operasoftware.Opera",
            "Firefox", "zen", "Ardia", "com.ardia.browser", "Steam",
            "Claude", "Claude-3p", "Codex", "Antigravity", "Windsurf",
            "JetBrains", "com.nssurge.surge-mac", "Epic", "Unity",
            "CloudDocs", "Bitwarden", "1Password", "KeePassXC",
            "MobileSync", "AddressBook", "CallHistoryDB", "CallHistoryTransactions", "TCC",
            "CrashReporter", "Knowledge", "FileProvider", "SyncServices", "DifferentialPrivacy"
        ])

        for app in namedApps {
            for cp in app.cachePaths {
                claimed.insert(normalizePath(cp))
            }
            if let sDir = app.supportDir {
                handledSupportDirs.insert((sDir as NSString).lastPathComponent)
                claimed.insert(normalizePath(sDir))
            }
            let running = snapshot.isAnyRunning(bundleIDs: app.bundleIDs, names: app.procNames)
            let locked = app.supportDir.map { hasLiveChromiumSingletonLock(at: $0) } ?? false
            if running || locked { continue }

            for cp in app.cachePaths where lstatExists(cp) && !isSymlink(cp) {
                if guardEngine.allowsPath(cp, snapshot: snapshot, checkRunningOwner: false) {
                    pending.append(("\(app.label) Cache", cp, ShellRunner.displayPath(cp)))
                }
            }
            for sp in app.extraSupportPaths where lstatExists(sp) && !isSymlink(sp) {
                if guardEngine.allowsPath(sp, snapshot: snapshot, checkRunningOwner: false) {
                    let leaf = (sp as NSString).lastPathComponent
                    pending.append(("\(app.label) \(leaf)", sp, ShellRunner.displayPath(sp)))
                }
            }
            if let sDir = app.supportDir, isDirectoryNoFollow(sDir) {
                for leaf in electronLeaves {
                    // Never scan Telegram Desktop generic "Cache" if ambiguous; only Chromium GPU/Code/Dawn/Crashpad leaves.
                    if app.label == "Telegram" && leaf == "Cache" { continue }
                    let full = "\(sDir)/\(leaf)"
                    if lstatExists(full), guardEngine.allowsPath(full, snapshot: snapshot, checkRunningOwner: false) {
                        pending.append(("\(app.label) \(leaf)", full, ShellRunner.displayPath(full)))
                    }
                }
            }
        }

        // 3. Generic Electron/Chromium regenerable leaves under ~/Library/Application Support/*.
        if !isSymlink(support), let appSupportEntries = try? fm.contentsOfDirectory(atPath: support) {
            for entry in appSupportEntries where !entry.hasPrefix(".") && !handledSupportDirs.contains(entry) {
                if entry.hasPrefix("com.apple.") || entry.lowercased().hasPrefix("jetbrains") { continue }
                let appDir = "\(support)/\(entry)"
                guard isDirectoryNoFollow(appDir) else { continue }
                if snapshot.isOwnerLikelyRunning(forIdentifier: entry) || hasLiveChromiumSingletonLock(at: appDir) {
                    continue
                }
                for leaf in electronLeaves where leaf != "Cache" {
                    let full = "\(appDir)/\(leaf)"
                    guard lstatExists(full),
                          guardEngine.allowsPath(full, snapshot: snapshot, checkRunningOwner: false) else { continue }
                    pending.append(("\(entry) \(leaf)", full, ShellRunner.displayPath(full)))
                }
            }
        }

        // 4. Messages caches (when Messages is not running).
        let messagesRunning = snapshot.isAnyRunning(bundleIDs: ["com.apple.MobileSMS"], names: ["Messages"])
        if !messagesRunning {
            let msgRoots = [
                ("Messages Sticker Cache", "\(home)/Library/Messages/StickerCache"),
                ("Messages Preview Cache", "\(home)/Library/Messages/Caches/Previews")
            ]
            for (label, root) in msgRoots where isDirectoryNoFollow(root) {
                guard let children = try? fm.contentsOfDirectory(atPath: root) else { continue }
                for child in children where !child.hasPrefix(".") {
                    let full = "\(root)/\(child)"
                    guard guardEngine.allowsPath(full, snapshot: snapshot, checkRunningOwner: false) else { continue }
                    pending.append((label, full, ShellRunner.displayPath(full)))
                }
            }
        }

        // 5. App sandbox container caches & stale temp files:
        //    ~/Library/Containers/*/Data/Library/Caches/* (>= 1 MB) and ~/Library/Containers/*/Data/tmp/* (24h+, >= 1 MB).
        let containersDir = "\(home)/Library/Containers"
        var sandboxPending: [(name: String, path: String, detail: String)] = []
        var sandboxTmpItems: [CleanItem] = []
        if !isSymlink(containersDir), let containers = try? fm.contentsOfDirectory(atPath: containersDir) {
            for container in containers where !container.hasPrefix(".") {
                let containerRoot = "\(containersDir)/\(container)"
                let metaID = containerMetadataIdentifier(forPath: containerRoot, home: home)?.lowercased()
                let effectiveID = metaID ?? container.lowercased()
                if effectiveID == "com.apple.mail" || effectiveID == "com.apple.finder" || effectiveID == "com.apple.safari" || effectiveID == "com.apple.notes" {
                    continue
                }
                if snapshot.isOwnerLikelyRunning(forIdentifier: container)
                    || (metaID.map { snapshot.isOwnerLikelyRunning(forIdentifier: $0) } ?? false) {
                    continue
                }
                let containerCaches = "\(containerRoot)/Data/Library/Caches"
                if isDirectoryNoFollow(containerCaches),
                   let entries = try? fm.contentsOfDirectory(atPath: containerCaches) {
                    for entry in entries where !entry.hasPrefix(".") {
                        let full = "\(containerCaches)/\(entry)"
                        guard guardEngine.allowsPath(full, snapshot: snapshot, checkRunningOwner: false) else { continue }
                        sandboxPending.append(("\(container) · \(entry)", full, ShellRunner.displayPath(full)))
                    }
                }
                let containerTmp = normalizePath("\(containerRoot)/Data/tmp")
                if isDirectoryNoFollow(containerTmp),
                   !foldersInUse.contains(containerTmp),
                   guardEngine.allowsPath(containerTmp, snapshot: snapshot, checkRunningOwner: true, checkLiveFiles: false) {
                    let summary = staleContainerTmpSummary(
                        in: containerTmp,
                        olderThanSeconds: daySeconds,
                        now: now,
                        foldersInUse: foldersInUse,
                        guardEngine: guardEngine
                    )
                    if summary.bytes >= 1_000_000, summary.count > 0 {
                        let labelID = metaID ?? container
                        sandboxTmpItems.append(CleanItem(
                            name: "\(labelID) · Temp Files",
                            path: containerTmp,
                            sizeBytes: summary.bytes,
                            detail: "\(summary.count) stale items (24h+) · \(ShellRunner.displayPath(containerTmp))",
                            requiresAdmin: false,
                            action: .removeStaleChildren(olderThanSeconds: daySeconds),
                            isSelected: true
                        ))
                    }
                }
            }
        }

        let dedupedDirect = deduplicatePending(pending)
        let dedupedSandbox = deduplicatePending(sandboxPending)

        let directSizes = await parallelSizes(paths: dedupedDirect.map(\.path))
        let sandboxSizes = await parallelSizes(paths: dedupedSandbox.map(\.path))

        var items: [CleanItem] = []
        for (entry, size) in zip(dedupedDirect, directSizes) where size > 0 {
            items.append(CleanItem(
                name: entry.name,
                path: entry.path,
                sizeBytes: size,
                detail: entry.detail,
                requiresAdmin: false,
                action: .removePath,
                isSelected: true
            ))
        }
        for (entry, size) in zip(dedupedSandbox, sandboxSizes) where size >= 1_000_000 {
            items.append(CleanItem(
                name: entry.name,
                path: entry.path,
                sizeBytes: size,
                detail: entry.detail,
                requiresAdmin: false,
                action: .removePath,
                isSelected: true
            ))
        }
        items.append(contentsOf: sandboxTmpItems)
        return (items.sorted { $0.sizeBytes > $1.sizeBytes }, claimed)
    }

    private static func staleContainerTmpSummary(
        in dirPath: String,
        olderThanSeconds: TimeInterval,
        now: Date,
        foldersInUse: FoldersInUse,
        guardEngine: SafeDeleteGuard
    ) -> (bytes: Int64, count: Int) {
        guard let dir = opendir(dirPath) else { return (0, 0) }
        defer { closedir(dir) }
        var totalBytes: Int64 = 0
        var count = 0

        while let entryPtr = readdir(dir) {
            let name = withUnsafePointer(to: &entryPtr.pointee.d_name) { ptr -> String in
                ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) {
                    String(cString: $0)
                }
            }
            if name.hasPrefix(".") || name == "TemporaryItems" { continue }
            let full = "\(dirPath)/\(name)"
            if guardEngine.isUserWhitelisted(full) { continue }
            var st = stat()
            guard lstat(full, &st) == 0 else { continue }
            let mode = st.st_mode & S_IFMT
            if mode == S_IFLNK || mode == S_IFSOCK || (st.st_flags & sfDataless) != 0 { continue }

            if mode == S_IFDIR {
                guard !foldersInUse.contains(full),
                      isDirectoryStale(atPath: full, olderThanSeconds: olderThanSeconds, now: now),
                      !containsLiveSocketOrActiveSQLite(atPath: full, maxDepth: 2) else {
                    continue
                }
                totalBytes += FastDiskScanner.directorySizeSingleThread(atPath: full)
                count += 1
            } else if mode == S_IFREG {
                let mtime = Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1_000_000_000.0
                guard (now.timeIntervalSince1970 - mtime) >= olderThanSeconds else { continue }
                let lower = name.lowercased()
                if lower.hasSuffix("-wal") || lower.hasSuffix("-shm") || lower.hasSuffix("-journal") { continue }
                guard !fileHasActiveSQLiteSidecar(atPath: full) else { continue }
                let blockBytes = Int64(st.st_blocks) * 512
                totalBytes += blockBytes > 0 ? blockBytes : Int64(st.st_size)
                count += 1
            }
        }
        return (totalBytes, count)
    }

    private static func removeStaleContainerTmpChildren(
        in dirPath: String,
        olderThanSeconds: TimeInterval,
        now: Date,
        foldersInUse: FoldersInUse,
        guardEngine: SafeDeleteGuard,
        moveToTrash: Bool
    ) -> (freedBytes: Int64, removedCount: Int) {
        guard let dir = opendir(dirPath) else { return (0, 0) }
        var candidates: [(path: String, name: String, size: Int64)] = []

        while let entryPtr = readdir(dir) {
            let name = withUnsafePointer(to: &entryPtr.pointee.d_name) { ptr -> String in
                ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) {
                    String(cString: $0)
                }
            }
            if name.hasPrefix(".") || name == "TemporaryItems" { continue }
            let full = "\(dirPath)/\(name)"
            if guardEngine.isUserWhitelisted(full) { continue }
            var st = stat()
            guard lstat(full, &st) == 0 else { continue }
            let mode = st.st_mode & S_IFMT
            if mode == S_IFLNK || mode == S_IFSOCK || (st.st_flags & sfDataless) != 0 { continue }

            if mode == S_IFDIR {
                guard !foldersInUse.contains(full),
                      isDirectoryStale(atPath: full, olderThanSeconds: olderThanSeconds, now: now),
                      !containsLiveSocketOrActiveSQLite(atPath: full, maxDepth: 2) else {
                    continue
                }
                let size = FastDiskScanner.directorySizeSingleThread(atPath: full)
                candidates.append((full, name, size))
            } else if mode == S_IFREG {
                let mtime = Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1_000_000_000.0
                guard (now.timeIntervalSince1970 - mtime) >= olderThanSeconds else { continue }
                let lower = name.lowercased()
                if lower.hasSuffix("-wal") || lower.hasSuffix("-shm") || lower.hasSuffix("-journal") { continue }
                guard !fileHasActiveSQLiteSidecar(atPath: full) else { continue }
                let blockBytes = Int64(st.st_blocks) * 512
                candidates.append((full, name, blockBytes > 0 ? blockBytes : Int64(st.st_size)))
            }
        }
        closedir(dir)
        guard !candidates.isEmpty else { return (0, 0) }

        var freedBytes: Int64 = 0
        var removedCount = 0

        if moveToTrash {
            let fm = FileManager.default
            let containerName = ((dirPath as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent
            let label = (containerName as NSString).lastPathComponent
            let batchDir = fm.temporaryDirectory.appendingPathComponent("\(label)-tmp-\(UUID().uuidString)", isDirectory: true)
            let createdBatch = (try? fm.createDirectory(at: batchDir, withIntermediateDirectories: true)) != nil
            var staged: [(src: String, dst: String, size: Int64)] = []

            for item in candidates {
                if createdBatch {
                    let dest = batchDir.appendingPathComponent(item.name).path
                    if rename(item.path, dest) == 0 {
                        staged.append((item.path, dest, item.size))
                        continue
                    }
                }
                _ = ShellRunner.removeItem(atPath: item.path, moveToTrash: true)
                if !lstatExists(item.path) {
                    freedBytes += item.size
                    removedCount += 1
                }
            }
            if createdBatch {
                let batchResult = trashStagedBatch(staged, batchDir: batchDir)
                freedBytes += batchResult.freedBytes
                removedCount += batchResult.removedCount
            }
        } else {
            for item in candidates {
                _ = ShellRunner.removeItem(atPath: item.path, moveToTrash: false)
                if !lstatExists(item.path) {
                    freedBytes += item.size
                    removedCount += 1
                }
            }
        }
        return (freedBytes, removedCount)
    }

    static func isPathOwnedByRunningProcess(path: String, home: String, runningProcessNames: Set<String>) -> Bool {
        let lowerNames = Set(runningProcessNames.map { $0.lowercased() })
        let snapshot = RunningAppSnapshot(
            bundleIDs: [],
            localizedNames: lowerNames,
            executableNames: lowerNames,
            processNames: lowerNames
        )
        let listed = browserSpecs(home: home)
        return isPathOwnerRunning(
            path: path,
            home: home,
            browsers: listed + unlistedBrowserSpecs(home: home, listed: listed),
            snapshot: snapshot
        )
    }

    static func trashStagedBatch(
        _ staged: [(src: String, dst: String, size: Int64)],
        batchDir: URL,
        trash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
    ) -> (freedBytes: Int64, removedCount: Int) {
        let fm = FileManager.default
        guard !staged.isEmpty else {
            try? fm.removeItem(at: batchDir)
            return (0, 0)
        }
        do {
            try trash(batchDir)
            return (staged.reduce(0) { $0 + $1.size }, staged.count)
        } catch {
            for item in staged {
                _ = rename(item.dst, item.src)
            }
            if ((try? fm.contentsOfDirectory(atPath: batchDir.path))?.isEmpty ?? false) {
                try? fm.removeItem(at: batchDir)
            }
            return (0, 0)
        }
    }

    private static func scanAntigravityBrainCaches(
        home: String,
        guardEngine: SafeDeleteGuard,
        snapshot: RunningAppSnapshot,
        foldersInUse: FoldersInUse,
        now: Date
    ) -> [AICleanupEntry] {
        let fm = FileManager.default
        var brainRoots: [String] = []
        let standaloneBrain = "\(home)/.gemini/antigravity/brain"
        if isDirectoryNoFollow(standaloneBrain) {
            brainRoots.append(standaloneBrain)
        }
        let t3Antigravity = "\(home)/.t3/userdata/providers/antigravity"
        if isDirectoryNoFollow(t3Antigravity),
           let profiles = try? fm.contentsOfDirectory(atPath: t3Antigravity) {
            for profile in profiles where !profile.hasPrefix(".") {
                let candidate = "\(t3Antigravity)/\(profile)/antigravity-acp/brain"
                if isDirectoryNoFollow(candidate) {
                    brainRoots.append(candidate)
                }
            }
        }

        var logPaths: [String] = []
        var logBytes: Int64 = 0
        var logOldestDays = 0
        var mediaPaths: [String] = []
        var mediaBytes: Int64 = 0
        var mediaOldestDays = 0

        for brainRoot in brainRoots {
            guard let convs = try? fm.contentsOfDirectory(atPath: brainRoot) else { continue }
            for conv in convs where UUID(uuidString: conv) != nil {
                let convDir = normalizePath("\(brainRoot)/\(conv)")
                guard isDirectoryNoFollow(convDir),
                      !foldersInUse.contains(convDir),
                      isDirectoryStale(atPath: convDir, olderThanSeconds: daySeconds, now: now) else {
                    continue
                }
                let convAge = ageInDays(of: convDir, now: now)
                for rel in [".system_generated/steps", ".system_generated/tasks"] {
                    let target = normalizePath("\(convDir)/\(rel)")
                    guard isDirectoryNoFollow(target),
                          guardEngine.allowsPath(
                              target,
                              snapshot: snapshot,
                              allowExplicitAICleanupSubpaths: true,
                              allowLocalICloudInstaller: false,
                              checkRunningOwner: false,
                              checkLiveFiles: true
                          ) else {
                        continue
                    }
                    let size = FastDiskScanner.directorySizeSingleThread(atPath: target)
                    if size > 0 {
                        logPaths.append(target)
                        logBytes += size
                        logOldestDays = max(logOldestDays, convAge)
                    }
                }
                let mediaDir = normalizePath("\(convDir)/.tempmediaStorage")
                if isDirectoryNoFollow(mediaDir),
                   guardEngine.allowsPath(
                       mediaDir,
                       snapshot: snapshot,
                       allowExplicitAICleanupSubpaths: true,
                       allowLocalICloudInstaller: false,
                       checkRunningOwner: false,
                       checkLiveFiles: true
                   ) {
                    let size = FastDiskScanner.directorySizeSingleThread(atPath: mediaDir)
                    if size > 0 {
                        mediaPaths.append(mediaDir)
                        mediaBytes += size
                        mediaOldestDays = max(mediaOldestDays, convAge)
                    }
                }
            }
        }

        var entries: [AICleanupEntry] = []
        if let first = logPaths.first, logBytes > 1_000_000 {
            entries.append(AICleanupEntry(
                name: "Antigravity Command Output Logs",
                path: first,
                extraPaths: Array(logPaths.dropFirst()),
                sizeBytes: logBytes,
                ageDays: logOldestDays,
                isSelected: false
            ))
        }
        if let first = mediaPaths.first, mediaBytes > 1_000_000 {
            entries.append(AICleanupEntry(
                name: "Antigravity Temp Media",
                path: first,
                extraPaths: Array(mediaPaths.dropFirst()),
                sizeBytes: mediaBytes,
                ageDays: mediaOldestDays,
                isSelected: false
            ))
        }
        return entries
    }

    // MARK: - Category 4: Developer Tools & Package Caches

    private static func scanDeveloperTools(
        home: String,
        systemCoreSimulatorCachesPath: String = "/Library/Developer/CoreSimulator/Caches",
        guardEngine: SafeDeleteGuard,
        snapshot: RunningAppSnapshot
    ) async -> (items: [CleanItem], claimedPrefixes: Set<String>) {
        let fm = FileManager.default
        let caches = "\(home)/Library/Caches"
        var claimed = Set<String>()
        var pending: [(name: String, path: String, detail: String)] = []

        // Always claim ~/Library/Caches roots owned by Dev Tools so User Caches never wipes protected siblings (e.g. dlx, virtualenvs).
        let alwaysClaimed = [
            "\(caches)/Homebrew",
            "\(caches)/go-build",
            "\(caches)/pip",
            "\(caches)/pnpm",
            "\(caches)/Yarn",
            "\(caches)/typescript",
            "\(caches)/pypoetry",
            "\(caches)/com.apple.dt.Xcode",
            "\(caches)/org.swift.swiftpm",
            "\(home)/Library/Logs/JetBrains",
            "\(home)/Library/Logs/CoreSimulator",
            "\(home)/Library/Logs/Unity",
            "\(home)/Library/Caches/Godot",
            "\(home)/Library/Logs/Godot",
            "\(home)/Library/Logs/Unreal Engine",
            "\(home)/Library/Caches/com.epicgames.EpicGamesLauncher",
            "\(home)/Library/Logs/Eclipse",
            "\(home)/Library/Caches/QtProject",
            "\(home)/Library/Logs/QtCreator"
        ]
        for p in alwaysClaimed {
            claimed.insert(normalizePath(p))
        }

        let xcodeBusy = snapshot.isAnyRunning(bundleIDs: ["com.apple.dt.Xcode"], names: ["Xcode", "xcodebuild", "Simulator"])
        let goBusy = snapshot.isAnyRunning(names: ["go", "gopls"])
        let cargoBusy = snapshot.isAnyRunning(names: ["cargo", "rustup"])
        let rustSourcesBusy = snapshot.isAnyRunning(names: ["cargo", "rustup", "rustc", "rust-analyzer"])
        let dockerBusy = snapshot.isAnyRunning(bundleIDs: ["com.docker.docker"], names: ["docker", "com.docker.backend"])
        let nodeBusy = snapshot.isAnyRunning(names: ["npm", "pnpm", "yarn", "bun"])

        func addTarget(name: String, path: String, guardBusy: Bool = false) {
            guard !guardBusy, lstatExists(path), !isSymlink(path) else { return }
            guard guardEngine.allowsPath(path, snapshot: snapshot, checkRunningOwner: false) else { return }
            pending.append((name, path, ShellRunner.displayPath(path)))
        }

        // JS / Node (KEEP ~/.npm/_npx, pnpm/dlx, ~/.yarn/berry/cache!)
        addTarget(name: "npm Cache", path: "\(home)/.npm/_cacache", guardBusy: nodeBusy)
        addTarget(name: "npm Logs", path: "\(home)/.npm/_logs", guardBusy: nodeBusy)
        addTarget(name: "npm Prebuilds", path: "\(home)/.npm/_prebuilds", guardBusy: nodeBusy)
        if isDirectoryNoFollow("\(caches)/pnpm"),
           let pnpmEntries = try? fm.contentsOfDirectory(atPath: "\(caches)/pnpm") {
            for entry in pnpmEntries where entry.hasPrefix("metadata") {
                addTarget(name: "pnpm \(entry)", path: "\(caches)/pnpm/\(entry)", guardBusy: nodeBusy)
            }
        }
        addTarget(name: "Bun Install Cache", path: "\(home)/.bun/install/cache", guardBusy: nodeBusy)
        addTarget(name: "Yarn Cache", path: "\(caches)/Yarn", guardBusy: nodeBusy)
        addTarget(name: "TypeScript Cache", path: "\(caches)/typescript")
        for tool in ["turbo", "vite", "webpack", "eslint", "prettier", "node-gyp"] {
            addTarget(name: "\(tool) Cache", path: "\(home)/.cache/\(tool)")
        }

        // Python (KEEP pypoetry/virtualenvs!)
        addTarget(name: "pip Cache", path: "\(caches)/pip")
        addTarget(name: "uv Python Cache", path: "\(home)/.cache/uv")
        addTarget(name: "Poetry Artifacts", path: "\(caches)/pypoetry/artifacts")
        addTarget(name: "Poetry Cache", path: "\(caches)/pypoetry/cache")
        for tool in ["ruff", "mypy", "pytest", "pre-commit"] {
            addTarget(name: "\(tool) Cache", path: "\(home)/.cache/\(tool)")
        }

        // Go / Rust / Swift / Mobile / Xcode
        addTarget(name: "Go Build Cache", path: "\(caches)/go-build", guardBusy: goBusy)
        addTarget(name: "Go Module Cache", path: "\(home)/go/pkg/mod/cache", guardBusy: goBusy)
        addTarget(name: "Cargo Registry Cache", path: "\(home)/.cargo/registry/cache", guardBusy: cargoBusy)
        addTarget(name: "Cargo Unpacked Sources", path: "\(home)/.cargo/registry/src", guardBusy: rustSourcesBusy)
        addTarget(name: "Cargo Git Checkouts", path: "\(home)/.cargo/git/checkouts", guardBusy: rustSourcesBusy)
        addTarget(name: "Rustup Downloads", path: "\(home)/.rustup/downloads", guardBusy: cargoBusy)

        if !xcodeBusy, isDirectoryNoFollow("\(home)/Library/Developer/Xcode/DerivedData"),
           let derived = try? fm.contentsOfDirectory(atPath: "\(home)/Library/Developer/Xcode/DerivedData") {
            for entry in derived where !entry.hasPrefix(".") {
                addTarget(name: "Xcode DerivedData · \(entry)", path: "\(home)/Library/Developer/Xcode/DerivedData/\(entry)")
            }
        }
        addTarget(name: "Xcode Cache", path: "\(caches)/com.apple.dt.Xcode", guardBusy: xcodeBusy)

        if !xcodeBusy, isDirectoryNoFollow("\(home)/Library/Developer/CoreSimulator/Caches"),
           let simCaches = try? fm.contentsOfDirectory(atPath: "\(home)/Library/Developer/CoreSimulator/Caches") {
            for entry in simCaches where !entry.hasPrefix(".") {
                addTarget(name: "CoreSimulator Cache · \(entry)", path: "\(home)/Library/Developer/CoreSimulator/Caches/\(entry)")
            }
        }
        let sfRestricted: UInt32 = 0x00080000
        if !xcodeBusy, isDirectoryNoFollow(systemCoreSimulatorCachesPath),
           let sysSimCaches = try? fm.contentsOfDirectory(atPath: systemCoreSimulatorCachesPath) {
            for entry in sysSimCaches where !entry.hasPrefix(".") {
                let full = normalizePath("\(systemCoreSimulatorCachesPath)/\(entry)")
                var st = stat()
                guard lstat(full, &st) == 0, (st.st_flags & sfRestricted) == 0 else { continue }
                addTarget(name: "System CoreSimulator Cache · \(entry)", path: full)
            }
        }
        if isDirectoryNoFollow("\(home)/Library/Logs/CoreSimulator"),
           let simLogs = try? fm.contentsOfDirectory(atPath: "\(home)/Library/Logs/CoreSimulator") {
            for entry in simLogs where !entry.hasPrefix(".") {
                addTarget(name: "CoreSimulator Log · \(entry)", path: "\(home)/Library/Logs/CoreSimulator/\(entry)")
            }
        }
        addTarget(name: "SwiftPM Cache", path: "\(caches)/org.swift.swiftpm")
        addTarget(name: "SwiftPM ~/.cache", path: "\(home)/.cache/swift-package-manager")

        // Expo caches (KEEP state.json!)
        let expoCaches = [
            "expo-go",
            "android-apk-cache",
            "ios-simulator-app-cache",
            "native-modules-cache",
            "schema-cache",
            "template-cache",
            "versions-cache"
        ]
        for sub in expoCaches {
            addTarget(name: "Expo \(sub)", path: "\(home)/.expo/\(sub)")
        }

        // Homebrew downloads (skip *.incomplete) & old logs (> 7d)
        let brewDownloads = "\(caches)/Homebrew/downloads"
        if isDirectoryNoFollow(brewDownloads), let entries = try? fm.contentsOfDirectory(atPath: brewDownloads) {
            for entry in entries where !entry.hasPrefix(".") && !entry.hasSuffix(".incomplete") {
                addTarget(name: "Homebrew · \(entry)", path: "\(brewDownloads)/\(entry)")
            }
        }
        let now = Date()
        let brewLogs = "/opt/homebrew/var/log"
        if isDirectoryNoFollow(brewLogs), let entries = try? fm.contentsOfDirectory(atPath: brewLogs) {
            for entry in entries where entry.contains(".log") {
                let full = "\(brewLogs)/\(entry)"
                if ageSeconds(of: full, now: now) >= 7 * daySeconds {
                    addTarget(name: "Homebrew Log · \(entry)", path: full)
                }
            }
        }

        // Cloud / DB / Virtualization
        addTarget(name: "kubectl Discovery Cache", path: "\(home)/.kube/cache/discovery")
        addTarget(name: "kubectl HTTP Cache", path: "\(home)/.kube/cache/http")
        addTarget(name: "Tart Cache", path: "\(home)/.tart/cache")
        if isDirectoryNoFollow("\(home)/Library/Logs/JetBrains"),
           let jbLogs = try? fm.contentsOfDirectory(atPath: "\(home)/Library/Logs/JetBrains") {
            for entry in jbLogs where !entry.hasPrefix(".") {
                addTarget(name: "JetBrains Log · \(entry)", path: "\(home)/Library/Logs/JetBrains/\(entry)")
            }
        }
        if isDirectoryNoFollow("\(home)/Library/Logs/Google"),
           let googleLogs = try? fm.contentsOfDirectory(atPath: "\(home)/Library/Logs/Google") {
            for entry in googleLogs where entry.hasPrefix("AndroidStudio") {
                let full = "\(home)/Library/Logs/Google/\(entry)"
                claimed.insert(normalizePath(full))
                addTarget(name: "Android Studio Log · \(entry)", path: full)
            }
        }
        addTarget(name: "Unity Logs", path: "\(home)/Library/Logs/Unity")
        addTarget(name: "Godot Cache", path: "\(home)/Library/Caches/Godot")
        addTarget(name: "Godot Logs", path: "\(home)/Library/Logs/Godot")
        addTarget(name: "Unreal Engine Logs", path: "\(home)/Library/Logs/Unreal Engine")
        addTarget(name: "Epic Games Launcher Cache", path: "\(home)/Library/Caches/com.epicgames.EpicGamesLauncher")
        addTarget(name: "Eclipse Logs", path: "\(home)/Library/Logs/Eclipse")
        addTarget(name: "Qt Project Cache", path: "\(home)/Library/Caches/QtProject")
        addTarget(name: "Qt Creator Logs", path: "\(home)/Library/Logs/QtCreator")
        addTarget(name: "Docker Buildx Cache", path: "\(home)/.docker/buildx/cache", guardBusy: dockerBusy)

        let dedupedPending = deduplicatePending(pending)
        let sizes = await parallelSizes(paths: dedupedPending.map(\.path))
        var items: [CleanItem] = []
        for (entry, size) in zip(dedupedPending, sizes) where size > 0 {
            items.append(CleanItem(
                name: entry.name,
                path: entry.path,
                sizeBytes: size,
                detail: entry.detail,
                requiresAdmin: needsAdminPrivilege(path: entry.path),
                action: .removePath,
                isSelected: true
            ))
        }
        return (items.sorted { $0.sizeBytes > $1.sizeBytes }, claimed)
    }

    // MARK: - Category 5: System Caches & Logs (Admin-elevated)

    private static func scanSystemCaches(
        home: String,
        guardEngine: SafeDeleteGuard,
        snapshot: RunningAppSnapshot
    ) async -> [CleanItem] {
        let fm = FileManager.default
        let now = Date()
        var pending: [(name: String, path: String, detail: String, requiresAdmin: Bool, isSelected: Bool)] = []

        // 1. /Library/Caches (*.cache, *.tmp, *.log regular files > 7d, plus iconservices.store)
        let libCaches = "/Library/Caches"
        if isDirectoryNoFollow(libCaches), let entries = try? fm.contentsOfDirectory(atPath: libCaches) {
            let safeExts: Set<String> = ["cache", "tmp", "log"]
            for entry in entries where !entry.hasPrefix(".") {
                let full = "\(libCaches)/\(entry)"
                if entry == "com.apple.iconservices.store" {
                    guard guardEngine.allowsPath(full, snapshot: snapshot, checkRunningOwner: false) else { continue }
                    let days = ageInDays(of: full, now: now)
                    pending.append(("Icon Services Store", full, full, true, days >= 7))
                } else {
                    let ext = (entry as NSString).pathExtension.lowercased()
                    guard safeExts.contains(ext) else { continue }
                    var st = stat()
                    guard lstat(full, &st) == 0,
                          (st.st_mode & S_IFMT) == S_IFREG,
                          (st.st_flags & sfDataless) == 0 else { continue }
                    let days = ageInDays(of: full, now: now)
                    guard days >= 7,
                          guardEngine.allowsPath(full, snapshot: snapshot, checkRunningOwner: false) else { continue }
                    pending.append(("System Cache · \(entry)", full, full, true, true))
                }
            }
        }

        // 2. /Library/Logs/{DiagnosticReports,Adobe,CreativeCloud}/* (regular files > 7d)
        let systemLogRoots: [(label: String, path: String)] = [
            ("Diagnostic Report", "/Library/Logs/DiagnosticReports"),
            ("Adobe Log", "/Library/Logs/Adobe"),
            ("CreativeCloud Log", "/Library/Logs/CreativeCloud")
        ]
        for root in systemLogRoots where isDirectoryNoFollow(root.path) {
            var logFiles: [String] = []
            collectMatchingFiles(under: root.path, maxDepth: 3, matching: { _ in true }, into: &logFiles)
            for full in logFiles {
                guard ageInDays(of: full, now: now) >= 7,
                      guardEngine.allowsPath(full, snapshot: snapshot, checkRunningOwner: false) else { continue }
                let entry = (full as NSString).lastPathComponent
                pending.append(("\(root.label) · \(entry)", full, full, true, true))
            }
        }

        // 3. /private/var/log/*.{log,gz,asl} (regular files > 7d)
        let varLog = "/private/var/log"
        if isDirectoryNoFollow(varLog), let entries = try? fm.contentsOfDirectory(atPath: varLog) {
            let logExts: Set<String> = ["log", "gz", "asl"]
            for entry in entries where !entry.hasPrefix(".") {
                let ext = (entry as NSString).pathExtension.lowercased()
                guard logExts.contains(ext) else { continue }
                let full = "\(varLog)/\(entry)"
                var st = stat()
                guard lstat(full, &st) == 0,
                      (st.st_mode & S_IFMT) == S_IFREG,
                      (st.st_flags & sfDataless) == 0 else { continue }
                guard ageInDays(of: full, now: now) >= 7,
                      guardEngine.allowsPath(full, snapshot: snapshot, checkRunningOwner: false) else { continue }
                pending.append(("System Log · \(entry)", full, full, true, true))
            }
        }

        // 4. Rosetta 2 update bundle (Apple Silicon)
        #if arch(arm64)
        let rosettaBundle = "/Library/Apple/usr/share/rosetta/rosetta_update_bundle"
        if lstatExists(rosettaBundle), !isSymlink(rosettaBundle),
           guardEngine.allowsPath(rosettaBundle, snapshot: snapshot, checkRunningOwner: false) {
            let days = ageInDays(of: rosettaBundle, now: now)
            pending.append(("Rosetta 2 Update Bundle", rosettaBundle, rosettaBundle, true, days >= 7))
        }
        #endif

        // 5. /private/var/folders/*/*/C/*/{com.apple.gpuarchiver,com.apple.metal,com.apple.metalfe} (> 1d)
        //    and /private/var/folders/*/*/T/*/com.apple.idleassetsd/CFNetworkDownload_*.tmp (> 60m)
        let gpuNames: Set<String> = ["com.apple.gpuarchiver", "com.apple.metal", "com.apple.metalfe"]
        let vfRoot = "/private/var/folders"
        if let tier1 = readableSubdirs(of: vfRoot) {
            for t1 in tier1 {
                guard let tier2 = readableSubdirs(of: t1) else { continue }
                for t2 in tier2 {
                    // C/*/com.apple.{gpuarchiver,metal,metalfe}
                    let cRoot = "\(t2)/C"
                    if let cBundles = readableSubdirs(of: cRoot) {
                        for bundleDir in cBundles {
                            guard let leaves = readableSubdirs(of: bundleDir) else { continue }
                            for leaf in leaves {
                                let name = (leaf as NSString).lastPathComponent
                                guard gpuNames.contains(name) else { continue }
                                guard isDirectoryStale(atPath: leaf, olderThanSeconds: daySeconds, now: now),
                                      guardEngine.allowsPath(leaf, snapshot: snapshot, checkRunningOwner: false) else {
                                    continue
                                }
                                let owner = (bundleDir as NSString).lastPathComponent
                                let admin = needsAdminPrivilege(path: leaf)
                                pending.append(("GPU Shader Cache · \(owner)", leaf, leaf, admin, true))
                            }
                        }
                    }

                    // T/*/com.apple.idleassetsd/CFNetworkDownload_*.tmp (> 60m)
                    let tRoot = "\(t2)/T"
                    if let tBundles = readableSubdirs(of: tRoot) {
                        for bundleDir in tBundles {
                            let idleDir = "\(bundleDir)/com.apple.idleassetsd"
                            guard isDirectoryNoFollow(idleDir),
                                  let entries = try? fm.contentsOfDirectory(atPath: idleDir) else { continue }
                            for entry in entries where entry.hasPrefix("CFNetworkDownload_") && entry.hasSuffix(".tmp") {
                                let full = "\(idleDir)/\(entry)"
                                guard ageSeconds(of: full, now: now) >= 3600,
                                      guardEngine.allowsPath(full, snapshot: snapshot, checkRunningOwner: false) else {
                                    continue
                                }
                                let admin = needsAdminPrivilege(path: full)
                                pending.append(("Idle Asset Temp · \(entry)", full, full, admin, true))
                            }
                        }
                    }
                }
            }
        }

        // Deduplicate by normalized path.
        var seen = Set<String>()
        let unique = pending.filter { seen.insert(normalizePath($0.path)).inserted }
        let sizes = await parallelSizes(paths: unique.map(\.path))

        var items: [CleanItem] = []
        for (entry, size) in zip(unique, sizes) where size > 0 {
            items.append(CleanItem(
                name: entry.name,
                path: entry.path,
                sizeBytes: size,
                detail: entry.detail,
                requiresAdmin: entry.requiresAdmin,
                action: .removePath,
                isSelected: entry.isSelected
            ))
        }
        return items.sorted { $0.sizeBytes > $1.sizeBytes }
    }

    // MARK: - Categories 1 (Part B) & 6: User Essentials + App Leftovers & Orphaned Caches

    private static func scanUserEssentialsAndLeftovers(
        home: String,
        staleDays: Int,
        guardEngine: SafeDeleteGuard,
        snapshot: RunningAppSnapshot,
        claimedPrefixes: Set<String>,
        claimedExactPaths: Set<String>,
        installed: InstalledSoftwareIndex,
        foldersInUse: FoldersInUse,
        now: Date
    ) async -> (userEssentials: [CleanItem], leftovers: [CleanItem]) {
        let fm = FileManager.default
        let safetyFloorDays = max(staleDays, 30)
        let safetyFloorSeconds = TimeInterval(safetyFloorDays) * daySeconds

        // Build case-folded exact + ancestor sets so ancestor/descendant claims resolve in O(depth).
        var claimedLowerExact = Set<String>()
        var claimedLowerAncestors = Set<String>()
        for raw in claimedExactPaths.union(claimedPrefixes) {
            let lower = normalizePath(raw).lowercased()
            claimedLowerExact.insert(lower)
            var cursor = (lower as NSString).deletingLastPathComponent
            while !cursor.isEmpty && cursor != "/" {
                claimedLowerAncestors.insert(cursor)
                let next = (cursor as NSString).deletingLastPathComponent
                if next == cursor { break }
                cursor = next
            }
        }

        func isClaimed(_ path: String) -> Bool {
            let lower = normalizePath(path).lowercased()
            if claimedLowerExact.contains(lower) || claimedLowerAncestors.contains(lower) {
                return true
            }
            var cursor = (lower as NSString).deletingLastPathComponent
            while !cursor.isEmpty && cursor != "/" {
                if claimedLowerExact.contains(cursor) {
                    return true
                }
                let next = (cursor as NSString).deletingLastPathComponent
                if next == cursor { break }
                cursor = next
            }
            return false
        }

        let trashLowerPrefix = normalizePath("\(home)/.Trash").lowercased() + "/"
        func isRegisteredInstalledApp(_ bundleID: String) -> Bool {
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
                return false
            }
            let norm = normalizePath(url.path)
            guard !norm.lowercased().hasPrefix(trashLowerPrefix) else {
                return false
            }
            return lstatExists(norm)
        }

        func isOrphanIdentifier(_ rawID: String) -> Bool {
            let lower = rawID.lowercased()
            if lower.contains(".group.") || lower.contains(".com.apple.") {
                return false
            }
            let stripped = stripLeadingTeamID(from: rawID)
            let lowerStripped = stripped.lowercased()
            return isReverseDNSIdentifier(rawID)
                && !lower.hasPrefix("com.apple.")
                && !lower.hasPrefix("group.")
                && !lowerStripped.hasPrefix("com.apple.")
                && !lowerStripped.hasPrefix("group.")
                && !installed.owns(identifier: rawID)
                && !installed.owns(identifier: stripped)
                && !snapshot.isOwnerLikelyRunning(forIdentifier: rawID)
                && !snapshot.isOwnerLikelyRunning(forIdentifier: stripped)
                && !isRegisteredInstalledApp(rawID)
                && (stripped == rawID || !isRegisteredInstalledApp(stripped))
        }

        var userPending: [(name: String, path: String, detail: String)] = []
        var leftoverPending: [(name: String, path: String, detail: String, lastChange: Date?)] = []

        let scanner = LeftoverScanner(
            index: installed,
            foldersInUse: foldersInUse,
            removedIdentifiers: Set(leftIdentifiers(home: home).filter(isOrphanIdentifier)),
            staleDays: staleDays,
            now: now
        )

        /// Adds data of a removed app. Caches inside may already be listed in other categories, `deduplicateCategories`
        /// takes their size off.
        func addLeftover(_ item: LeftoverScanner.Leftover, hasDocuments: Bool = false) {
            guard guardEngine.allowsPath(item.path, snapshot: snapshot, allowUnusedData: true) else { return }
            // A narrow window cuts the middle of the line, so warnings go first.
            let detail = [
                LeftoverScanner.mayHoldPasswords(item.path) ? "may hold passwords" : nil, hasDocuments ? "has documents" : nil,
                item.reason.rawValue, "untouched \(DataAge.days(since: item.lastChange, now: now)) days"
            ].compactMap { $0 }.joined(separator: ", ")
            leftoverPending.append((item.name, item.path, "\(detail) · \(ShellRunner.displayPath(item.path))", item.lastChange))
        }

        /// A quiet folder of a removed app in `Caches` or `Logs` is a leftover, everything else there is an ordinary cache.
        /// A folder that has to stay is neither: a job or a running program can live right in its cache.
        func addCache(_ name: String, _ path: String, identifier: String) {
            guard !isClaimed(path), !scanner.isUsed(path) else { return }
            if isReverseDNSIdentifier(identifier), isDirectoryNoFollow(path) {
                if isOrphanIdentifier(identifier), let item = scanner.leftover(name, at: path, identifier: identifier, unsureDays: staleDays) {
                    return addLeftover(item)
                }
                if LeftoverScanner.isIrreplaceable(path) { return }
            }
            guard guardEngine.allowsPath(path, snapshot: snapshot, checkRunningOwner: true) else { return }
            userPending.append((name, path, ShellRunner.displayPath(path)))
        }

        // 1. ~/Library/Caches/*
        let userCaches = "\(home)/Library/Caches"
        if !isSymlink(userCaches), let entries = try? fm.contentsOfDirectory(atPath: userCaches) {
            for entry in entries where !entry.hasPrefix(".") {
                addCache(entry, "\(userCaches)/\(entry)", identifier: entry)
            }
        }

        // 2. ~/Library/Logs/*
        let userLogs = "\(home)/Library/Logs"
        if !isSymlink(userLogs), let entries = try? fm.contentsOfDirectory(atPath: userLogs) {
            for entry in entries where !entry.hasPrefix(".") {
                addCache("\(entry) Logs", "\(userLogs)/\(entry)", identifier: entry)
            }
        }

        // 3. ~/Library/Application Support/CrashReporter/* (> staleDays)
        let crashReporter = "\(home)/Library/Application Support/CrashReporter"
        if isDirectoryNoFollow(crashReporter), let entries = try? fm.contentsOfDirectory(atPath: crashReporter) {
            for entry in entries where !entry.hasPrefix(".") {
                let full = "\(crashReporter)/\(entry)"
                guard !isClaimed(full),
                      ageSeconds(of: full, now: now) >= safetyFloorSeconds,
                      guardEngine.allowsPath(full, snapshot: snapshot, checkRunningOwner: true) else {
                    continue
                }
                userPending.append(("Crash Report · \(entry)", full, ShellRunner.displayPath(full)))
            }
        }

        // 3b. Update packages that Electron apps keep after installing them. A fresh one may wait for a restart.
        let updatePackages = "\(home)/Library/Application Support/Caches"
        if isDirectoryNoFollow(updatePackages), let entries = try? fm.contentsOfDirectory(atPath: updatePackages) {
            for entry in entries where entry.hasSuffix("-updater") {
                let full = "\(updatePackages)/\(entry)"
                guard !isClaimed(full), isDirectoryNoFollow(full), scanner.quietSince(full, days: 7) != nil,
                      guardEngine.allowsPath(full, snapshot: snapshot, checkRunningOwner: true) else { continue }
                userPending.append(("Downloaded Update · \(entry.dropLast("-updater".count))", full, ShellRunner.displayPath(full)))
            }
        }

        // 4. ~/Library/Saved Application State/* (> staleDays)
        let savedState = "\(home)/Library/Saved Application State"
        if isDirectoryNoFollow(savedState), let entries = try? fm.contentsOfDirectory(atPath: savedState) {
            for entry in entries where !entry.hasPrefix(".") {
                let full = "\(savedState)/\(entry)"
                let rawID = entry.hasSuffix(".savedState") ? String(entry.dropLast(".savedState".count)) : entry
                guard !isClaimed(full), !snapshot.isOwnerLikelyRunning(forIdentifier: rawID) else { continue }
                if isOrphanIdentifier(rawID) {
                    if let item = scanner.leftover("Saved State · \(rawID)", at: full, identifier: rawID) { addLeftover(item) }
                } else if scanner.quietSince(full) != nil, guardEngine.allowsPath(full, snapshot: snapshot, checkRunningOwner: false) {
                    userPending.append(("Saved State · \(rawID)", full, ShellRunner.displayPath(full)))
                }
            }
        }

        // 5. Broken LaunchAgents / LaunchDaemons pointing to deleted *.app bundles (no age wait).
        let launchDirs = [
            "\(home)/Library/LaunchAgents",
            "/Library/LaunchAgents",
            "/Library/LaunchDaemons"
        ]
        for dir in launchDirs where isDirectoryNoFollow(dir) {
            guard let entries = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            for entry in entries where !entry.hasPrefix(".") && entry.lowercased().hasSuffix(".plist") {
                if entry.lowercased().hasPrefix("com.apple.") { continue }
                let full = "\(dir)/\(entry)"
                guard !isClaimed(full),
                      let dict = readSmallPlist(atPath: full) else {
                    continue
                }
                let label = (dict["Label"] as? String) ?? (entry as NSString).deletingPathExtension
                if label.lowercased().hasPrefix("com.apple.") || snapshot.isOwnerLikelyRunning(forIdentifier: label) {
                    continue
                }
                let execPath = (dict["Program"] as? String) ?? (dict["ProgramArguments"] as? [String])?.first
                guard let execPath,
                      let missingApp = missingAppBundlePath(fromExecutable: execPath),
                      guardEngine.allowsPath(full, snapshot: snapshot, checkRunningOwner: false, checkLiveFiles: false) else {
                    continue
                }
                let missingName = (missingApp as NSString).lastPathComponent
                leftoverPending.append(("Broken Launch Agent · \(entry)", full, "missing \(missingName) · \(ShellRunner.displayPath(full))", nil))
            }
        }

        // 6. Broken NativeMessagingHosts manifests pointing to deleted *.app bundles.
        // Do not filter via claimedPrefixes because browser support dirs are claimed for caches only.
        let appSupportRoot = "\(home)/Library/Application Support"
        if isDirectoryNoFollow(appSupportRoot) {
            var nmhDirs: [String] = []
            var stack: [(path: String, depth: Int)] = [(appSupportRoot, 0)]
            while let current = stack.popLast() {
                guard let entries = try? fm.contentsOfDirectory(atPath: current.path) else { continue }
                for entry in entries where !entry.hasPrefix(".") && !entry.hasPrefix("com.apple.") {
                    let full = "\(current.path)/\(entry)"
                    guard isDirectoryNoFollow(full) else { continue }
                    if entry == "NativeMessagingHosts" {
                        nmhDirs.append(full)
                    } else if current.depth < 2 {
                        stack.append((full, current.depth + 1))
                    }
                }
            }
            for nmhDir in nmhDirs {
                guard let entries = try? fm.contentsOfDirectory(atPath: nmhDir) else { continue }
                for entry in entries where !entry.hasPrefix(".") && entry.lowercased().hasSuffix(".json") {
                    let full = normalizePath("\(nmhDir)/\(entry)")
                    let stem = (entry as NSString).deletingPathExtension
                    if stem.lowercased().hasPrefix("com.apple.") || snapshot.isOwnerLikelyRunning(forIdentifier: stem) {
                        continue
                    }
                    if claimedExactPaths.contains(full) { continue }
                    guard let execPath = readNativeMessagingHostPath(atPath: full),
                          let missingApp = missingAppBundlePath(fromExecutable: execPath),
                          guardEngine.allowsPath(full, snapshot: snapshot, checkRunningOwner: true, checkLiveFiles: false) else {
                        continue
                    }
                    let missingName = (missingApp as NSString).lastPathComponent
                    leftoverPending.append(("Broken Native Host · \(entry)", full, "missing \(missingName) · \(ShellRunner.displayPath(full))", nil))
                }
            }
        }

        // 7. Orphaned sandboxed containers (bundle ID dirs and UUID containers via metadata plist).
        let containersDir = "\(home)/Library/Containers"
        if isDirectoryNoFollow(containersDir), let entries = try? fm.contentsOfDirectory(atPath: containersDir) {
            for entry in entries where !entry.hasPrefix(".") {
                let full = "\(containersDir)/\(entry)"
                guard isDirectoryNoFollow(full) else { continue }
                let resolvedID: String?
                if isReverseDNSIdentifier(entry) {
                    resolvedID = entry
                } else if UUID(uuidString: entry) != nil,
                          let meta = readSmallPlist(atPath: "\(full)/.com.apple.containermanagerd.metadata.plist"),
                          let metaID = meta["MCMMetadataIdentifier"] as? String {
                    resolvedID = metaID
                } else {
                    resolvedID = nil
                }
                guard let bundleID = resolvedID, isOrphanIdentifier(bundleID),
                      let item = scanner.leftover("Container · \(bundleID)", at: full, identifier: bundleID) else { continue }
                // Sandboxed apps keep what the user made with them right here.
                let documents = (try? fm.contentsOfDirectory(atPath: "\(full)/Data/Documents")) ?? []
                addLeftover(item, hasDocuments: documents.contains { !$0.hasPrefix(".") })
            }
        }

        // 8. Orphaned reverse-DNS folders in Application Support, HTTPStorages, WebKit, Application Scripts.
        let orphanFolderRoots: [(label: String, path: String, stripSuffix: String?)] = [
            ("Support", "\(home)/Library/Application Support", nil),
            ("HTTP Storage", "\(home)/Library/HTTPStorages", ".binarycookies"),
            ("WebKit", "\(home)/Library/WebKit", nil),
            ("App Scripts", "\(home)/Library/Application Scripts", nil),
            ("Support", "/Library/Application Support", nil),
            ("Helper Tool", "/Library/PrivilegedHelperTools", nil)
        ]
        for root in orphanFolderRoots where isDirectoryNoFollow(root.path) {
            guard let entries = try? fm.contentsOfDirectory(atPath: root.path) else { continue }
            for entry in entries where !entry.hasPrefix(".") {
                let rawID: String
                if let suffix = root.stripSuffix, entry.lowercased().hasSuffix(suffix) {
                    rawID = String(entry.dropLast(suffix.count))
                } else {
                    rawID = entry
                }
                let full = "\(root.path)/\(entry)"
                guard isOrphanIdentifier(rawID), !root.path.hasPrefix("/Library/") || scanner.isLeftForAllUsers(identifier: rawID, at: full),
                      let item = scanner.leftover("\(root.label) · \(rawID)", at: full, identifier: rawID) else { continue }
                addLeftover(item)
            }
        }

        // 8b. Folders with any other name: matched against everything installed on this Mac.
        var found = scanner.supportFolders(in: "\(home)/Library/Application Support")
        found += scanner.supportFolders(in: "/Library/Application Support", isShared: true)
        for vendor in ["JetBrains", "Google"] {
            for root in ["Application Support", "Caches", "Logs"] {
                found += scanner.oldIDEFolders(in: "\(home)/Library/\(root)/\(vendor)")
            }
        }
        // Reading other apps' shared containers without Full Disk Access makes macOS ask about every one of them.
        if ShellRunner.hasFullDiskAccess() {
            found += scanner.groupContainers(in: "\(home)/Library/Group Containers")
        }
        found.forEach { addLeftover($0) }

        // 9. Orphaned reverse-DNS preference plists (Preferences and Preferences/ByHost).
        let prefsDir = "\(home)/Library/Preferences"
        if isDirectoryNoFollow(prefsDir), let entries = try? fm.contentsOfDirectory(atPath: prefsDir) {
            for entry in entries where !entry.hasPrefix(".") && entry.lowercased().hasSuffix(".plist") {
                let rawID = (entry as NSString).deletingPathExtension
                let full = "\(prefsDir)/\(entry)"
                guard isOrphanIdentifier(rawID), let item = scanner.leftover("Prefs · \(rawID)", at: full, identifier: rawID) else { continue }
                addLeftover(item)
            }
        }

        let byHostDir = "\(home)/Library/Preferences/ByHost"
        if isDirectoryNoFollow(byHostDir), let entries = try? fm.contentsOfDirectory(atPath: byHostDir) {
            for entry in entries where !entry.hasPrefix(".") && entry.lowercased().hasSuffix(".plist") {
                let stem = (entry as NSString).deletingPathExtension
                guard let dot = stem.lastIndex(of: ".") else { continue }
                let hostSuffix = String(stem[stem.index(after: dot)...])
                guard UUID(uuidString: hostSuffix) != nil || (hostSuffix.count >= 12 && hostSuffix.allSatisfy(\.isHexDigit)) else {
                    continue
                }
                let rawID = String(stem[..<dot])
                let full = "\(byHostDir)/\(entry)"
                guard isOrphanIdentifier(rawID), let item = scanner.leftover("ByHost Prefs · \(rawID)", at: full, identifier: rawID) else { continue }
                addLeftover(item)
            }
        }

        // 10. Mail Downloads untouched depth-2 attachment files (birthtime check, > staleDays & > 5 MB when Mail is closed).
        let mailRunning = snapshot.isAnyRunning(bundleIDs: ["com.apple.mail"], names: ["Mail"])
        if !mailRunning {
            let cutoff = now.timeIntervalSince1970 - safetyFloorSeconds
            let uid = getuid()
            let mailDownloadRoots = [
                "\(home)/Library/Mail Downloads",
                "\(home)/Library/Containers/com.apple.mail/Data/Library/Mail Downloads"
            ]
            for root in mailDownloadRoots where isDirectoryNoFollow(root) {
                guard let folders = try? fm.contentsOfDirectory(atPath: root) else { continue }
                for folder in folders where !folder.hasPrefix(".") {
                    let folderPath = "\(root)/\(folder)"
                    var dSt = stat()
                    guard lstat(folderPath, &dSt) == 0,
                          (dSt.st_mode & S_IFMT) == S_IFDIR,
                          (dSt.st_flags & sfDataless) == 0 else { continue }
                    let dBirth = TimeInterval(dSt.st_birthtimespec.tv_sec) + TimeInterval(dSt.st_birthtimespec.tv_nsec) / 1_000_000_000.0
                    guard dBirth > 0 && dBirth < cutoff else { continue }

                    guard let files = try? fm.contentsOfDirectory(atPath: folderPath) else { continue }
                    for file in files where !file.hasPrefix(".") {
                        let fileFull = "\(folderPath)/\(file)"
                        var fSt = stat()
                        guard lstat(fileFull, &fSt) == 0,
                              (fSt.st_mode & S_IFMT) == S_IFREG,
                              (fSt.st_flags & sfDataless) == 0,
                              fSt.st_nlink == 1,
                              fSt.st_uid == uid else { continue }
                        let fBirth = TimeInterval(fSt.st_birthtimespec.tv_sec) + TimeInterval(fSt.st_birthtimespec.tv_nsec) / 1_000_000_000.0
                        let fMtime = TimeInterval(fSt.st_mtimespec.tv_sec) + TimeInterval(fSt.st_mtimespec.tv_nsec) / 1_000_000_000.0
                        guard fBirth > 0,
                              fMtime <= fBirth + 2.0,
                              fBirth <= dBirth + 2.0 else { continue }
                        guard !isClaimed(fileFull),
                              guardEngine.allowsPath(fileFull, snapshot: snapshot, checkRunningOwner: false) else {
                            continue
                        }
                        if Int64(fSt.st_blocks) * 512 > 5_000_000 {
                            userPending.append(("Mail Download · \(file)", fileFull, ShellRunner.displayPath(fileFull)))
                        }
                    }
                }
            }
        }

        let uniqueUser = deduplicatePending(userPending)
        var seenLeftovers = Set<String>()
        let uniqueLeftovers = leftoverPending.filter { seenLeftovers.insert(normalizePath($0.path).lowercased()).inserted }
        let userSizes = await parallelSizes(paths: uniqueUser.map(\.path))
        let leftoverSizes = await parallelSizes(paths: uniqueLeftovers.map(\.path))

        var userItems: [CleanItem] = []
        for (entry, size) in zip(uniqueUser, userSizes) where size > 0 {
            userItems.append(CleanItem(
                name: entry.name,
                path: entry.path,
                sizeBytes: size,
                detail: entry.detail,
                requiresAdmin: needsAdminPrivilege(path: entry.path),
                action: .removePath,
                isSelected: true
            ))
        }

        var leftoverItems: [CleanItem] = []
        for (entry, size) in zip(uniqueLeftovers, leftoverSizes) where size > 0 {
            leftoverItems.append(CleanItem(
                name: entry.name,
                path: entry.path,
                sizeBytes: size,
                detail: entry.detail,
                requiresAdmin: needsAdminPrivilege(path: entry.path),
                action: .removePath,
                unchangedSince: entry.lastChange,
                isSelected: false
            ))
        }

        leftoverItems.sort { $0.sizeBytes > $1.sizeBytes }
        if leftoverItems.count > maxOrphanLeftovers {
            leftoverItems = Array(leftoverItems.prefix(maxOrphanLeftovers))
        }

        return (userItems.sorted { $0.sizeBytes > $1.sizeBytes }, leftoverItems)
    }

    /// Identifiers that apps leave in preferences, caches and containers. Install receipts are no proof: packages without an
    /// app have one while they are installed.
    private static func leftIdentifiers(home: String) -> Set<String> {
        var found = Set<String>()
        let folders = [
            "Preferences", "Preferences/ByHost", "Caches", "HTTPStorages", "WebKit", "Saved Application State",
            "Application Scripts", "Containers"
        ].map { "\(home)/Library/\($0)" }
        for folder in folders {
            for entry in (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [] where !entry.hasPrefix(".") {
                var id = entry
                for suffix in [".plist", ".binarycookies", ".savedState"] where id.hasSuffix(suffix) {
                    id.removeLast(suffix.count)
                }
                // Per-machine preferences end with the hardware UUID.
                if let dot = id.lastIndex(of: "."), UUID(uuidString: String(id[id.index(after: dot)...])) != nil {
                    id = String(id[..<dot])
                }
                found.insert(id)
            }
        }
        return found
    }

    // MARK: - Old project builds

    private static func scanStaleProjects(
        _ scanner: StaleProjectScanner,
        home: String,
        guardEngine: SafeDeleteGuard,
        snapshot: RunningAppSnapshot
    ) async -> [CleanItem] {
        // Agents build projects in their own worktrees, the rest of their folders stays protected.
        let folders = scanner.buildFolders(in: home).filter {
            guardEngine.allowsPath($0.path, snapshot: snapshot, allowExplicitAICleanupSubpaths: true, allowUnusedData: true, checkRunningOwner: false)
        }
        let sizes = await parallelSizes(paths: folders.map(\.path))
        return zip(folders, sizes).filter { $0.1 >= 10_000_000 }.map { folder, size in
            let days = DataAge.days(since: folder.lastActivity, now: scanner.now)
            let age = days == 1 ? "1 day" : "\(days) days"
            let isAnyAge = scanner.staleDays == 0, isOnItsOwn = folder.repository == folder.path
            let note = folder.isInUse ? "in use now"
                : isAnyAge ? "changed \(days == 0 ? "less than a day" : age) ago"
                : "\(isOnItsOwn ? "build" : "project") untouched \(age)"
            return CleanItem(
                name: ((isOnItsOwn ? folder.path : (folder.path as NSString).deletingLastPathComponent) as NSString).lastPathComponent,
                path: folder.path,
                sizeBytes: size,
                detail: "\(note) · \(ShellRunner.displayPath(folder.path))",
                requiresAdmin: needsAdminPrivilege(path: folder.path),
                unchangedSince: isAnyAge ? nil : scanner.now,
                project: folder.repository,
                isSelected: false
            )
        }.sorted { $0.sizeBytes > $1.sizeBytes }
    }

    // MARK: - Category 7: Device Firmware (*.ipsw)

    private static func scanDeviceFirmware(
        home: String,
        guardEngine: SafeDeleteGuard,
        snapshot: RunningAppSnapshot
    ) async -> [CleanItem] {
        let fm = FileManager.default
        var candidatePaths: [String] = []

        let iTunesDir = "\(home)/Library/iTunes"
        if isDirectoryNoFollow(iTunesDir), let entries = try? fm.contentsOfDirectory(atPath: iTunesDir) {
            for entry in entries where entry.hasSuffix(" Software Updates") {
                let updatesDir = "\(iTunesDir)/\(entry)"
                collectMatchingFiles(under: updatesDir, maxDepth: 2, matching: { ($0 as NSString).pathExtension.lowercased() == "ipsw" }, into: &candidatePaths)
            }
        }

        let groupContainers = "\(home)/Library/Group Containers"
        if isDirectoryNoFollow(groupContainers), let entries = try? fm.contentsOfDirectory(atPath: groupContainers) {
            for entry in entries where entry.hasSuffix(".group.com.apple.configurator") {
                let dir = "\(groupContainers)/\(entry)"
                collectMatchingFiles(under: dir, maxDepth: 4, matching: { ($0 as NSString).pathExtension.lowercased() == "ipsw" }, into: &candidatePaths)
            }
        }

        var seen = Set<String>()
        let filtered = candidatePaths.filter { path in
            let norm = normalizePath(path)
            guard seen.insert(norm).inserted else { return false }
            return guardEngine.allowsPath(norm, snapshot: snapshot, checkRunningOwner: false, checkLiveFiles: false)
        }

        let sizes = await parallelSizes(paths: filtered)
        var items: [CleanItem] = []
        for (path, size) in zip(filtered, sizes) where size > 0 {
            items.append(CleanItem(
                name: (path as NSString).lastPathComponent,
                path: path,
                sizeBytes: size,
                detail: ShellRunner.displayPath(path),
                requiresAdmin: false,
                action: .removePath,
                isSelected: false
            ))
        }
        return items.sorted { $0.sizeBytes > $1.sizeBytes }
    }

    // MARK: - Category 8: Installers & Disk Images (11 Locations + Pure Swift ZIP Reader)

    private static func scanInstallers(
        home: String,
        guardEngine: SafeDeleteGuard,
        snapshot: RunningAppSnapshot
    ) async -> [CleanItem] {
        // All 11 non-Homebrew Mole locations (Homebrew downloads live under Developer Tools).
        let locations = [
            "\(home)/Downloads",
            "\(home)/Desktop",
            "\(home)/Documents",
            "\(home)/Public",
            "\(home)/Library/Downloads",
            "/Users/Shared",
            "/Users/Shared/Downloads",
            "\(home)/Library/Mobile Documents/com~apple~CloudDocs/Downloads",
            "\(home)/Library/Containers/com.apple.mail/Data/Library/Mail Downloads",
            "\(home)/Library/Application Support/Telegram Desktop",
            "\(home)/Downloads/Telegram Desktop"
        ]

        let directExts: Set<String> = ["dmg", "pkg", "mpkg", "iso", "xip"]
        let brewPrefix = normalizePath("\(home)/Library/Caches/Homebrew") + "/"
        var candidates: [(path: String, isICloud: Bool, otherFiles: Int)] = []
        var seen = Set<String>()

        for loc in locations {
            let isICloud = loc.hasPrefix(guardEngine.mobileDocumentsRoot + "/")
            walkInstallers(
                dir: loc,
                depth: 0,
                maxDepth: 2,
                directExts: directExts,
                brewPrefix: brewPrefix,
                isICloud: isICloud,
                seen: &seen,
                into: &candidates
            )
        }

        let validated = candidates.filter { cand in
            guardEngine.allowsPath(
                cand.path,
                snapshot: snapshot,
                allowExplicitAICleanupSubpaths: false,
                allowLocalICloudInstaller: cand.isICloud,
                checkRunningOwner: false,
                checkLiveFiles: false
            )
        }

        let sizes = await parallelSizes(paths: validated.map(\.path))
        var items: [CleanItem] = []
        for (entry, size) in zip(validated, sizes) where size > 0 {
            items.append(CleanItem(
                name: (entry.path as NSString).lastPathComponent,
                path: entry.path,
                sizeBytes: size,
                detail: (entry.otherFiles > 0 ? "has \(entry.otherFiles.formatted()) other files · " : "") + ShellRunner.displayPath(entry.path),
                requiresAdmin: needsAdminPrivilege(path: entry.path),
                action: .removePath,
                otherFiles: entry.otherFiles,
                isSelected: false
            ))
        }
        return items.sorted { $0.sizeBytes > $1.sizeBytes }
    }

    private static func walkInstallers(
        dir: String,
        depth: Int,
        maxDepth: Int,
        directExts: Set<String>,
        brewPrefix: String,
        isICloud: Bool,
        seen: inout Set<String>,
        into output: inout [(path: String, isICloud: Bool, otherFiles: Int)]
    ) {
        var dirSt = stat()
        guard lstat(dir, &dirSt) == 0,
              (dirSt.st_mode & S_IFMT) == S_IFDIR,
              (dirSt.st_flags & sfDataless) == 0 else {
            return
        }
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: dir) else { return }

        for entry in entries where !entry.hasPrefix(".") {
            let full = "\(dir)/\(entry)"
            let norm = normalizePath(full)
            if norm.hasPrefix(brewPrefix) { continue }

            var st = stat()
            guard lstat(norm, &st) == 0 else { continue }
            let mode = st.st_mode & S_IFMT
            if mode == S_IFLNK { continue }
            if (st.st_flags & sfDataless) != 0 { continue }

            let ext = (entry as NSString).pathExtension.lowercased()
            if directExts.contains(ext) {
                let isValidInstallerType = mode == S_IFREG || (mode == S_IFDIR && (ext == "pkg" || ext == "mpkg"))
                if isValidInstallerType && seen.insert(norm).inserted {
                    output.append((norm, isICloud, 0))
                }
                continue
            }
            if mode == S_IFREG && ext == "zip" {
                if let otherFiles = otherFilesInInstallerZip(atPath: norm), seen.insert(norm).inserted {
                    output.append((norm, isICloud, otherFiles))
                }
                continue
            }
            if mode == S_IFDIR && depth + 1 < maxDepth {
                // Never descend into macOS bundles or heavy dependency trees.
                if ext == "app" || ext == "framework" || ext == "bundle" || entry == "node_modules" || entry == ".git" {
                    continue
                }
                walkInstallers(
                    dir: norm,
                    depth: depth + 1,
                    maxDepth: maxDepth,
                    directExts: directExts,
                    brewPrefix: brewPrefix,
                    isICloud: isICloud,
                    seen: &seen,
                    into: &output
                )
            }
        }
    }

    /// Pure Swift ZIP Central Directory reader (supports ZIP32 and ZIP64, zero subprocesses).
    /// Reads the last <= 65,557 bytes for EOCD `0x06054b50`. An archive with a program among its first 50 `0x02014b50`
    /// entries is an installer. The whole list then shows how many files do not belong to the program: a backup of
    /// somebody's folder may have a program in it too. Nil means that this is not an installer.
    private static func otherFilesInInstallerZip(atPath path: String) -> Int? {
        // Pre-check with lstat before open() so dataless iCloud stubs never hydrate.
        var lst = stat()
        guard lstat(path, &lst) == 0,
              (lst.st_mode & S_IFMT) == S_IFREG,
              (lst.st_flags & sfDataless) == 0,
              lst.st_size >= 22 else {
            return nil
        }

        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        defer { close(fd) }

        var st = stat()
        guard fstat(fd, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFREG,
              (st.st_flags & sfDataless) == 0,
              st.st_size >= 22 else {
            return nil
        }

        let fileSize = UInt64(st.st_size)
        let tailLen = Int(min(fileSize, 65_577))
        let tailOffset = off_t(fileSize - UInt64(tailLen))
        var tail = [UInt8](repeating: 0, count: tailLen)
        let tailRead = tail.withUnsafeMutableBytes { buf in
            pread(fd, buf.baseAddress, tailLen, tailOffset)
        }
        guard tailRead >= 22 else { return nil }

        // Locate EOCD record `0x06054b50` (little-endian: 50 4B 05 06).
        var eocdIndex: Int? = nil
        var i = tailRead - 22
        while i >= 0 {
            if tail[i] == 0x50 && tail[i + 1] == 0x4B && tail[i + 2] == 0x05 && tail[i + 3] == 0x06 {
                let commentLen = Int(readUInt16LE(tail, at: i + 20))
                if i + 22 + commentLen == tailRead {
                    eocdIndex = i
                    break
                }
            }
            if i == 0 { break }
            i -= 1
        }
        guard let eocd = eocdIndex else { return nil }

        let totalEntries = UInt64(readUInt16LE(tail, at: eocd + 10))
        var cdSize = UInt64(readUInt32LE(tail, at: eocd + 12))
        var cdOffset = UInt64(readUInt32LE(tail, at: eocd + 16))

        // Handle ZIP64 EOCD Locator (`0x07064b50`) & ZIP64 EOCD (`0x06064b50`) when 32-bit fields saturate.
        if (cdOffset == 0xFFFF_FFFF || cdSize == 0xFFFF_FFFF || totalEntries == 0xFFFF) && eocd >= 20 {
            let loc = eocd - 20
            if tail[loc] == 0x50 && tail[loc + 1] == 0x4B && tail[loc + 2] == 0x06 && tail[loc + 3] == 0x07 {
                let z64Offset = readUInt64LE(tail, at: loc + 8)
                if z64Offset <= fileSize && fileSize - z64Offset >= 56 {
                    var z64 = [UInt8](repeating: 0, count: 56)
                    let zRead = z64.withUnsafeMutableBytes { buf in
                        pread(fd, buf.baseAddress, 56, off_t(z64Offset))
                    }
                    if zRead == 56 && z64[0] == 0x50 && z64[1] == 0x4B && z64[2] == 0x06 && z64[3] == 0x06 {
                        cdSize = readUInt64LE(z64, at: 40)
                        cdOffset = readUInt64LE(z64, at: 48)
                    }
                }
            }
        }

        // An archive with a longer list is not a download of one program, and one with a damaged list stays out as well.
        guard cdSize >= 46, cdSize <= 64 * 1024 * 1024, cdOffset < fileSize, fileSize - cdOffset >= cdSize else { return nil }
        let length = Int(cdSize)
        var cdBuf = [UInt8](repeating: 0, count: min(length, 256 * 1024))
        guard pread(fd, &cdBuf, cdBuf.count, off_t(cdOffset)) == cdBuf.count else { return nil }

        var cursor = 0
        var entries = 0
        var hasProgram = false
        var otherFiles = 0
        while cursor < length {
            if entries == 50 {
                guard hasProgram else { return nil }
                if cdBuf.count < length {
                    cdBuf = [UInt8](repeating: 0, count: length)
                    guard pread(fd, &cdBuf, length, off_t(cdOffset)) == length else { return nil }
                }
            }
            guard cursor + 46 <= cdBuf.count,
                  cdBuf[cursor] == 0x50 && cdBuf[cursor + 1] == 0x4B && cdBuf[cursor + 2] == 0x01 && cdBuf[cursor + 3] == 0x02 else {
                return nil
            }
            let nameLen = Int(readUInt16LE(cdBuf, at: cursor + 28))
            let extraLen = Int(readUInt16LE(cdBuf, at: cursor + 30))
            let commentLen = Int(readUInt16LE(cdBuf, at: cursor + 32))
            let nameStart = cursor + 46
            guard nameStart + nameLen <= cdBuf.count else { return nil }

            switch installerEntryKind(String(decoding: cdBuf[nameStart..<(nameStart + nameLen)], as: UTF8.self).lowercased()) {
            case .program: hasProgram = true
            case .otherFile: otherFiles += 1
            case .ignored: break
            }
            cursor = nameStart + nameLen + extraLen + commentLen
            entries += 1
        }
        return hasProgram && cursor == length ? otherFiles : nil
    }

    private enum InstallerEntryKind { case program, otherFile, ignored }

    private static func installerEntryKind(_ lowerEntry: String) -> InstallerEntryKind {
        // Only a real bundle is a program, phones name folders "ru.example.app" too.
        if lowerEntry.contains(".app/contents/") || lowerEntry.contains(".pkg/contents/")
            || [".pkg", ".dmg", ".xip"].contains(where: lowerEntry.hasSuffix) {
            return lowerEntry.hasPrefix("__macosx/") ? .ignored : .program
        }
        let name = lowerEntry.split(separator: "/").last ?? ""
        if lowerEntry.hasSuffix("/") || lowerEntry.hasPrefix("__macosx/") || name.hasPrefix("._") || name == ".ds_store" || name == "icon\r" {
            return .ignored
        }
        // Notes that developers put next to a program.
        let words = String(name.filter(\.isLetter))
        let isNote = ["readme", "license", "licence", "changelog", "releasenotes", "copying", "eula"].contains(where: words.hasPrefix)
        return isNote ? .ignored : .otherFile
    }

    @inline(__always)
    private static func readUInt16LE(_ bytes: [UInt8], at offset: Int) -> UInt16 {
        UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
    }

    @inline(__always)
    private static func readUInt32LE(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
    }

    @inline(__always)
    private static func readUInt64LE(_ bytes: [UInt8], at offset: Int) -> UInt64 {
        UInt64(readUInt32LE(bytes, at: offset))
            | (UInt64(readUInt32LE(bytes, at: offset + 4)) << 32)
    }

    // MARK: - Admin Batch Elevation & Tool Actions

    private static func isSafeAdminPath(_ path: String, home: String) -> Bool {
        guard path.hasPrefix("/"),
              !path.contains("\0"),
              !path.contains("\n"),
              !path.contains("\r"),
              path.rangeOfCharacter(from: .controlCharacters) == nil else {
            return false
        }
        let comps = path.split(separator: "/")
        guard !comps.contains("..") && !comps.contains(".") else { return false }

        let norm = normalizePath(path)
        guard appleScriptEscape(norm) != nil,
              ShellRunner.isSafeRemovalPath(norm),
              !isCriticalSystemDeletionPath(norm, home: home),
              !hasSymlinkAncestor(path: norm) else {
            return false
        }

        let parent = (norm as NSString).deletingLastPathComponent
        let leaf = (norm as NSString).lastPathComponent
        guard let canonicalParent = canonicalizePath(parent) else {
            return false
        }
        let canonicalFull = canonicalParent == "/" ? "/\(leaf)" : "\(canonicalParent)/\(leaf)"
        return ShellRunner.isSafeRemovalPath(canonicalFull)
            && !isCriticalSystemDeletionPath(canonicalFull, home: home)
    }

    private static func safeTrashDestinationPath(for normSource: String, home: String) -> String? {
        let trashRoot = normalizePath("\(home)/.Trash")
        var trashSt = stat()
        guard lstat(trashRoot, &trashSt) == 0,
              (trashSt.st_mode & S_IFMT) == S_IFDIR,
              !hasSymlinkAncestor(path: trashRoot) else {
            return nil
        }
        let rawLeaf = (normSource as NSString).lastPathComponent
        let cleanedScalars = rawLeaf.unicodeScalars.filter { scalar in
            scalar.value >= 0x20 && scalar.value != 0x7F && scalar != "/" && scalar != "\0"
        }
        var safeLeaf = String(String.UnicodeScalarView(cleanedScalars))
        if safeLeaf.isEmpty || safeLeaf == "." || safeLeaf == ".." {
            safeLeaf = "item"
        }
        if safeLeaf.count > 120 {
            safeLeaf = String(safeLeaf.prefix(120))
        }
        let dest = normalizePath("\(trashRoot)/\(UUID().uuidString.lowercased())-\(safeLeaf)")
        guard dest.lowercased().hasPrefix(trashRoot.lowercased() + "/"),
              appleScriptEscape(dest) != nil else {
            return nil
        }
        return dest
    }

    private static func removeAdminItemsBatched(
        _ items: [(item: CleanItem, isInstaller: Bool, isICloudInstaller: Bool, staysInTrash: Bool)],
        moveToTrash: Bool,
        home: String
    ) async -> (freedBytes: Int64, removedCount: Int, keptTrashPaths: [String]) {
        let uid = getuid()
        let gid = getgid()
        var planned: [(item: CleanItem, norm: String, dest: String?, staysInTrash: Bool)] = []
        var commands: [String] = []

        for entry in items {
            let norm = normalizePath(entry.item.path)
            guard isSafeAdminPath(norm, home: home) else { continue }
            if moveToTrash || entry.staysInTrash {
                guard let dest = safeTrashDestinationPath(for: norm, home: home) else { continue }
                commands.append(
                    "/bin/mv -n -- \(shellSingleQuote(norm)) \(shellSingleQuote(dest)) && /usr/sbin/chown -Rh \(uid):\(gid) -- \(shellSingleQuote(dest))"
                )
                planned.append((entry.item, norm, dest, entry.staysInTrash))
            } else {
                commands.append("/bin/rm -rf -- \(shellSingleQuote(norm))")
                planned.append((entry.item, norm, nil, entry.staysInTrash))
            }
        }
        guard !commands.isEmpty else { return (0, 0, []) }

        let shellScript = commands.joined(separator: "; ")
        guard let escapedScript = appleScriptEscape(shellScript) else {
            return (0, 0, [])
        }
        let asScript = "do shell script \"\(escapedScript)\" with administrator privileges with prompt \"Mirix Cleaner needs administrator privileges to clean selected system caches and logs.\""

        let res = await ShellRunner.run(
            executable: "/usr/bin/osascript",
            arguments: ["-e", asScript],
            timeoutSeconds: 180
        )

        let err = res.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        if res.exitCode != 0 && (err.contains("-128")
            || err.localizedCaseInsensitiveContains("user canceled")
            || err.localizedCaseInsensitiveContains("user cancelled")) {
            return (0, 0, [])
        }

        // Verify actual removals directly on disk rather than trusting exit code alone.
        var freed: Int64 = 0
        var removed = 0
        var keptTrashPaths: [String] = []
        for entry in planned {
            if !lstatExists(entry.norm) {
                freed += entry.item.sizeBytes
                removed += 1
                if entry.staysInTrash, let dest = entry.dest, lstatExists(dest) {
                    keptTrashPaths.append(dest)
                }
            }
        }
        return (freed, removed, keptTrashPaths)
    }

    private static func removeAdminTrashItemsBatched(_ rawPaths: [String], home: String) async -> Set<String> {
        let trashRoot = normalizePath("\(home)/.Trash")
        guard let canonicalTrashRoot = canonicalizePath(trashRoot) else { return [] }
        let lowerCanonPrefix = canonicalTrashRoot.lowercased() + "/"

        var seen = Set<String>()
        var safePaths: [String] = []
        for raw in rawPaths {
            let norm = normalizePath(raw)
            guard seen.insert(norm.lowercased()).inserted,
                  isSafeTrashChild(norm, home: home),
                  ShellRunner.isSafeRemovalPath(norm) else {
                continue
            }
            let parent = (norm as NSString).deletingLastPathComponent
            let leaf = (norm as NSString).lastPathComponent
            guard let canonicalParent = canonicalizePath(parent) else { continue }
            let canonicalFull = canonicalParent == "/" ? "/\(leaf)" : "\(canonicalParent)/\(leaf)"
            guard canonicalFull.lowercased().hasPrefix(lowerCanonPrefix) else { continue }
            safePaths.append(norm)
        }
        guard !safePaths.isEmpty else { return [] }

        let shellScript = safePaths
            .map { "/bin/rm -rf -- \(shellSingleQuote($0))" }
            .joined(separator: "; ")
        guard let escapedScript = appleScriptEscape(shellScript) else { return [] }
        let asScript = "do shell script \"\(escapedScript)\" with administrator privileges with prompt \"Mirix Cleaner needs administrator privileges to empty remaining items in Trash.\""

        let res = await ShellRunner.run(
            executable: "/usr/bin/osascript",
            arguments: ["-e", asScript],
            timeoutSeconds: 180
        )

        let err = res.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        if res.exitCode != 0 && (err.contains("-128")
            || err.localizedCaseInsensitiveContains("user canceled")
            || err.localizedCaseInsensitiveContains("user cancelled")) {
            return []
        }

        var removed = Set<String>()
        for norm in safePaths where !lstatExists(norm) {
            removed.insert(norm)
        }
        return removed
    }

    private static func executeToolAction(_ action: CleanItemAction) async -> Bool {
        switch action {
        case .removePath, .removeStaleChildren:
            return false
        case .simctlDeleteUnavailable:
            let res = await ShellRunner.run(executable: "/usr/bin/xcrun", arguments: ["simctl", "delete", "unavailable"], timeoutSeconds: 60)
            return res.exitCode == 0
        case .brewCleanup:
            guard let brew = ShellRunner.brewPath else { return false }
            let res = await ShellRunner.run(executable: brew, arguments: ["cleanup", "--prune=all"], timeoutSeconds: 120)
            return res.exitCode == 0
        case .dockerPrune:
            let docker = ["/opt/homebrew/bin/docker", "/usr/local/bin/docker"].first { FileManager.default.isExecutableFile(atPath: $0) }
            guard let docker else { return false }
            let res = await ShellRunner.run(executable: docker, arguments: ["system", "prune", "-f"], timeoutSeconds: 120)
            return res.exitCode == 0
        case .goCleanCache:
            guard let go = findExecutable(["/opt/homebrew/bin/go", "/usr/local/go/bin/go", "/usr/local/bin/go"]) else { return false }
            let res = await ShellRunner.run(executable: go, arguments: ["clean", "-cache"], environment: ["GOTOOLCHAIN": "local"], timeoutSeconds: 60)
            return res.exitCode == 0
        case .goCleanModCache:
            guard let go = findExecutable(["/opt/homebrew/bin/go", "/usr/local/go/bin/go", "/usr/local/bin/go"]) else { return false }
            let res = await ShellRunner.run(executable: go, arguments: ["clean", "-modcache"], environment: ["GOTOOLCHAIN": "local"], timeoutSeconds: 60)
            return res.exitCode == 0
        case .tmutilDelete:
            return false
        }
    }

    private static func findExecutable(_ candidates: [String]) -> String? {
        candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private static func shellSingleQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func appleScriptEscape(_ value: String) -> String? {
        if value.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F || CharacterSet.newlines.contains($0) }) {
            return nil
        }
        return value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    // MARK: - Low-Level Filesystem & Guard Helpers

    private final class BoundedSizingPool: @unchecked Sendable {
        static let shared = BoundedSizingPool(maxWorkers: maxSizingConcurrency)

        private let maxWorkers: Int
        private let queue = DispatchQueue(label: "com.mirix.clean.sizing", qos: .userInitiated, attributes: .concurrent)
        private let lock = NSLock()
        private var activeWorkers = 0
        private var pending: [@Sendable () -> Void] = []
        private var head = 0

        init(maxWorkers: Int) {
            self.maxWorkers = max(1, maxWorkers)
        }

        func runSizes(paths: [String]) async -> [Int64] {
            guard !paths.isEmpty else { return [] }
            return await withCheckedContinuation { continuation in
                let state = OSAllocatedUnfairLock(initialState: (results: [Int64](repeating: 0, count: paths.count), remaining: paths.count))
                for idx in paths.indices {
                    let p = paths[idx]
                    enqueue {
                        let sz = FastDiskScanner.directorySizeSingleThread(atPath: p)
                        let completed = state.withLock { s -> [Int64]? in
                            s.results[idx] = sz
                            s.remaining -= 1
                            return s.remaining == 0 ? s.results : nil
                        }
                        if let completed {
                            continuation.resume(returning: completed)
                        }
                    }
                }
            }
        }

        private func enqueue(_ work: @escaping @Sendable () -> Void) {
            let shouldLaunch: Bool = lock.withLock {
                pending.append(work)
                if activeWorkers < maxWorkers {
                    activeWorkers += 1
                    return true
                }
                return false
            }
            if shouldLaunch {
                queue.async { [self] in
                    while true {
                        let next: (@Sendable () -> Void)? = lock.withLock {
                            guard head < pending.count else {
                                pending.removeAll(keepingCapacity: true)
                                head = 0
                                activeWorkers -= 1
                                return nil
                            }
                            let job = pending[head]
                            head += 1
                            if head >= 64 && head * 2 >= pending.count {
                                pending.removeFirst(head)
                                head = 0
                            }
                            return job
                        }
                        guard let next else { return }
                        next()
                    }
                }
            }
        }
    }

    private static func parallelSizes(paths: [String]) async -> [Int64] {
        await BoundedSizingPool.shared.runSizes(paths: paths)
    }

    private static func deduplicatePending(_ items: [(name: String, path: String, detail: String)]) -> [(name: String, path: String, detail: String)] {
        var seen = Set<String>()
        var out: [(name: String, path: String, detail: String)] = []
        out.reserveCapacity(items.count)
        for item in items {
            let norm = normalizePath(item.path)
            if seen.insert(norm.lowercased()).inserted {
                out.append((item.name, norm, item.detail))
            }
        }
        return out
    }

    private static func deduplicateCategories(_ categories: [CleanCategory]) -> [CleanCategory] {
        var claimedExactLower = Set<String>()
        var claimedAncestorsLower = Set<String>()
        var out: [CleanCategory] = []

        for var cat in categories {
            var uniqueItems: [CleanItem] = []
            uniqueItems.reserveCapacity(cat.items.count)
            for item in cat.items {
                let lower = normalizePath(item.path).lowercased()
                if claimedExactLower.contains(lower) { continue }
                var item = item
                if claimedAncestorsLower.contains(lower) {
                    // Part of this folder is already listed. Data of a removed app is still offered as a whole, without
                    // the size of that part.
                    guard cat.id == "app_leftovers", item.unchangedSince != nil else { continue }
                    let listed = out.flatMap(\.items).filter { normalizePath($0.path).lowercased().hasPrefix(lower + "/") }
                    item = item.with(sizeBytes: max(0, item.sizeBytes - listed.reduce(0) { $0 + $1.sizeBytes }))
                }
                var hasClaimedAncestor = false
                var cursor = (lower as NSString).deletingLastPathComponent
                while !cursor.isEmpty && cursor != "/" {
                    if claimedExactLower.contains(cursor) {
                        hasClaimedAncestor = true
                        break
                    }
                    let next = (cursor as NSString).deletingLastPathComponent
                    if next == cursor { break }
                    cursor = next
                }
                if hasClaimedAncestor { continue }

                claimedExactLower.insert(lower)
                var anc = (lower as NSString).deletingLastPathComponent
                while !anc.isEmpty && anc != "/" {
                    claimedAncestorsLower.insert(anc)
                    let next = (anc as NSString).deletingLastPathComponent
                    if next == anc { break }
                    anc = next
                }
                uniqueItems.append(item)
            }
            if !uniqueItems.isEmpty || cat.id == "trash" {
                cat.items = uniqueItems.sorted { $0.sizeBytes > $1.sizeBytes }
                out.append(cat)
            }
        }
        return out
    }

    private static func isCriticalSystemDeletionPath(_ rawPath: String, home: String) -> Bool {
        let lower = normalizePath(rawPath).lowercased()
        let lowerHome = normalizePath(home).lowercased()

        if lower == "/" || lower == "/users" || lower == "/volumes" || lower == lowerHome {
            return true
        }
        let comps = lower.split(separator: "/", omittingEmptySubsequences: true)
        if comps.count == 2 && comps[0] == "users" {
            return true
        }

        let blockedPrefixes = [
            "/system",
            "/bin",
            "/sbin",
            "/dev",
            "/etc",
            "/private/etc",
            "/library/keychains",
            "/library/extensions",
            "/private/var/db",
            "/private/var/root",
            "/var/db",
            "/var/root"
        ]
        for prefix in blockedPrefixes {
            if lower == prefix || lower.hasPrefix(prefix + "/") {
                return true
            }
        }

        if lower == "/usr" || (lower.hasPrefix("/usr/") && !lower.hasPrefix("/usr/local/")) {
            return true
        }
        if lower == "/library/apple" || lower.hasPrefix("/library/apple/") {
            let rosetta = "/library/apple/usr/share/rosetta/rosetta_update_bundle"
            if lower == rosetta || lower.hasPrefix(rosetta + "/") {
                return false
            }
            return true
        }
        return false
    }

    private static func canonicalizePath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return normalizePath(String(cString: resolved))
    }

    private static func isAllowedRootSymlink(_ path: String) -> Bool {
        let lower = path.lowercased()
        let allowedTargets: [String: Set<String>] = [
            "/var": ["private/var", "/private/var"],
            "/tmp": ["private/tmp", "/private/tmp"],
            "/etc": ["private/etc", "/private/etc"]
        ]
        guard let expected = allowedTargets[lower] else { return false }
        var buf = [CChar](repeating: 0, count: Int(PATH_MAX))
        let len = readlink(path, &buf, buf.count - 1)
        guard len > 0 else { return false }
        buf[len] = 0
        return expected.contains(String(cString: buf).lowercased())
    }

    private static func hasSymlinkAncestor(path: String) -> Bool {
        var cursor = (path as NSString).deletingLastPathComponent
        while !cursor.isEmpty && cursor != "/" {
            if isSymlink(cursor) && !isAllowedRootSymlink(cursor) {
                return true
            }
            let next = (cursor as NSString).deletingLastPathComponent
            if next == cursor { break }
            cursor = next
        }
        return false
    }

    private static func normalizePath(_ path: String) -> String {
        if path == "/" { return "/" }
        var s = URL(fileURLWithPath: path).standardizedFileURL.path
        while s.count > 1 && s.hasSuffix("/") {
            s.removeLast()
        }
        if s == "/tmp" {
            return "/private/tmp"
        }
        if s.hasPrefix("/tmp/") {
            return "/private" + s
        }
        if s == "/var" { return "/private/var" }
        if s.hasPrefix("/var/") { return "/private" + s }
        if s == "/etc" { return "/private/etc" }
        if s.hasPrefix("/etc/") { return "/private" + s }
        return s
    }

    private static func isInsideTrash(_ normPath: String, home: String) -> Bool {
        normPath.lowercased().hasPrefix("\(home.lowercased())/.trash/")
    }

    private static func isSafeTrashChild(_ rawPath: String, home: String) -> Bool {
        guard rawPath.hasPrefix("/"),
              !rawPath.contains("\0"),
              !rawPath.contains("\n"),
              !rawPath.contains("\r"),
              rawPath.rangeOfCharacter(from: .controlCharacters) == nil else {
            return false
        }
        let rawComponents = rawPath.split(separator: "/")
        guard !rawComponents.contains("..") && !rawComponents.contains(".") else {
            return false
        }
        let trashRoot = normalizePath("\(home)/.Trash")
        let norm = normalizePath(rawPath)
        guard appleScriptEscape(norm) != nil else {
            return false
        }
        let lowerTrashPrefix = trashRoot.lowercased() + "/"
        guard norm.lowercased().hasPrefix(lowerTrashPrefix) else {
            return false
        }
        var trashSt = stat()
        guard lstat(trashRoot, &trashSt) == 0,
              (trashSt.st_mode & S_IFMT) == S_IFDIR,
              !hasSymlinkAncestor(path: trashRoot) else {
            return false
        }
        // Reject symlink intermediate directories inside ~/.Trash while allowing the target item itself to be a symlink.
        var cursor = (norm as NSString).deletingLastPathComponent
        while cursor.lowercased() != trashRoot.lowercased() {
            guard cursor.lowercased().hasPrefix(lowerTrashPrefix) else { return false }
            if isSymlink(cursor) { return false }
            let next = (cursor as NSString).deletingLastPathComponent
            if next == cursor { return false }
            cursor = next
        }
        return lstatExists(norm)
    }

    private static func readSmallPlist(atPath path: String) -> [String: Any]? {
        var st = stat()
        guard lstat(path, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFREG,
              (st.st_flags & sfDataless) == 0,
              st.st_size > 0,
              st.st_size <= 262_144 else {
            return nil
        }
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var buf = [UInt8](repeating: 0, count: Int(st.st_size))
        let n = read(fd, &buf, buf.count)
        guard n > 0 else { return nil }
        let data = Data(buf[0..<n])
        return (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any]
    }

    private static func readNativeMessagingHostPath(atPath path: String) -> String? {
        var st = stat()
        guard lstat(path, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFREG,
              (st.st_flags & sfDataless) == 0,
              st.st_size > 0,
              st.st_size <= 262_144 else {
            return nil
        }
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var buf = [UInt8](repeating: 0, count: Int(st.st_size))
        let n = read(fd, &buf, buf.count)
        guard n > 0 else { return nil }
        let data = Data(buf[0..<n])
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return nil
        }
        return obj["path"] as? String
    }

    private static func containerMetadataIdentifier(forPath path: String, home: String) -> String? {
        let containersPrefix = "\(home)/Library/Containers/"
        guard let range = path.range(of: containersPrefix, options: [.anchored, .caseInsensitive]) else {
            return nil
        }
        let tail = path[range.upperBound...]
        guard let segment = tail.split(separator: "/").first,
              UUID(uuidString: String(segment)) != nil else {
            return nil
        }
        let containerDir = String(path[..<segment.endIndex])
        guard isDirectoryNoFollow(containerDir),
              let meta = readSmallPlist(atPath: "\(containerDir)/.com.apple.containermanagerd.metadata.plist"),
              let metaID = meta["MCMMetadataIdentifier"] as? String,
              !metaID.isEmpty else {
            return nil
        }
        return metaID
    }

    private static func stripLeadingTeamID(from rawID: String) -> String {
        guard let dot = rawID.firstIndex(of: ".") else { return rawID }
        let prefix = rawID[..<dot]
        guard prefix.count == 10,
              prefix.unicodeScalars.allSatisfy({
                  ($0.value >= 65 && $0.value <= 90) || ($0.value >= 48 && $0.value <= 57)
              }) else {
            return rawID
        }
        return String(rawID[rawID.index(after: dot)...])
    }

    private static func isConfirmedMissing(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) != 0 && (errno == ENOENT || errno == ENOTDIR)
    }

    private static func missingAppBundlePath(fromExecutable execPath: String) -> String? {
        let lowerExec = execPath.lowercased()
        guard execPath.hasPrefix("/"),
              !execPath.contains("\0"),
              !lowerExec.hasPrefix("/volumes/"),
              !lowerExec.hasPrefix("/system/"),
              !lowerExec.hasPrefix("/library/apple/") else {
            return nil
        }
        guard let range = execPath.range(of: ".app/", options: .caseInsensitive) else {
            return nil
        }
        let appBundle = String(execPath[..<execPath.index(before: range.upperBound)])
        guard appBundle.hasPrefix("/"),
              isConfirmedMissing(appBundle),
              isConfirmedMissing(execPath) else {
            return nil
        }
        return appBundle
    }

    private static func formatAge(seconds: TimeInterval) -> String {
        if seconds >= daySeconds {
            return "\(Int(seconds / daySeconds))d old"
        }
        if seconds >= 3600 {
            return "\(Int(seconds / 3600))h old"
        }
        return "\(max(1, Int(seconds / 60)))m old"
    }

    private static func isICloudDownloadsPath(_ normPath: String, home: String) -> Bool {
        normPath.lowercased().hasPrefix("\(home.lowercased())/library/mobile documents/com~apple~clouddocs/downloads/")
    }

    private static func lstatExists(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0
    }

    private static func isSymlink(_ path: String) -> Bool {
        var st = stat()
        guard lstat(path, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFLNK
    }

    private static func isDirectoryNoFollow(_ path: String) -> Bool {
        var st = stat()
        guard lstat(path, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFDIR && (st.st_flags & sfDataless) == 0
    }

    private static func needsAdminPrivilege(path: String) -> Bool {
        var st = stat()
        guard lstat(path, &st) == 0 else { return false }
        if st.st_uid == 0 && geteuid() != 0 {
            return true
        }
        let parent = (path as NSString).deletingLastPathComponent
        if !parent.isEmpty {
            var parentSt = stat()
            if stat(parent, &parentSt) == 0
                && (parentSt.st_mode & mode_t(S_ISVTX)) != 0
                && st.st_uid != geteuid()
                && geteuid() != 0 {
                return true
            }
            if access(parent, W_OK) != 0 {
                return true
            }
        }
        return false
    }

    private static func hasLiveChromiumSingletonLock(at dir: String) -> Bool {
        !chromiumLocks(in: dir).isEmpty
    }

    private static func hasFirefoxParentLock(in supportRoot: String) -> Bool {
        !firefoxLocks(in: supportRoot).isEmpty
    }

    /// The process that holds a Chromium folder, 0 for a lock that cannot be read.
    private static func chromiumLocks(in dir: String) -> [(folder: String, process: pid_t)] {
        let lockPath = "\(dir)/SingletonLock"
        guard lstatExists(lockPath) else { return [] }
        guard let target = try? FileManager.default.destinationOfSymbolicLink(atPath: lockPath),
              let dash = target.lastIndex(of: "-"),
              let pid = pid_t(target[target.index(after: dash)...]), pid > 0 else {
            return [(dir, 0)]
        }
        // A dead process left the lock behind when it crashed.
        return kill(pid, 0) == 0 || errno == EPERM ? [(dir, pid)] : []
    }

    /// Open Firefox profiles with the processes that hold them, 0 for a lock that cannot be read.
    private static func firefoxLocks(in supportRoot: String) -> [(folder: String, process: pid_t)] {
        let profilesDir = "\(supportRoot)/Profiles"
        guard isDirectoryNoFollow(profilesDir),
              let profiles = try? FileManager.default.contentsOfDirectory(atPath: profilesDir) else {
            return []
        }
        return profiles.compactMap { profile in
            let folder = "\(profilesDir)/\(profile)"
            return [".parentlock", "parent.lock"].lazy.compactMap { lockHolder(ofFile: "\(folder)/\($0)") }.first.map { (folder, $0) }
        }
    }

    /// The process that locked a file, 0 when that is not known, nil for a file without a lock.
    private static func lockHolder(ofFile path: String) -> pid_t? {
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        if fd < 0 {
            return errno == ENOENT ? nil : 0
        }
        defer { close(fd) }
        var fl = flock()
        fl.l_type = Int16(F_WRLCK)
        fl.l_whence = Int16(SEEK_SET)
        fl.l_start = 0
        fl.l_len = 0
        if fcntl(fd, F_GETLK, &fl) != 0 {
            return 0
        }
        return fl.l_type == Int16(F_UNLCK) ? nil : max(fl.l_pid, 0)
    }

    private static func isChromiumProfileDirName(_ name: String) -> Bool {
        name == "Default" || name.hasPrefix("Profile ") || name == "Guest Profile" || name == "System Profile"
    }

    private static func fileHasActiveSQLiteSidecar(atPath path: String) -> Bool {
        let lower = path.lowercased()
        let sidecarSuffixes = ["-wal", "-shm", "-journal"]
        for suffix in sidecarSuffixes {
            if lower.hasSuffix(suffix) {
                let base = String(path.dropLast(suffix.count))
                if lstatExists(base) { return true }
            }
            if lstatExists(path + suffix) {
                return true
            }
        }
        return false
    }

    private static func containsLiveSocketOrActiveSQLite(atPath root: String, maxDepth: Int) -> Bool {
        var stack: [(path: String, depth: Int)] = [(root, 0)]

        while let current = stack.popLast() {
            guard let dir = opendir(current.path) else { continue }
            defer { closedir(dir) }

            var sidecarBases: [String] = []
            var subdirs: [String] = []

            while let entryPtr = readdir(dir) {
                let name = withUnsafePointer(to: &entryPtr.pointee.d_name) { ptr -> String in
                    ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) {
                        String(cString: $0)
                    }
                }
                if name == "." || name == ".." { continue }

                let lowerName = name.lowercased()
                if lowerName == "com.apple.e5rt.e5bundlecache" {
                    return true
                }

                let dtype = entryPtr.pointee.d_type
                if dtype == DT_SOCK { return true }
                if dtype == DT_LNK { continue }

                let child = current.path == "/" ? "/\(name)" : "\(current.path)/\(name)"
                if dtype == DT_UNKNOWN {
                    var st = stat()
                    if lstat(child, &st) == 0 {
                        let m = st.st_mode & S_IFMT
                        if m == S_IFSOCK { return true }
                        if m == S_IFLNK { continue }
                        if m == S_IFDIR && current.depth < maxDepth {
                            subdirs.append(child)
                        }
                    }
                } else if dtype == DT_DIR && current.depth < maxDepth {
                    subdirs.append(child)
                }

                if lowerName.hasSuffix("-wal") || lowerName.hasSuffix("-shm") {
                    sidecarBases.append(String(name.dropLast(4)))
                } else if lowerName.hasSuffix("-journal") {
                    sidecarBases.append(String(name.dropLast(8)))
                }
            }

            for base in sidecarBases where lstatExists("\(current.path)/\(base)") {
                return true
            }
            for sub in subdirs {
                stack.append((sub, current.depth + 1))
            }
        }
        return false
    }

    private static func ageSeconds(of path: String, now: Date) -> TimeInterval {
        var st = stat()
        guard lstat(path, &st) == 0 else { return 0 }
        let modTime = TimeInterval(st.st_mtimespec.tv_sec)
        return max(0, now.timeIntervalSince1970 - modTime)
    }

    private static func ageInDays(of path: String, now: Date) -> Int {
        Int(ageSeconds(of: path, now: now) / daySeconds)
    }

    private static func latestModificationAgeDays(
        of path: String,
        now: Date,
        maxDepth: Int = 3,
        maxEntries: Int = 2048,
        skipDirNames: Set<String> = [],
        filePredicate: ((String) -> Bool)? = nil,
        failSafeOnMaxDepth: Bool = false
    ) -> Int? {
        var rootSt = stat()
        guard lstat(path, &rootSt) == 0 else { return nil }
        let mode = rootSt.st_mode & S_IFMT
        if mode == S_IFLNK { return nil }
        if mode != S_IFDIR {
            let mod = TimeInterval(rootSt.st_mtimespec.tv_sec)
            return Int(max(0, now.timeIntervalSince1970 - mod) / daySeconds)
        }

        var newestTime: TimeInterval = filePredicate == nil ? TimeInterval(rootSt.st_mtimespec.tv_sec) : 0
        var matchedAny = (filePredicate == nil)
        var checked = 0
        var stack: [(path: String, depth: Int)] = [(path, 0)]

        while let current = stack.popLast() {
            guard let dir = opendir(current.path) else { return nil }
            defer { closedir(dir) }

            while let entryPtr = readdir(dir) {
                let name = withUnsafePointer(to: &entryPtr.pointee.d_name) { ptr -> String in
                    ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) {
                        String(cString: $0)
                    }
                }
                if name == "." || name == ".." { continue }
                checked += 1
                if checked > maxEntries {
                    // Fail safe on oversized trees by treating them as recently modified.
                    return 0
                }
                let child = "\(current.path)/\(name)"
                var cst = stat()
                guard lstat(child, &cst) == 0 else { return nil }
                let cmode = cst.st_mode & S_IFMT
                if cmode == S_IFLNK { continue }
                let mtime = TimeInterval(cst.st_mtimespec.tv_sec)
                if cmode == S_IFDIR {
                    if filePredicate == nil && mtime > newestTime {
                        newestTime = mtime
                    }
                    if !skipDirNames.contains(name) {
                        if current.depth < maxDepth {
                            stack.append((child, current.depth + 1))
                        } else if failSafeOnMaxDepth {
                            return 0
                        }
                    }
                } else if filePredicate == nil || filePredicate?(name) == true {
                    matchedAny = true
                    if mtime > newestTime {
                        newestTime = mtime
                    }
                }
            }
        }

        if !matchedAny || newestTime <= 0 {
            return Int(max(0, now.timeIntervalSince1970 - TimeInterval(rootSt.st_mtimespec.tv_sec)) / daySeconds)
        }
        return Int(max(0, now.timeIntervalSince1970 - newestTime) / daySeconds)
    }

    private static func isDirectoryStale(atPath path: String, olderThanSeconds: TimeInterval, now: Date) -> Bool {
        let limit = now.addingTimeInterval(-olderThanSeconds)
        guard let newest = DataAge.newestChange(atPath: path, stopAfter: limit, countsFolders: true) else { return false }
        return newest <= limit
    }

    private static func readableSubdirs(of dirPath: String) -> [String]? {
        guard let dir = opendir(dirPath) else { return nil }
        defer { closedir(dir) }
        var out: [String] = []
        while let entryPtr = readdir(dir) {
            let name = withUnsafePointer(to: &entryPtr.pointee.d_name) { ptr -> String in
                ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) {
                    String(cString: $0)
                }
            }
            if name == "." || name == ".." { continue }
            let dtype = entryPtr.pointee.d_type
            if dtype == DT_LNK { continue }
            let full = "\(dirPath)/\(name)"
            if dtype == DT_DIR {
                out.append(full)
            } else if dtype == DT_UNKNOWN {
                var st = stat()
                if lstat(full, &st) == 0 && (st.st_mode & S_IFMT) == S_IFDIR {
                    out.append(full)
                }
            }
        }
        return out
    }

    private static func collectMatchingFiles(
        under dir: String,
        maxDepth: Int,
        matching predicate: (String) -> Bool,
        into output: inout [String]
    ) {
        var stack: [(path: String, depth: Int)] = [(dir, 0)]
        while let current = stack.popLast() {
            guard isDirectoryNoFollow(current.path),
                  let entries = try? FileManager.default.contentsOfDirectory(atPath: current.path) else {
                continue
            }
            for entry in entries where !entry.hasPrefix(".") {
                let full = "\(current.path)/\(entry)"
                var st = stat()
                guard lstat(full, &st) == 0 else { continue }
                let mode = st.st_mode & S_IFMT
                if mode == S_IFLNK || (st.st_flags & sfDataless) != 0 { continue }
                if mode == S_IFREG && predicate(entry) {
                    output.append(full)
                } else if mode == S_IFDIR && current.depth < maxDepth {
                    stack.append((full, current.depth + 1))
                }
            }
        }
    }

    private static func isReverseDNSIdentifier(_ name: String) -> Bool {
        let parts = name.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 3, let first = parts.first, first.count >= 2 else { return false }
        guard first.unicodeScalars.allSatisfy({
            ($0.value >= 65 && $0.value <= 90) || ($0.value >= 97 && $0.value <= 122)
        }) else {
            return false
        }
        for part in parts {
            guard !part.isEmpty else { return false }
            for scalar in part.unicodeScalars {
                let ok = (scalar.value >= 48 && scalar.value <= 57)   // 0-9
                    || (scalar.value >= 65 && scalar.value <= 90)     // A-Z
                    || (scalar.value >= 97 && scalar.value <= 122)    // a-z
                    || scalar.value == 45                             // -
                    || scalar.value == 95                             // _
                if !ok { return false }
            }
        }
        return true
    }
}
