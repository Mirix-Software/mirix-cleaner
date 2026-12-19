import Foundation
import AppKit
import Darwin
import os

final class CleanService: @unchecked Sendable {
    private static let sfDataless: UInt32 = 0x40000000
    private static let daySeconds: TimeInterval = 86_400
    private static let maxOrphanLeftovers = 100
    private static let maxSizingConcurrency = max(4, min(8, ProcessInfo.processInfo.activeProcessorCount))

    private let fm = FileManager.default
    private var home: String {
        Self.normalizePath(fm.homeDirectoryForCurrentUser.path)
    }

    // MARK: - Public API

    /// Pure native parallel scanner covering all 9 macOS cleanup categories using `FastDiskScanner`.
    func scanAllCategories(
        onProgress: @escaping @Sendable (String, Int64, Int) -> Void
    ) async -> [CleanCategory] {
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

        // Phase 1: Scan specialized categories in parallel so ownership claims prevent double-counting.
        enum Phase1Result: Sendable {
            case trash(CleanCategory?)
            case firmware(CleanCategory?)
            case installers(CleanCategory?)
            case browsers(category: CleanCategory?, claimedPrefixes: Set<String>)
            case devTools(category: CleanCategory?, claimedPrefixes: Set<String>)
            case appCaches(category: CleanCategory?, claimedPrefixes: Set<String>)
            case systemCaches(CleanCategory?)
        }

        var collectedCategories: [CleanCategory] = []
        var claimedPrefixes = Set<String>()

        await withTaskGroup(of: Phase1Result.self) { group in
            group.addTask(priority: .userInitiated) {
                let items = await Self.scanTrash(home: homePath, guardEngine: guardEngine, snapshot: snapshot)
                let cat = items.isEmpty ? nil : CleanCategory(
                    id: "trash",
                    title: "Trash",
                    subtitle: "Items currently waiting in ~/.Trash",
                    safetyNote: "Permanently emptied when cleaned",
                    iconName: "trash",
                    items: items
                )
                reportCategory("Trash", items)
                return .trash(cat)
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
                let result = await Self.scanBrowsers(home: homePath, guardEngine: guardEngine, snapshot: snapshot)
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
                let result = await Self.scanDeveloperTools(home: homePath, guardEngine: guardEngine, snapshot: snapshot)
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
                let result = await Self.scanAppAndSandboxCaches(home: homePath, guardEngine: guardEngine, snapshot: snapshot)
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

            for await outcome in group {
                switch outcome {
                case .trash(let c), .firmware(let c), .installers(let c), .systemCaches(let c):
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

        // Phase 2: App Leftovers (uninstalled reverse-DNS >= 30d) + remaining User Caches & Essentials.
        let phase2 = await Self.scanUserEssentialsAndLeftovers(
            home: homePath,
            guardEngine: guardEngine,
            snapshot: snapshot,
            claimedPrefixes: claimedPrefixes,
            claimedExactPaths: claimedExactPaths
        )

        if !phase2.leftovers.isEmpty {
            let cat = CleanCategory(
                id: "app_leftovers",
                title: "App Leftovers & Orphaned Caches",
                subtitle: "Inactive reverse-DNS cache, log and saved-state folders from uninstalled apps (30+ days)",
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
        let deduplicated = Self.deduplicateCategories(collectedCategories)
        let sorted = deduplicated.sorted { $0.totalBytes > $1.totalBytes }
        let totalBytes = sorted.reduce(0) { $0 + $1.totalBytes }
        let totalCount = sorted.reduce(0) { $0 + $1.items.count }
        onProgress("Scan complete", totalBytes, totalCount)
        return sorted
    }

    /// Executes cleanup honoring `moveToTrash`, re-verifying all 5 `SafeDeleteGuard` layers immediately
    /// before removal and batching all root-owned paths into a single `osascript` administrator prompt.
    func executeClean(
        categories: [CleanCategory],
        moveToTrash: Bool,
        onProgress: @escaping @Sendable (String, Double) -> Void,
        passwordProvider: (@Sendable (Int) async -> String?)? = nil
    ) async -> (freedBytes: Int64, removedCount: Int) {
        _ = passwordProvider

        let homePath = self.home
        let snapshot = await RunningAppSnapshot.capture()
        let guardEngine = SafeDeleteGuard(home: homePath)

        var userItems: [(item: CleanItem, isTrash: Bool, isInstaller: Bool, isICloudInstaller: Bool)] = []
        var adminItems: [CleanItem] = []
        var toolItems: [CleanItem] = []
        var seenPaths = Set<String>()

        for category in categories {
            let isTrashCategory = category.id == "trash"
            let isInstallerCategory = category.id == "installers"
            for item in category.items where item.isSelected {
                switch item.action {
                case .removePath:
                    let norm = Self.normalizePath(item.path)
                    guard seenPaths.insert(norm).inserted else { continue }
                    let isICloudInstaller = isInstallerCategory && Self.isICloudDownloadsPath(norm, home: homePath)
                    let isTrash = isTrashCategory || Self.isInsideTrash(norm, home: homePath)

                    guard Self.lstatExists(norm) else { continue }
                    guard guardEngine.allowsPath(
                        norm,
                        snapshot: snapshot,
                        allowExplicitAICleanupSubpaths: false,
                        allowLocalICloudInstaller: isICloudInstaller,
                        checkRunningOwner: !isTrash && !isInstallerCategory,
                        checkLiveFiles: !isTrash && !isInstallerCategory
                    ) else {
                        continue
                    }

                    if item.requiresAdmin || Self.needsAdminPrivilege(path: norm) {
                        adminItems.append(item)
                    } else {
                        userItems.append((item, isTrash, isInstallerCategory, isICloudInstaller))
                    }

                case .simctlDeleteUnavailable, .brewCleanup, .dockerPrune, .goCleanCache, .goCleanModCache, .tmutilDelete:
                    toolItems.append(item)
                }
            }
        }

        let totalWork = max(userItems.count + (adminItems.isEmpty ? 0 : 1) + toolItems.count, 1)
        var completedWork = 0
        var totalFreed: Int64 = 0
        var totalRemoved = 0

        // 1. User-writable path removals off the main actor.
        if !userItems.isEmpty {
            let userResult = await Task.detached(priority: .userInitiated) {
                var freed: Int64 = 0
                var removed = 0
                for (index, entry) in userItems.enumerated() {
                    let item = entry.item
                    let norm = Self.normalizePath(item.path)
                    let progress = Double(index) / Double(totalWork)
                    onProgress(item.name, progress)

                    guard Self.lstatExists(norm) else { continue }
                    guard guardEngine.allowsPath(
                        norm,
                        snapshot: snapshot,
                        allowExplicitAICleanupSubpaths: false,
                        allowLocalICloudInstaller: entry.isICloudInstaller,
                        checkRunningOwner: !entry.isTrash && !entry.isInstaller,
                        checkLiveFiles: !entry.isTrash && !entry.isInstaller
                    ) else {
                        continue
                    }

                    let shouldTrash = entry.isInstaller ? true : (moveToTrash && !entry.isTrash)
                    _ = ShellRunner.removeItem(atPath: norm, moveToTrash: shouldTrash)
                    if !Self.lstatExists(norm) {
                        freed += item.sizeBytes
                        removed += 1
                    }
                }
                return (freed, removed)
            }.value

            totalFreed += userResult.0
            totalRemoved += userResult.1
            completedWork += userItems.count
        }

        // 2. Single batched administrator elevation prompt for all selected system paths.
        if !adminItems.isEmpty {
            onProgress("Cleaning system caches & logs...", Double(completedWork) / Double(totalWork))
            let validatedAdminItems = adminItems.filter { item in
                let norm = Self.normalizePath(item.path)
                guard Self.lstatExists(norm) else { return false }
                return guardEngine.allowsPath(
                    norm,
                    snapshot: snapshot,
                    allowExplicitAICleanupSubpaths: false,
                    allowLocalICloudInstaller: false,
                    checkRunningOwner: true,
                    checkLiveFiles: true
                ) && Self.isSafeAdminPath(norm, home: homePath)
            }

            if !validatedAdminItems.isEmpty {
                let adminResult = await Self.removeAdminItemsBatched(validatedAdminItems, home: homePath)
                totalFreed += adminResult.freedBytes
                totalRemoved += adminResult.removedCount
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

        onProgress("Cleanup complete", 1.0)
        return (totalFreed, totalRemoved)
    }

    /// Removes explicit caller-selected paths (used by AI Cleanup & Care) with symlink, dataless,
    /// credential, EDR, PACE, safety-whitelist, and active-file protections enforced before deletion.
    func cleanPaths(
        _ items: [(name: String, path: String, sizeBytes: Int64)],
        moveToTrash: Bool,
        onProgress: @escaping @Sendable (String, Double) -> Void
    ) async -> (freedBytes: Int64, removedCount: Int) {
        let homePath = self.home
        let snapshot = await RunningAppSnapshot.capture()
        let guardEngine = SafeDeleteGuard(home: homePath)

        return await Task.detached(priority: .userInitiated) {
            var freed: Int64 = 0
            var removed = 0
            let total = max(items.count, 1)

            for (idx, item) in items.enumerated() {
                onProgress(item.name, Double(idx) / Double(total))
                let norm = Self.normalizePath(item.path)
                guard Self.lstatExists(norm) else { continue }
                let isTrashItem = Self.isInsideTrash(norm, home: homePath)

                guard guardEngine.allowsPath(
                    norm,
                    snapshot: snapshot,
                    allowExplicitAICleanupSubpaths: true,
                    allowLocalICloudInstaller: false,
                    checkRunningOwner: true,
                    checkLiveFiles: !isTrashItem
                ) else {
                    continue
                }

                _ = ShellRunner.removeItem(atPath: norm, moveToTrash: moveToTrash && !isTrashItem)
                if !Self.lstatExists(norm) {
                    freed += item.sizeBytes
                    removed += 1
                }
            }
            return (freed, removed)
        }.value
    }

    func scanAICleanup(olderThanDays: Int) async -> (toolCount: Int, groups: [AICleanupGroup]) {
        let homePath = self.home
        let snapshot = await RunningAppSnapshot.capture()
        let guardEngine = SafeDeleteGuard(home: homePath)

        return await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            var detectedTools = Set<String>()
            var cacheEntries: [AICleanupEntry] = []
            var oldSessionEntries: [AICleanupEntry] = []
            var worktreeEntries: [AICleanupEntry] = []
            var unusedToolGroups: [AICleanupGroup] = []

            let now = Date()

            let aiCacheTargets: [(tool: String, label: String, path: String, isSelected: Bool)] = [
                ("Claude", "Claude Desktop Cache", "\(homePath)/Library/Application Support/Claude/Cache", true),
                ("Claude", "Claude Code Cache", "\(homePath)/Library/Application Support/Claude/Code Cache", true),
                ("Claude", "Claude GPU Cache", "\(homePath)/Library/Application Support/Claude/GPUCache", true),
                ("Claude Code", "Claude CLI Debug Logs", "\(homePath)/.claude/debug", true),
                ("Cursor", "Cursor Cache", "\(homePath)/Library/Application Support/Cursor/Cache", true),
                ("Cursor", "Cursor Cached Data", "\(homePath)/Library/Application Support/Cursor/CachedData", true),
                ("Cursor", "Cursor Code Cache", "\(homePath)/Library/Application Support/Cursor/Code Cache", true),
                ("Cursor", "Cursor GPU Cache", "\(homePath)/Library/Application Support/Cursor/GPUCache", true),
                ("Cursor", "Cursor Logs", "\(homePath)/Library/Application Support/Cursor/logs", true),
                ("Antigravity", "Antigravity Cache", "\(homePath)/Library/Application Support/Antigravity/Cache", true),
                ("Antigravity", "Antigravity Code Cache", "\(homePath)/Library/Application Support/Antigravity/Code Cache", true),
                ("Codex", "Codex Logs & Temp", "\(homePath)/.codex/log", true),
                ("Codex", "Codex Cache", "\(homePath)/.codex/cache", true),
                ("Gemini CLI", "Gemini CLI Temp", "\(homePath)/.gemini/tmp", true),
                ("HuggingFace", "HuggingFace Hub Cache", "\(homePath)/.cache/huggingface", false),
                ("Ollama", "Ollama Temp Blobs", "\(homePath)/.ollama/tmp", true),
                ("Windsurf", "Windsurf Cache", "\(homePath)/Library/Application Support/Windsurf/Cache", true),
                ("Zed", "Zed AI & Build Cache", "\(homePath)/Library/Caches/dev.zed.Zed", true),
                ("Xcode / Clang", "Clang Module Cache", "\(homePath)/Library/Developer/Xcode/DerivedData/ModuleCache.noindex", true)
            ]

            for target in aiCacheTargets where Self.lstatExists(target.path) && !Self.isSymlink(target.path) {
                detectedTools.insert(target.tool)
                let norm = Self.normalizePath(target.path)
                guard guardEngine.allowsPath(
                    norm,
                    snapshot: snapshot,
                    allowExplicitAICleanupSubpaths: true,
                    allowLocalICloudInstaller: false,
                    checkRunningOwner: true
                ) else { continue }
                let size = FastDiskScanner.directorySizeSingleThread(atPath: norm)
                if size > 100_000 {
                    cacheEntries.append(AICleanupEntry(
                        name: target.label,
                        path: norm,
                        sizeBytes: size,
                        ageDays: Self.ageInDays(of: norm, now: now),
                        isSelected: target.isSelected
                    ))
                }
            }

            let aiToolRoots: [(name: String, path: String, protectedRoot: Bool)] = [
                ("Claude Code", "\(homePath)/.claude", true),
                ("Codex", "\(homePath)/.codex", true),
                ("Cursor", "\(homePath)/.cursor", true),
                ("Gemini CLI", "\(homePath)/.gemini", true),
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
                let days = Self.ageInDays(of: norm, now: now)
                if days >= 45 {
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
            }

            let sessionRoots = [
                ("Codex", "\(homePath)/.codex/sessions")
            ]
            for (toolName, rootPath) in sessionRoots {
                guard !Self.isSymlink(rootPath),
                      let children = try? fm.contentsOfDirectory(atPath: rootPath) else { continue }
                detectedTools.insert(toolName)
                for child in children {
                    let full = Self.normalizePath("\(rootPath)/\(child)")
                    guard !Self.isSymlink(full),
                          guardEngine.allowsPath(
                              full,
                              snapshot: snapshot,
                              allowExplicitAICleanupSubpaths: true,
                              allowLocalICloudInstaller: false,
                              checkRunningOwner: true
                          ) else { continue }
                    let days = Self.ageInDays(of: full, now: now)
                    let size = FastDiskScanner.directorySizeSingleThread(atPath: full)
                    guard size > 20_000 else { continue }

                    if days >= olderThanDays {
                        oldSessionEntries.append(AICleanupEntry(name: "\(toolName) · \(child)", path: full, sizeBytes: size, ageDays: days, isSelected: false))
                    }
                }
            }

            let worktreeRoots = [
                "\(homePath)/.codex/worktrees",
                "\(homePath)/.claude/worktrees"
            ]
            for wRoot in worktreeRoots {
                guard !Self.isSymlink(wRoot),
                      let dirs = try? fm.contentsOfDirectory(atPath: wRoot) else { continue }
                for d in dirs {
                    let full = Self.normalizePath("\(wRoot)/\(d)")
                    guard !Self.isSymlink(full),
                          guardEngine.allowsPath(
                              full,
                              snapshot: snapshot,
                              allowExplicitAICleanupSubpaths: true,
                              allowLocalICloudInstaller: false,
                              checkRunningOwner: true
                          ) else { continue }
                    let days = Self.ageInDays(of: full, now: now)
                    let size = FastDiskScanner.directorySizeSingleThread(atPath: full)
                    if size > 100_000 && days >= 7 {
                        worktreeEntries.append(AICleanupEntry(name: d, path: full, sizeBytes: size, ageDays: days, isSelected: false))
                    }
                }
            }

            var groups: [AICleanupGroup] = []

            if !cacheEntries.isEmpty {
                let toolNames = Array(Set(cacheEntries.map { $0.name.components(separatedBy: " ").first ?? $0.name })).sorted().prefix(4).joined(separator: ", ")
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
                    ? "No sessions unopened for over \(olderThanDays) days"
                    : "\(oldSessionEntries.count) sessions not opened for over \(olderThanDays) days",
                supportsAgeFilter: true,
                entries: oldSessionEntries.sorted { $0.sizeBytes > $1.sizeBytes }
            ))

            if !worktreeEntries.isEmpty {
                groups.append(AICleanupGroup(
                    id: "ai_worktrees",
                    section: .sessions,
                    title: "Completed worktrees",
                    subtitle: "\(worktreeEntries.count) stale agent worktree folders",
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
            let lowerHome = home.lowercased()
            self.lowerHome = lowerHome
            self.mobileDocumentsRoot = "\(home)/Library/Mobile Documents"
            self.lowerMobileDocumentsRoot = "\(lowerHome)/library/mobile documents"
            self.lowerICloudDownloadsRoot = "\(lowerHome)/library/mobile documents/com~apple~clouddocs/downloads"

            // Layer 2: default whitelist entries (case-folded for APFS matching).
            self.defaultWhitelistPatterns = [
                "\(home)/Library/Caches/ms-playwright",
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
                "\(lowerHome)/.gemini/antigravity",
                "\(lowerHome)/.claude/file-history",
                "\(lowerHome)/.claude/projects",
                "\(lowerHome)/.claude/history.jsonl",
                "\(lowerHome)/.codex/auth.json",
                "\(lowerHome)/.t3"
            ]

            self.explicitAICacheSubpaths = [
                "\(lowerHome)/.gemini/tmp",
                "\(lowerHome)/.claude/debug",
                "\(lowerHome)/.claude/shell-snapshots",
                "\(lowerHome)/.claude/todos",
                "\(lowerHome)/.claude/session-env",
                "\(lowerHome)/.codex/log",
                "\(lowerHome)/.codex/cache",
                "\(lowerHome)/.codex/tmp",
                "\(lowerHome)/library/logs/com.openai.codex"
            ]

            self.explicitAISessionWorktreeRoots = [
                "\(lowerHome)/.codex/sessions",
                "\(lowerHome)/.codex/worktrees",
                "\(lowerHome)/.claude/worktrees"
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

        func allowsPath(
            _ rawPath: String,
            snapshot: RunningAppSnapshot,
            allowExplicitAICleanupSubpaths: Bool = false,
            allowLocalICloudInstaller: Bool = false,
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

            // Layer 2: default whitelist patterns + optional user patterns (case-folded).
            if !isPermittedICloudInstaller {
                if Self.matchesAnyPattern(lowerPath: lowerPath, lowerPatterns: defaultWhitelistPatterns) {
                    return false
                }
            }
            if Self.matchesAnyPattern(lowerPath: lowerPath, lowerPatterns: userWhitelistPatterns) {
                return false
            }

            // Layer 3: non-overridable safety whitelist patterns (ALWAYS blocked, case-folded).
            if Self.matchesAnyPattern(lowerPath: lowerPath, lowerPatterns: nonOverridablePatterns) {
                return false
            }

            // Layer 4: Hard protections (case-folded for APFS).
            for root in hardProtectedUserCacheRoots {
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
                // Unconditionally block non-rebuildable AI state/history/auth roots.
                for root in unconditionallyBlockedAIRoots {
                    if lowerPath == root || lowerPath.hasPrefix(root + "/") || root.hasPrefix(lowerPath + "/") {
                        return false
                    }
                }
                // Unconditionally block ~/.codex/state_*.sqlite (and WAL/SHM/journal sidecars).
                if lowerPath.hasPrefix("\(lowerHome)/.codex/") && fnmatch("state_*.sqlite*", lowerName, FNM_CASEFOLD) == 0 {
                    return false
                }

                // Inside aiAgentUserDataRoots, permit only strict safe cache subpaths or scoped session/worktree descendants.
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
                    if !isAllowedCache && !isAllowedSessionOrWorktree {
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
                if lowerName.hasPrefix(prefix) || lowerComponents.contains(where: { $0.hasPrefix(prefix) }) {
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
                if audioComponents.contains(where: { $0.hasPrefix(token) || $0.contains(".\(token)") }) {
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
                if lowerName.hasPrefix(prefix) || lowerComponents.contains(where: { $0.hasPrefix(prefix) }) {
                    return false
                }
            }

            // Password managers.
            for token in Self.passwordManagerTokens {
                if lowerName.contains(token) || lowerComponents.contains(where: { $0.contains(token) }) {
                    return false
                }
            }

            // Layer 4/5 filesystem checks: live UNIX sockets, active SQLite sidecars, compiled model caches.
            if checkLiveFiles {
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
                if CleanService.isPathOwnerRunning(path: path, home: home, snapshot: snapshot) {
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

    private static func scanTrash(
        home: String,
        guardEngine: SafeDeleteGuard,
        snapshot: RunningAppSnapshot
    ) async -> [CleanItem] {
        let dir = "\(home)/.Trash"
        guard !isSymlink(dir),
              let entries = try? FileManager.default.contentsOfDirectory(atPath: dir) else {
            return []
        }

        var candidates: [String] = []
        for entry in entries where entry != ".DS_Store" && entry != ".localized" {
            let full = "\(dir)/\(entry)"
            guard guardEngine.allowsPath(
                full,
                snapshot: snapshot,
                checkRunningOwner: false,
                checkLiveFiles: false
            ) else { continue }
            candidates.append(full)
        }

        let sizes = await parallelSizes(paths: candidates)
        var items: [CleanItem] = []
        for (path, size) in zip(candidates, sizes) where size > 0 {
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

    // MARK: - Category 2: Browser Caches (15 Browsers + Incomplete Downloads)

    private struct BrowserSpec {
        let name: String
        let bundleIDs: [String]
        let processNames: [String]
        let cacheRoots: [String]
        let supportRoots: [String]
        let isFirefoxFamily: Bool
        let claimCacheParents: [String]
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
                cacheRoots: ["\(caches)/com.apple.Safari"],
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
                cacheRoots: ["\(caches)/com.vivaldi.Vivaldi"],
                supportRoots: ["\(support)/Vivaldi"],
                isFirefoxFamily: false,
                claimCacheParents: ["\(caches)/com.vivaldi.Vivaldi"]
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

    private static func isPathOwnerRunning(path: String, home: String, snapshot: RunningAppSnapshot) -> Bool {
        let lowerPath = path.lowercased()
        let lowerHome = home.lowercased()

        // 1. Browser specs (bundleID, process name, Chromium SingletonLock / Firefox parentlock).
        for spec in browserSpecs(home: home) {
            let matchesBrowser = (spec.cacheRoots + spec.supportRoots).contains { root in
                let lowerRoot = root.lowercased()
                return lowerPath == lowerRoot || lowerPath.hasPrefix(lowerRoot + "/")
            }
            if matchesBrowser {
                if snapshot.isAnyRunning(bundleIDs: spec.bundleIDs, names: spec.processNames) {
                    return true
                }
                if spec.supportRoots.contains(where: { spec.isFirefoxFamily ? hasFirefoxParentLock(in: $0) : hasLiveChromiumSingletonLock(at: $0) }) {
                    return true
                }
                return false
            }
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
        if lowerPath.hasPrefix("\(lowerHome)/.gemini/") {
            return snapshot.isAnyRunning(names: ["gemini"])
        }
        if lowerPath.hasPrefix("\(lowerHome)/.claude/") {
            return snapshot.isAnyRunning(bundleIDs: ["com.anthropic.claudefordesktop"], names: ["claude"])
        }
        if lowerPath.hasPrefix("\(lowerHome)/.codex/") || lowerPath.hasPrefix("\(lowerHome)/library/logs/com.openai.codex") {
            return snapshot.isAnyRunning(bundleIDs: ["com.openai.codex"], names: ["codex"])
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
        if lowerPath.hasPrefix("\(lowerHome)/library/developer/xcode/deriveddata")
            || lowerPath.hasPrefix("\(lowerHome)/library/caches/com.apple.dt.xcode")
            || lowerPath.hasPrefix("\(lowerHome)/library/developer/coresimulator/caches") {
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

        return snapshot.isOwnerLikelyRunning(forIdentifier: (lowerPath as NSString).lastPathComponent)
    }

    private static func scanBrowsers(
        home: String,
        guardEngine: SafeDeleteGuard,
        snapshot: RunningAppSnapshot
    ) async -> (items: [CleanItem], claimedPrefixes: Set<String>) {
        let fm = FileManager.default
        let specs = browserSpecs(home: home)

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

        var claimed = Set<String>()
        var pending: [(name: String, path: String, detail: String)] = []

        for spec in specs {
            for p in spec.claimCacheParents {
                claimed.insert(normalizePath(p))
            }
            for sRoot in spec.supportRoots {
                claimed.insert(normalizePath(sRoot))
            }

            let isRunning = snapshot.isAnyRunning(bundleIDs: spec.bundleIDs, names: spec.processNames)
            let hasLiveLock = spec.supportRoots.contains { root in
                spec.isFirefoxFamily ? hasFirefoxParentLock(in: root) : hasLiveChromiumSingletonLock(at: root)
            }
            if isRunning || hasLiveLock {
                continue
            }

            // 1. Direct browser cache roots in ~/Library/Caches/...
            for cRoot in spec.cacheRoots where lstatExists(cRoot) && !isSymlink(cRoot) {
                if let children = try? fm.contentsOfDirectory(atPath: cRoot), !children.isEmpty {
                    for child in children where !child.hasPrefix(".") {
                        let full = "\(cRoot)/\(child)"
                        guard guardEngine.allowsPath(full, snapshot: snapshot, checkRunningOwner: false) else {
                            continue
                        }
                        pending.append(("\(spec.name) · \(child)", full, ShellRunner.displayPath(full)))
                    }
                }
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
                        pending.append(("\(spec.name) Profile Cache", cache2, ShellRunner.displayPath(cache2)))
                    }
                } else {
                    // Top-level Chromium shader/crash leaves
                    for leaf in chromiumLeafNames {
                        let full = "\(sRoot)/\(leaf)"
                        if lstatExists(full),
                           guardEngine.allowsPath(full, snapshot: snapshot, checkRunningOwner: false) {
                            pending.append(("\(spec.name) \(leaf)", full, ShellRunner.displayPath(full)))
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
                                pending.append(("\(spec.name) (\(entry)) \(leaf)", full, ShellRunner.displayPath(full)))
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
                                pending.append(("\(spec.name) SW Cache", cachePath, ShellRunner.displayPath(cachePath)))
                            }
                        }
                    }
                }
            }
        }

        // 3. Incomplete downloads older than 24 hours in ~/Downloads.
        let downloadsDir = "\(home)/Downloads"
        let incompleteExts: Set<String> = ["download", "crdownload", "part"]
        let now = Date()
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

        // 5. App sandbox container caches: ~/Library/Containers/*/Data/Library/Caches/* (>= 1 MB).
        let containersDir = "\(home)/Library/Containers"
        var sandboxPending: [(name: String, path: String, detail: String)] = []
        if !isSymlink(containersDir), let containers = try? fm.contentsOfDirectory(atPath: containersDir) {
            for container in containers where !container.hasPrefix(".") {
                let lower = container.lowercased()
                if lower == "com.apple.mail" || lower == "com.apple.finder" || lower == "com.apple.safari" || lower == "com.apple.notes" {
                    continue
                }
                if snapshot.isOwnerLikelyRunning(forIdentifier: container) {
                    continue
                }
                let containerCaches = "\(containersDir)/\(container)/Data/Library/Caches"
                guard isDirectoryNoFollow(containerCaches),
                      let entries = try? fm.contentsOfDirectory(atPath: containerCaches) else { continue }
                for entry in entries where !entry.hasPrefix(".") {
                    let full = "\(containerCaches)/\(entry)"
                    guard guardEngine.allowsPath(full, snapshot: snapshot, checkRunningOwner: false) else { continue }
                    sandboxPending.append(("\(container) · \(entry)", full, ShellRunner.displayPath(full)))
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
        return (items.sorted { $0.sizeBytes > $1.sizeBytes }, claimed)
    }

    // MARK: - Category 4: Developer Tools & Package Caches

    private static func scanDeveloperTools(
        home: String,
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
            "\(home)/Library/Logs/CoreSimulator"
        ]
        for p in alwaysClaimed {
            claimed.insert(normalizePath(p))
        }

        let xcodeBusy = snapshot.isAnyRunning(bundleIDs: ["com.apple.dt.Xcode"], names: ["Xcode", "xcodebuild", "Simulator"])
        let goBusy = snapshot.isAnyRunning(names: ["go", "gopls"])
        let cargoBusy = snapshot.isAnyRunning(names: ["cargo", "rustup"])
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
        guardEngine: SafeDeleteGuard,
        snapshot: RunningAppSnapshot,
        claimedPrefixes: Set<String>,
        claimedExactPaths: Set<String>
    ) async -> (userEssentials: [CleanItem], leftovers: [CleanItem]) {
        let fm = FileManager.default
        let now = Date()
        let installed = collectInstalledIdentifiers(home: home, snapshot: snapshot)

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

        var userPending: [(name: String, path: String, detail: String)] = []
        var leftoverPending: [(name: String, path: String, detail: String)] = []

        // 1. ~/Library/Caches/*
        let userCaches = "\(home)/Library/Caches"
        if !isSymlink(userCaches), let entries = try? fm.contentsOfDirectory(atPath: userCaches) {
            for entry in entries where !entry.hasPrefix(".") {
                let full = "\(userCaches)/\(entry)"
                guard !isClaimed(full),
                      guardEngine.allowsPath(full, snapshot: snapshot, checkRunningOwner: true) else {
                    continue
                }
                if isReverseDNSIdentifier(entry),
                   !entry.hasPrefix("com.apple."),
                   !installed.matches(identifier: entry),
                   isDirectoryNoFollow(full),
                   isDirectoryStale(atPath: full, olderThanSeconds: 30 * daySeconds, now: now) {
                    leftoverPending.append((entry, full, ShellRunner.displayPath(full)))
                } else {
                    userPending.append((entry, full, ShellRunner.displayPath(full)))
                }
            }
        }

        // 2. ~/Library/Logs/*
        let userLogs = "\(home)/Library/Logs"
        if !isSymlink(userLogs), let entries = try? fm.contentsOfDirectory(atPath: userLogs) {
            for entry in entries where !entry.hasPrefix(".") {
                let full = "\(userLogs)/\(entry)"
                guard !isClaimed(full),
                      guardEngine.allowsPath(full, snapshot: snapshot, checkRunningOwner: true) else {
                    continue
                }
                if isReverseDNSIdentifier(entry),
                   !entry.hasPrefix("com.apple."),
                   !installed.matches(identifier: entry),
                   isDirectoryNoFollow(full),
                   isDirectoryStale(atPath: full, olderThanSeconds: 30 * daySeconds, now: now) {
                    leftoverPending.append(("\(entry) Logs", full, ShellRunner.displayPath(full)))
                } else {
                    userPending.append(("\(entry) Logs", full, ShellRunner.displayPath(full)))
                }
            }
        }

        // 3. ~/Library/Application Support/CrashReporter/* (> 30d)
        let crashReporter = "\(home)/Library/Application Support/CrashReporter"
        if isDirectoryNoFollow(crashReporter), let entries = try? fm.contentsOfDirectory(atPath: crashReporter) {
            for entry in entries where !entry.hasPrefix(".") {
                let full = "\(crashReporter)/\(entry)"
                guard !isClaimed(full),
                      ageSeconds(of: full, now: now) >= 30 * daySeconds,
                      guardEngine.allowsPath(full, snapshot: snapshot, checkRunningOwner: true) else {
                    continue
                }
                userPending.append(("Crash Report · \(entry)", full, ShellRunner.displayPath(full)))
            }
        }

        // 4. ~/Library/Saved Application State/* (> 30d)
        let savedState = "\(home)/Library/Saved Application State"
        if isDirectoryNoFollow(savedState), let entries = try? fm.contentsOfDirectory(atPath: savedState) {
            for entry in entries where !entry.hasPrefix(".") {
                let full = "\(savedState)/\(entry)"
                let rawID = entry.hasSuffix(".savedState") ? String(entry.dropLast(".savedState".count)) : entry
                guard !isClaimed(full),
                      ageSeconds(of: full, now: now) >= 30 * daySeconds,
                      guardEngine.allowsPath(full, snapshot: snapshot, checkRunningOwner: false),
                      !snapshot.isOwnerLikelyRunning(forIdentifier: rawID) else {
                    continue
                }
                if isReverseDNSIdentifier(rawID),
                   !rawID.hasPrefix("com.apple."),
                   !installed.matches(identifier: rawID) {
                    leftoverPending.append(("Saved State · \(rawID)", full, ShellRunner.displayPath(full)))
                } else {
                    userPending.append(("Saved State · \(rawID)", full, ShellRunner.displayPath(full)))
                }
            }
        }

        // 5. Mail Downloads untouched depth-2 attachment files (birthtime check, > 30d & > 5 MB when Mail is closed).
        let mailRunning = snapshot.isAnyRunning(bundleIDs: ["com.apple.mail"], names: ["Mail"])
        if !mailRunning {
            let cutoff = now.timeIntervalSince1970 - 30 * daySeconds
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
        let uniqueLeftovers = deduplicatePending(leftoverPending)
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
                requiresAdmin: false,
                action: .removePath,
                isSelected: false
            ))
        }

        leftoverItems.sort { $0.sizeBytes > $1.sizeBytes }
        if leftoverItems.count > maxOrphanLeftovers {
            leftoverItems = Array(leftoverItems.prefix(maxOrphanLeftovers))
        }

        return (userItems.sorted { $0.sizeBytes > $1.sizeBytes }, leftoverItems)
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
        var candidates: [(path: String, isICloud: Bool)] = []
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
                detail: ShellRunner.displayPath(entry.path),
                requiresAdmin: needsAdminPrivilege(path: entry.path),
                action: .removePath,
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
        into output: inout [(path: String, isICloud: Bool)]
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
                    output.append((norm, isICloud))
                }
                continue
            }
            if mode == S_IFREG && ext == "zip" {
                if isInstallerZip(atPath: norm), seen.insert(norm).inserted {
                    output.append((norm, isICloud))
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
    /// Reads the last <= 65,557 bytes for EOCD `0x06054b50` and checks up to 50 `0x02014b50` entries
    /// matching `\.(app|pkg|dmg|xip)(/|$)` case-insensitively while skipping `__MACOSX/` stubs.
    private static func isInstallerZip(atPath path: String) -> Bool {
        // Pre-check with lstat before open() so dataless iCloud stubs never hydrate.
        var lst = stat()
        guard lstat(path, &lst) == 0,
              (lst.st_mode & S_IFMT) == S_IFREG,
              (lst.st_flags & sfDataless) == 0,
              lst.st_size >= 22 else {
            return false
        }

        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return false }
        defer { close(fd) }

        var st = stat()
        guard fstat(fd, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFREG,
              (st.st_flags & sfDataless) == 0,
              st.st_size >= 22 else {
            return false
        }

        let fileSize = UInt64(st.st_size)
        let tailLen = Int(min(fileSize, 65_577))
        let tailOffset = off_t(fileSize - UInt64(tailLen))
        var tail = [UInt8](repeating: 0, count: tailLen)
        let tailRead = tail.withUnsafeMutableBytes { buf in
            pread(fd, buf.baseAddress, tailLen, tailOffset)
        }
        guard tailRead >= 22 else { return false }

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
        guard let eocd = eocdIndex else { return false }

        var totalEntries = UInt64(readUInt16LE(tail, at: eocd + 10))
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
                        totalEntries = readUInt64LE(z64, at: 32)
                        cdSize = readUInt64LE(z64, at: 40)
                        cdOffset = readUInt64LE(z64, at: 48)
                    }
                }
            }
        }

        guard cdSize >= 46, cdOffset < fileSize else { return false }
        let availableCD = fileSize - cdOffset
        let readLen = Int(min(min(cdSize, availableCD), 256 * 1024))
        guard readLen >= 46 else { return false }

        var cdBuf = [UInt8](repeating: 0, count: readLen)
        let cdRead = cdBuf.withUnsafeMutableBytes { buf in
            pread(fd, buf.baseAddress, readLen, off_t(cdOffset))
        }
        guard cdRead >= 46 else { return false }

        let maxEntries = Int(min(totalEntries == 0 ? 50 : totalEntries, 50))
        var cursor = 0
        for _ in 0..<maxEntries {
            guard cursor + 46 <= cdRead else { break }
            guard cdBuf[cursor] == 0x50 && cdBuf[cursor + 1] == 0x4B && cdBuf[cursor + 2] == 0x01 && cdBuf[cursor + 3] == 0x02 else {
                break
            }
            let nameLen = Int(readUInt16LE(cdBuf, at: cursor + 28))
            let extraLen = Int(readUInt16LE(cdBuf, at: cursor + 30))
            let commentLen = Int(readUInt16LE(cdBuf, at: cursor + 32))
            let nameStart = cursor + 46
            guard nameStart <= cdRead, nameLen <= cdRead - nameStart else { break }

            let nameSlice = cdBuf[nameStart..<(nameStart + nameLen)]
            let entryName = String(decoding: nameSlice, as: UTF8.self).lowercased()
            if !entryName.hasPrefix("__macosx/") && matchesInstallerArchiveEntry(entryName) {
                return true
            }

            let step = 46 + nameLen + extraLen + commentLen
            guard step <= cdRead - cursor else { break }
            cursor += step
        }
        return false
    }

    private static func matchesInstallerArchiveEntry(_ lowerEntry: String) -> Bool {
        let suffixes = [".app", ".pkg", ".dmg", ".xip"]
        for suffix in suffixes {
            if lowerEntry.hasSuffix(suffix) || lowerEntry.contains(suffix + "/") {
                return true
            }
        }
        return false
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

    // MARK: - Installed App & Caskroom Index (for App Leftovers)

    private struct InstalledIndex: Sendable {
        let bundleIDs: Set<String>
        let caskTokens: Set<String>

        func matches(identifier: String) -> Bool {
            let lower = identifier.lowercased()
            if bundleIDs.contains(lower) { return true }
            if bundleIDs.contains(where: { lower.hasPrefix($0 + ".") || $0.hasPrefix(lower + ".") }) {
                return true
            }
            let parts = lower.split(separator: ".")
            if let last = parts.last, last.count >= 3, caskTokens.contains(String(last)) {
                return true
            }
            return false
        }
    }

    private static func collectInstalledIdentifiers(home: String, snapshot: RunningAppSnapshot) -> InstalledIndex {
        let fm = FileManager.default
        var bundleIDs = snapshot.bundleIDs
        let appRoots = [
            "/Applications",
            "/System/Applications",
            "/System/Applications/Utilities",
            "\(home)/Applications"
        ]

        func scanAppDir(_ dir: String, depth: Int) {
            guard isDirectoryNoFollow(dir),
                  let entries = try? fm.contentsOfDirectory(atPath: dir) else { return }
            for entry in entries where !entry.hasPrefix(".") {
                let full = "\(dir)/\(entry)"
                if entry.hasSuffix(".app") {
                    let plistPath = "\(full)/Contents/Info.plist"
                    if let dict = NSDictionary(contentsOfFile: plistPath),
                       let bid = dict["CFBundleIdentifier"] as? String,
                       !bid.isEmpty {
                        bundleIDs.insert(bid.lowercased())
                    }
                } else if depth < 2 && isDirectoryNoFollow(full) {
                    scanAppDir(full, depth: depth + 1)
                }
            }
        }
        for root in appRoots {
            scanAppDir(root, depth: 0)
        }

        var casks = Set<String>()
        for caskRoot in ["/opt/homebrew/Caskroom", "/usr/local/Caskroom"] {
            if isDirectoryNoFollow(caskRoot), let entries = try? fm.contentsOfDirectory(atPath: caskRoot) {
                for entry in entries where !entry.hasPrefix(".") {
                    casks.insert(entry.lowercased())
                }
            }
        }
        return InstalledIndex(bundleIDs: bundleIDs, caskTokens: casks)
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
        guard ShellRunner.isSafeRemovalPath(norm),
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

    private static func removeAdminItemsBatched(_ items: [CleanItem], home: String) async -> (freedBytes: Int64, removedCount: Int) {
        let safeItems = items.filter { isSafeAdminPath($0.path, home: home) }
        let commands = safeItems.map { item -> String in
            "/bin/rm -rf -- \(shellSingleQuote(normalizePath(item.path)))"
        }
        guard !commands.isEmpty else { return (0, 0) }

        let shellScript = commands.joined(separator: "; ")
        guard let escapedScript = appleScriptEscape(shellScript) else {
            return (0, 0)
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
            return (0, 0)
        }

        // Verify actual removals directly on disk rather than trusting exit code alone.
        var freed: Int64 = 0
        var removed = 0
        for item in safeItems {
            let norm = normalizePath(item.path)
            if !lstatExists(norm) {
                freed += item.sizeBytes
                removed += 1
            }
        }
        return (freed, removed)
    }

    private static func executeToolAction(_ action: CleanItemAction) async -> Bool {
        switch action {
        case .removePath:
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
                if claimedExactLower.contains(lower) || claimedAncestorsLower.contains(lower) {
                    continue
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
            if !uniqueItems.isEmpty {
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
        return s
    }

    private static func isInsideTrash(_ normPath: String, home: String) -> Bool {
        normPath.lowercased().hasPrefix("\(home.lowercased())/.trash/")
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
        if !parent.isEmpty && access(parent, W_OK) != 0 {
            return true
        }
        return false
    }

    private static func hasLiveChromiumSingletonLock(at dir: String) -> Bool {
        let lockPath = "\(dir)/SingletonLock"
        var st = stat()
        guard lstat(lockPath, &st) == 0 else { return false }
        if (st.st_mode & S_IFMT) == S_IFLNK {
            var buf = [CChar](repeating: 0, count: Int(PATH_MAX))
            let len = readlink(lockPath, &buf, buf.count - 1)
            if len > 0 {
                buf[len] = 0
                let target = String(cString: buf)
                if let dash = target.lastIndex(of: "-"),
                   let pid = pid_t(target[target.index(after: dash)...]),
                   pid > 0 {
                    if kill(pid, 0) == 0 || errno == EPERM {
                        return true
                    }
                    // Confirmed dead PID from a stale crash lock.
                    return false
                }
            }
        }
        // Fail closed for unreadable or non-PID lock files.
        return true
    }

    private static func hasFirefoxParentLock(in supportRoot: String) -> Bool {
        let profilesDir = "\(supportRoot)/Profiles"
        guard isDirectoryNoFollow(profilesDir),
              let profiles = try? FileManager.default.contentsOfDirectory(atPath: profilesDir) else {
            return false
        }
        for profile in profiles {
            for lockName in [".parentlock", "parent.lock"] {
                let lockPath = "\(profilesDir)/\(profile)/\(lockName)"
                if isAdvisoryFileLocked(atPath: lockPath) {
                    return true
                }
            }
        }
        return false
    }

    private static func isAdvisoryFileLocked(atPath path: String) -> Bool {
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        if fd < 0 {
            return errno != ENOENT
        }
        defer { close(fd) }
        var fl = flock()
        fl.l_type = Int16(F_WRLCK)
        fl.l_whence = Int16(SEEK_SET)
        fl.l_start = 0
        fl.l_len = 0
        if fcntl(fd, F_GETLK, &fl) != 0 {
            return true
        }
        return fl.l_type != Int16(F_UNLCK)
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
        let maxEntriesPerDir = 512

        while let current = stack.popLast() {
            guard let dir = opendir(current.path) else { continue }
            defer { closedir(dir) }

            var seen = 0
            var namesInDir = Set<String>()
            var sidecarBases: [String] = []
            var subdirs: [String] = []

            while let entryPtr = readdir(dir) {
                seen += 1
                if seen > maxEntriesPerDir {
                    // Fail closed when a directory exceeds the entry cap.
                    return true
                }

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

                if lowerName.hasSuffix("-wal") {
                    sidecarBases.append(String(lowerName.dropLast(4)))
                } else if lowerName.hasSuffix("-shm") {
                    sidecarBases.append(String(lowerName.dropLast(4)))
                } else if lowerName.hasSuffix("-journal") {
                    sidecarBases.append(String(lowerName.dropLast(8)))
                } else {
                    namesInDir.insert(lowerName)
                }
            }

            for base in sidecarBases where namesInDir.contains(base) {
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

    private static func isDirectoryStale(atPath path: String, olderThanSeconds: TimeInterval, now: Date) -> Bool {
        var rootSt = stat()
        guard lstat(path, &rootSt) == 0 else { return false }
        let threshold = now.timeIntervalSince1970 - olderThanSeconds
        if TimeInterval(rootSt.st_mtimespec.tv_sec) > threshold {
            return false
        }
        guard (rootSt.st_mode & S_IFMT) == S_IFDIR else {
            return true
        }

        let maxDepth = 4
        let maxChecked = 1024
        var checked = 0
        var stack: [(path: String, depth: Int)] = [(path, 0)]

        while let current = stack.popLast() {
            guard let dir = opendir(current.path) else {
                // Fail safe: unreadable subdirectory counts as not stale.
                return false
            }
            defer { closedir(dir) }

            while let entryPtr = readdir(dir) {
                let name = withUnsafePointer(to: &entryPtr.pointee.d_name) { ptr -> String in
                    ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) {
                        String(cString: $0)
                    }
                }
                if name == "." || name == ".." { continue }
                checked += 1
                if checked > maxChecked {
                    // Fail safe: entry cap hit -> treat as not stale.
                    return false
                }
                let child = "\(current.path)/\(name)"
                var cst = stat()
                guard lstat(child, &cst) == 0 else { return false }
                let mode = cst.st_mode & S_IFMT
                if mode == S_IFLNK { continue }
                if TimeInterval(cst.st_mtimespec.tv_sec) > threshold {
                    return false
                }
                if mode == S_IFDIR {
                    if current.depth >= maxDepth {
                        // Fail safe: deeper tree not inspected -> treat as not stale.
                        return false
                    }
                    stack.append((child, current.depth + 1))
                }
            }
        }
        return true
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
        let parts = name.split(separator: ".")
        guard parts.count >= 3 else { return false }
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
