import Foundation
import AppKit
import Darwin
import IOKit.pwr_mgt

final class OptimizeService: @unchecked Sendable {
    private let lock = NSLock()
    private var sleepAssertionID: IOPMAssertionID = 0
    private var hasSleepAssertion = false

    private static let savedStateMaxAgeSeconds: TimeInterval = 30 * 86_400
    private static let brokenConfigBudgetSeconds: CFAbsoluteTime = 15.0
    private static let sqliteMaxFileBytes: Int64 = 104_857_600 // 100 MB
    private static let notificationMinBytes: Int64 = 52_428_800 // 50 MB
    private static let coreDuetMinBytes: Int64 = 104_857_600 // 100 MB
    private static let periodicMaxAgeSeconds: TimeInterval = 7 * 86_400
    private static let sqliteMagic = Data("SQLite format 3\0".utf8)
    private static let mDNSResponderPlistPath = "/System/Library/LaunchDaemons/com.apple.mDNSResponder.plist"

    private static let allowedMDNSResponderLabels: Set<String> = [
        "com.apple.mDNSResponder",
        "com.apple.mDNSResponder.reloaded"
    ]

    private enum VPNState: Sendable {
        case active
        case inactive
        case unknown
    }

    private enum DNSProbeResult: Sendable {
        case resolved
        case failed
        case timedOut
    }

    private struct PrivilegedAction: Sendable {
        let index: Int
        let actionKey: String
        let title: String
        let shellCommand: String
        let successDetail: String
    }

    static func defaultTasks() -> [OptimizeTaskItem] {
        [
            OptimizeTaskItem(
                id: "cache_refresh",
                actionKey: "cache_refresh",
                title: "Finder Cache Refresh",
                subtitle: "Refresh QuickLook thumbnails & icon services cache",
                iconName: "sparkles.rectangle.stack",
                requiresAdmin: false
            ),
            OptimizeTaskItem(
                id: "saved_state_cleanup",
                actionKey: "saved_state_cleanup",
                title: "App State Cleanup",
                subtitle: "Remove old saved application states (30+ days)",
                iconName: "macwindow.on.rectangle",
                requiresAdmin: false
            ),
            OptimizeTaskItem(
                id: "fix_broken_configs",
                actionKey: "fix_broken_configs",
                title: "Broken Config Repair",
                subtitle: "Validate and remove corrupted preferences plists",
                iconName: "wrench.and.screwdriver",
                requiresAdmin: false
            ),
            OptimizeTaskItem(
                id: "network_optimization",
                actionKey: "network_optimization",
                title: "Network Cache Refresh",
                subtitle: "Flush macOS DNS resolver cache (skips active VPN)",
                iconName: "network",
                requiresAdmin: true
            ),
            OptimizeTaskItem(
                id: "sqlite_vacuum",
                actionKey: "sqlite_vacuum",
                title: "Database Optimization",
                subtitle: "Vacuum fragmented SQLite DBs for Mail, Safari & Messages",
                iconName: "cylinder.split.1x2",
                requiresAdmin: false
            ),
            OptimizeTaskItem(
                id: "prevent_network_dsstore",
                actionKey: "prevent_network_dsstore",
                title: "Prevent Finder .DS_Store",
                subtitle: "Stop Finder writing .DS_Store on network & USB volumes",
                iconName: "externaldrive.badge.checkmark",
                requiresAdmin: false
            ),
            OptimizeTaskItem(
                id: "legacy_overrides_audit",
                actionKey: "legacy_overrides_audit",
                title: "Legacy Overrides Cleanup",
                subtitle: "Remove stale App Nap and disk-image verification overrides",
                iconName: "slider.horizontal.3",
                requiresAdmin: false
            ),
            OptimizeTaskItem(
                id: "network_stack_optimize",
                actionKey: "network_stack_optimize",
                title: "Network Stack Repair",
                subtitle: "Reset routing table & ARP cache only if unhealthy",
                iconName: "point.3.connected.trianglepath.dotted",
                requiresAdmin: true
            ),
            OptimizeTaskItem(
                id: "disk_permissions_repair",
                actionKey: "disk_permissions_repair",
                title: "Home Permissions Repair",
                subtitle: "Reset home directory permissions only if broken",
                iconName: "lock.shield",
                requiresAdmin: true
            ),
            OptimizeTaskItem(
                id: "spotlight_index_optimize",
                actionKey: "spotlight_index_optimize",
                title: "Spotlight Index Repair",
                subtitle: "Rebuild index on AC power only if probes are slow",
                iconName: "magnifyingglass",
                requiresAdmin: true
            ),
            OptimizeTaskItem(
                id: "spotlight_orphan_rules_cleanup",
                actionKey: "spotlight_orphan_rules_cleanup",
                title: "Spotlight Orphan Rules",
                subtitle: "Prune Spotlight preference rules for uninstalled apps",
                iconName: "doc.text.magnifyingglass",
                requiresAdmin: false
            ),
            OptimizeTaskItem(
                id: "periodic_maintenance",
                actionKey: "periodic_maintenance",
                title: "Periodic Maintenance",
                subtitle: "Run legacy periodic scripts when supported by macOS",
                iconName: "clock.arrow.circlepath",
                requiresAdmin: true
            ),
            OptimizeTaskItem(
                id: "shared_file_list_repair",
                actionKey: "shared_file_list_repair",
                title: "Shared File Lists",
                subtitle: "Repair corrupted Finder sidebar and favorite lists",
                iconName: "list.bullet.rectangle",
                requiresAdmin: false
            ),
            OptimizeTaskItem(
                id: "disk_verify",
                actionKey: "disk_verify",
                title: "Startup Disk Check",
                subtitle: "Opt-in read-only APFS volume verification",
                iconName: "internaldrive",
                requiresAdmin: false,
                isSelected: false
            ),
            OptimizeTaskItem(
                id: "login_items_audit",
                actionKey: "login_items_audit",
                title: "Login Items Audit",
                subtitle: "Read-only audit for missing login item executables",
                iconName: "bolt.shield",
                requiresAdmin: false
            ),
            OptimizeTaskItem(
                id: "quarantine_cleanup",
                actionKey: "quarantine_cleanup",
                title: "Download Quarantine Log",
                subtitle: "Clear Gatekeeper download history older than 30 days",
                iconName: "arrow.down.circle",
                requiresAdmin: false
            ),
            OptimizeTaskItem(
                id: "launch_agents_cleanup",
                actionKey: "launch_agents_cleanup",
                title: "Launch Agents Audit",
                subtitle: "Read-only audit for user LaunchAgents with missing targets",
                iconName: "gearshape.2",
                requiresAdmin: false
            ),
            OptimizeTaskItem(
                id: "notification_cleanup",
                actionKey: "notification_cleanup",
                title: "Notification Database",
                subtitle: "Prune delivered notifications older than 30 days (50+ MB)",
                iconName: "bell.badge",
                requiresAdmin: false
            ),
            OptimizeTaskItem(
                id: "coreduet_cleanup",
                actionKey: "coreduet_cleanup",
                title: "Knowledge & Usage Data",
                subtitle: "Prune usage records older than 90 days (100+ MB)",
                iconName: "chart.bar.doc.horizontal",
                requiresAdmin: false
            )
        ]
    }

    /// Runs the native 19-task macOS optimization pipeline (or dry-run diagnostic preview),
    /// batching all triggered privileged operations into a single administrator prompt.
    func runOptimize(
        tasks: [OptimizeTaskItem],
        dryRun: Bool,
        onProgress: @escaping @Sendable (String, Int) -> Void
    ) async -> (tasks: [OptimizeTaskItem], summary: String) {
        var results = tasks.isEmpty ? Self.defaultTasks() : tasks
        var privilegedQueue: [PrivilegedAction] = []
        let total = results.count
        var vpnStateCache: VPNState? = nil
        var installedBundleIDsCache: Set<String>? = nil

        func cachedVPNState() async -> VPNState {
            if let cached = vpnStateCache { return cached }
            let state = await Self.checkVPNState()
            vpnStateCache = state
            return state
        }

        func cachedInstalledBundleIDs() -> Set<String> {
            if let cached = installedBundleIDsCache { return cached }
            let ids = Self.collectInstalledBundleIDs()
            installedBundleIDsCache = ids
            return ids
        }

        // Phase 1: Execute user-space tasks and evaluate pre-flight guards for privileged tasks.
        for idx in results.indices {
            let item = results[idx]
            onProgress(item.title, idx)

            if !dryRun && !item.isSelected {
                results[idx].status = .skipped("Not selected")
                continue
            }

            switch item.actionKey {
            case "cache_refresh":
                results[idx].status = await Self.runCacheRefresh(dryRun: dryRun)

            case "saved_state_cleanup":
                results[idx].status = await Self.runSavedStateCleanup(dryRun: dryRun)

            case "fix_broken_configs":
                results[idx].status = Self.runFixBrokenConfigs(dryRun: dryRun)

            case "network_optimization":
                let vpn = await cachedVPNState()
                let outcome = Self.evaluateNetworkOptimization(dryRun: dryRun, vpnState: vpn)
                results[idx].status = outcome.status
                if let cmd = outcome.privilegedCommand, let detail = outcome.successDetail {
                    privilegedQueue.append(PrivilegedAction(
                        index: idx,
                        actionKey: item.actionKey,
                        title: item.title,
                        shellCommand: cmd,
                        successDetail: detail
                    ))
                }

            case "sqlite_vacuum":
                results[idx].status = await Self.runSQLiteVacuum(dryRun: dryRun)

            case "prevent_network_dsstore":
                results[idx].status = Self.runPreventNetworkDSStore(dryRun: dryRun)

            case "legacy_overrides_audit":
                results[idx].status = Self.runLegacyOverridesAudit(dryRun: dryRun)

            case "network_stack_optimize":
                let vpn = await cachedVPNState()
                let outcome = await Self.evaluateNetworkStackOptimize(dryRun: dryRun, vpnState: vpn)
                results[idx].status = outcome.status
                if let cmd = outcome.privilegedCommand, let detail = outcome.successDetail {
                    privilegedQueue.append(PrivilegedAction(
                        index: idx,
                        actionKey: item.actionKey,
                        title: item.title,
                        shellCommand: cmd,
                        successDetail: detail
                    ))
                }

            case "disk_permissions_repair":
                let outcome = Self.evaluateDiskPermissionsRepair(dryRun: dryRun)
                results[idx].status = outcome.status
                if let cmd = outcome.privilegedCommand, let detail = outcome.successDetail {
                    privilegedQueue.append(PrivilegedAction(
                        index: idx,
                        actionKey: item.actionKey,
                        title: item.title,
                        shellCommand: cmd,
                        successDetail: detail
                    ))
                }

            case "spotlight_index_optimize":
                let outcome = await Self.evaluateSpotlightIndexOptimize(dryRun: dryRun)
                results[idx].status = outcome.status
                if let cmd = outcome.privilegedCommand, let detail = outcome.successDetail {
                    privilegedQueue.append(PrivilegedAction(
                        index: idx,
                        actionKey: item.actionKey,
                        title: item.title,
                        shellCommand: cmd,
                        successDetail: detail
                    ))
                }

            case "spotlight_orphan_rules_cleanup":
                results[idx].status = await Self.runSpotlightOrphanRulesCleanup(
                    dryRun: dryRun,
                    installedBundleIDs: cachedInstalledBundleIDs()
                )

            case "periodic_maintenance":
                let outcome = Self.evaluatePeriodicMaintenance(dryRun: dryRun)
                results[idx].status = outcome.status
                if let cmd = outcome.privilegedCommand, let detail = outcome.successDetail {
                    privilegedQueue.append(PrivilegedAction(
                        index: idx,
                        actionKey: item.actionKey,
                        title: item.title,
                        shellCommand: cmd,
                        successDetail: detail
                    ))
                }

            case "shared_file_list_repair":
                results[idx].status = Self.runSharedFileListRepair(dryRun: dryRun)

            case "disk_verify":
                results[idx].status = await Self.runDiskVerify(dryRun: dryRun)

            case "login_items_audit":
                results[idx].status = Self.runLoginItemsAudit()

            case "quarantine_cleanup":
                results[idx].status = await Self.runQuarantineCleanup(dryRun: dryRun)

            case "launch_agents_cleanup":
                results[idx].status = Self.runLaunchAgentsAudit()

            case "notification_cleanup":
                results[idx].status = await Self.runNotificationCleanup(dryRun: dryRun)

            case "coreduet_cleanup":
                results[idx].status = await Self.runCoreDuetCleanup(dryRun: dryRun)

            default:
                results[idx].status = .skipped("Unknown task")
            }
        }

        // Phase 2: Execute all triggered privileged actions via ONE single administrator prompt.
        if !dryRun && !privilegedQueue.isEmpty {
            onProgress("Applying privileged system changes...", total)
            let batchOutcomes = await Self.executePrivilegedBatch(privilegedQueue)
            for action in privilegedQueue {
                results[action.index].status = batchOutcomes[action.actionKey] ?? .failed("Did not complete")
            }
        }

        return (results, Self.buildSummary(for: results, dryRun: dryRun))
    }

    /// Compatibility entry point using the full default 19-task catalog.
    func runMoOptimize(
        dryRun: Bool,
        onProgress: @escaping @Sendable (String, Int) -> Void
    ) async -> (tasks: [OptimizeTaskItem], summary: String) {
        await runOptimize(tasks: Self.defaultTasks(), dryRun: dryRun, onProgress: onProgress)
    }

    func setKeepAwake(_ enabled: Bool) {
        lock.lock()
        defer { lock.unlock() }
        if enabled {
            if hasSleepAssertion { return }
            var assertionID: IOPMAssertionID = 0
            let status = IOPMAssertionCreateWithName(
                kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                "Mirix Cleaner Keep Awake" as CFString,
                &assertionID
            )
            if status == kIOReturnSuccess {
                sleepAssertionID = assertionID
                hasSleepAssertion = true
            }
        } else if hasSleepAssertion {
            IOPMAssertionRelease(sleepAssertionID)
            sleepAssertionID = 0
            hasSleepAssertion = false
        }
    }

    func cleanup() {
        setKeepAwake(false)
    }

    deinit {
        cleanup()
    }

    // MARK: - Task Implementations (User-Space & Pre-Flight)

    private struct PreflightOutcome: Sendable {
        let status: OptimizeTaskStatus
        let privilegedCommand: String?
        let successDetail: String?

        init(_ status: OptimizeTaskStatus, command: String? = nil, successDetail: String? = nil) {
            self.status = status
            self.privilegedCommand = command
            self.successDetail = successDetail
        }
    }

    // 1. cache_refresh
    private static func runCacheRefresh(dryRun: Bool) async -> OptimizeTaskStatus {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let targets = [
            "\(home)/Library/Caches/com.apple.QuickLook.thumbnailcache",
            "\(home)/Library/Caches/com.apple.iconservices.store",
            "\(home)/Library/Caches/com.apple.iconservices"
        ]

        var existing: [(path: String, size: Int64)] = []
        var totalBytes: Int64 = 0
        for path in targets {
            guard let info = lstatInfo(atPath: path), !info.isSymlink else { continue }
            let size = FastDiskScanner.directorySizeSingleThread(atPath: path)
            existing.append((path, size))
            totalBytes += size
        }

        if dryRun {
            if existing.isEmpty {
                return .succeeded("Caches already clean")
            }
            return .succeeded("Would clear \(ByteFormatter.format(totalBytes)) (\(existing.count) cache(s))")
        }

        let ql1 = await ShellRunner.run(executable: "/usr/bin/qlmanage", arguments: ["-r", "cache"], timeoutSeconds: 10)
        let ql2 = await ShellRunner.run(executable: "/usr/bin/qlmanage", arguments: ["-r"], timeoutSeconds: 10)
        let qlOK = (ql1.exitCode == 0 && ql2.exitCode == 0)

        var freedBytes: Int64 = 0
        var removedCount = 0
        var removeFailures = 0
        let fm = FileManager.default
        for item in existing {
            guard ShellRunner.isSafeRemovalPath(item.path),
                  let fresh = lstatInfo(atPath: item.path),
                  !fresh.isSymlink else { continue }
            do {
                try fm.removeItem(atPath: item.path)
                freedBytes += item.size
                removedCount += 1
            } catch {
                removeFailures += 1
            }
        }

        if removedCount == 0 && !qlOK {
            return .failed("Failed to refresh QuickLook & icon caches")
        }
        if removeFailures > 0 && removedCount == 0 {
            return .failed("Could not clear \(removeFailures) cache(s)")
        }
        if removeFailures > 0 {
            return .failed("Cleared \(removedCount)/\(removedCount + removeFailures) cache(s)")
        }
        if !qlOK {
            return .failed("QuickLook refresh failed")
        }
        if removedCount > 0 && freedBytes > 0 {
            return .succeeded("Refreshed caches (\(ByteFormatter.format(freedBytes)) freed)")
        }
        return .succeeded("Refreshed QuickLook & icon caches")
    }

    // 2. saved_state_cleanup
    private static func runSavedStateCleanup(dryRun: Bool) async -> OptimizeTaskStatus {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let dir = "\(home)/Library/Saved Application State"
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: dir) else {
            return .succeeded("No stale app states (30+ days)")
        }

        let runningBundles = await runningBundleIDs()
        let cutoff = Date().timeIntervalSince1970 - savedStateMaxAgeSeconds

        var candidates: [(path: String, size: Int64)] = []
        var totalBytes: Int64 = 0
        for name in names where name.hasSuffix(".savedState") {
            let bundleID = String(name.dropLast(".savedState".count)).lowercased()
            if runningBundles.contains(bundleID) { continue }
            let path = "\(dir)/\(name)"
            guard let info = lstatInfo(atPath: path), !info.isSymlink else { continue }
            if info.mtime >= cutoff { continue }
            let size = FastDiskScanner.directorySizeSingleThread(atPath: path)
            candidates.append((path, size))
            totalBytes += size
        }

        if candidates.isEmpty {
            return .succeeded("No stale app states (30+ days)")
        }

        if dryRun {
            return .succeeded("Would remove \(candidates.count) state(s) (\(ByteFormatter.format(totalBytes)))")
        }

        var removed = 0
        var freed: Int64 = 0
        for item in candidates {
            if ShellRunner.removeItem(atPath: item.path, moveToTrash: true) {
                removed += 1
                freed += item.size
            }
        }
        if removed == 0 {
            return .failed("Could not remove \(candidates.count) stale state(s)")
        }
        if removed < candidates.count {
            return .failed("Removed \(removed)/\(candidates.count) state(s) (\(ByteFormatter.format(freed)))")
        }
        return .succeeded("Removed \(removed) state(s) (\(ByteFormatter.format(freed)))")
    }

    // 3. fix_broken_configs
    private static func runFixBrokenConfigs(dryRun: Bool) -> OptimizeTaskStatus {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let dirs = [
            "\(home)/Library/Preferences",
            "\(home)/Library/Preferences/ByHost"
        ]
        let fm = FileManager.default
        let start = CFAbsoluteTimeGetCurrent()
        var corrupt: [String] = []
        var checked = 0
        var hitBudget = false

        outer: for dir in dirs {
            guard let entries = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            for name in entries where name.hasSuffix(".plist") {
                if CFAbsoluteTimeGetCurrent() - start >= brokenConfigBudgetSeconds {
                    hitBudget = true
                    break outer
                }
                if name.hasPrefix("com.apple.") || name.hasPrefix(".GlobalPreferences") || name == "loginwindow.plist" {
                    continue
                }
                let path = "\(dir)/\(name)"
                guard let info = lstatInfo(atPath: path),
                      info.isRegularFile,
                      !info.isSymlink,
                      info.size > 0,
                      info.size <= 64 * 1024 * 1024 else { continue }

                // Skip unreadable files (e.g. EPERM/EACCES); never treat permission errors as corrupt.
                guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
                      !data.isEmpty else { continue }

                checked += 1
                do {
                    _ = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
                } catch {
                    if ShellRunner.isSafeRemovalPath(path) {
                        corrupt.append(path)
                    }
                }
            }
        }

        if corrupt.isEmpty {
            let suffix = hitBudget ? " (\(checked) checked)" : ""
            return .succeeded("No corrupted plists found\(suffix)")
        }

        if dryRun {
            if corrupt.count == 1 {
                let sample = (corrupt[0] as NSString).lastPathComponent
                return .succeeded("Would remove 1 corrupt plist (\(sample))")
            }
            return .succeeded("Would remove \(corrupt.count) corrupt plist(s)")
        }

        var removed = 0
        for path in corrupt {
            if ShellRunner.removeItem(atPath: path, moveToTrash: true) {
                removed += 1
            }
        }
        if removed == 0 {
            return .failed("Could not remove \(corrupt.count) corrupt plist(s)")
        }
        if removed < corrupt.count {
            return .failed("Removed \(removed)/\(corrupt.count) corrupt plist(s)")
        }
        return .succeeded("Removed \(removed) corrupt plist(s)")
    }

    // 4. network_optimization (ROOT)
    private static func evaluateNetworkOptimization(dryRun: Bool, vpnState: VPNState) -> PreflightOutcome {
        switch vpnState {
        case .active:
            return PreflightOutcome(.skipped("Skipped while VPN is active"))
        case .unknown:
            return PreflightOutcome(.skipped("Skipped (could not verify VPN state)"))
        case .inactive:
            break
        }

        let label = readMDNSResponderLabel()
        if dryRun {
            return PreflightOutcome(.succeeded("Would flush DNS cache (\(label))"))
        }

        guard let quotedLabel = shellSingleQuote(label) else {
            return PreflightOutcome(.failed("Invalid mDNSResponder label"))
        }

        let cmd = "/usr/bin/dscacheutil -flushcache && { /bin/launchctl kill SIGHUP system/\(quotedLabel) 2>/dev/null || /usr/bin/sudo -u _mdnsresponder /usr/bin/killall -u _mdnsresponder -HUP mDNSResponder; }"
        return PreflightOutcome(.pending, command: cmd, successDetail: "Flushed DNS resolver cache")
    }

    // 5. sqlite_vacuum
    private static func runSQLiteVacuum(dryRun: Bool) async -> OptimizeTaskStatus {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let runningBundles = await runningBundleIDs()
        let mailRunning = runningBundles.contains("com.apple.mail")
        let messagesRunning = runningBundles.contains("com.apple.mobilesms")
        let safariRunning = runningBundles.contains("com.apple.safari")

        var candidates: [(path: String, ownerBundle: String)] = []
        let fm = FileManager.default

        // Mail Envelope Index*
        let mailRoot = "\(home)/Library/Mail"
        if let versions = try? fm.contentsOfDirectory(atPath: mailRoot) {
            for ver in versions where ver.hasPrefix("V") && ver.count > 1 && ver.dropFirst().allSatisfy(\.isNumber) {
                let mailData = "\(mailRoot)/\(ver)/MailData"
                guard let files = try? fm.contentsOfDirectory(atPath: mailData) else { continue }
                for file in files where file.hasPrefix("Envelope Index") && !isSQLiteSidecar(file) {
                    candidates.append(("\(mailData)/\(file)", "com.apple.mail"))
                }
            }
        }
        candidates.append(("\(home)/Library/Messages/chat.db", "com.apple.mobilesms"))
        candidates.append(("\(home)/Library/Safari/History.db", "com.apple.safari"))
        candidates.append(("\(home)/Library/Safari/TopSites.db", "com.apple.safari"))

        var fragmented: [(path: String, ownerBundle: String, size: Int64)] = []
        var runningSkipped = 0
        var permissionSkipped = 0
        var policySkipped = 0
        var accessibleCount = 0

        for item in candidates {
            if (item.ownerBundle == "com.apple.mail" && mailRunning)
                || (item.ownerBundle == "com.apple.mobilesms" && messagesRunning)
                || (item.ownerBundle == "com.apple.safari" && safariRunning) {
                runningSkipped += 1
                continue
            }

            guard let info = lstatInfo(atPath: item.path),
                  info.isRegularFile,
                  !info.isSymlink,
                  info.size >= 16 else { continue }
            if info.size > sqliteMaxFileBytes {
                policySkipped += 1
                continue
            }

            switch checkSQLiteHeader(atPath: item.path) {
            case .valid:
                break
            case .permissionDenied:
                permissionSkipped += 1
                continue
            case .invalid:
                continue
            }

            let pragmaRes = await ShellRunner.run(
                executable: "/usr/bin/sqlite3",
                arguments: ["-readonly", "-batch", "-cmd", ".timeout 3000", item.path, "PRAGMA page_count; PRAGMA freelist_count;"],
                timeoutSeconds: 15
            )
            if pragmaRes.exitCode != 0 {
                if isSQLitePermissionError(pragmaRes.stderr) {
                    permissionSkipped += 1
                }
                continue
            }

            let nums = pragmaRes.stdout
                .components(separatedBy: .newlines)
                .compactMap { Int64($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            guard nums.count >= 2 else { continue }
            let pageCount = nums[0]
            let freelistCount = nums[1]
            accessibleCount += 1

            if pageCount > 0 && freelistCount >= 0 && freelistCount * 100 >= pageCount * 5 {
                fragmented.append((item.path, item.ownerBundle, info.size))
            }
        }

        if fragmented.isEmpty {
            if accessibleCount == 0 && policySkipped > 0 && permissionSkipped == 0 {
                return .skipped("Skipped \(policySkipped) DB(s) over 100 MB")
            }
            if accessibleCount == 0 && permissionSkipped > 0 {
                return .skipped("Skipped (Full Disk Access required)")
            }
            if runningSkipped > 0 && accessibleCount == 0 {
                return .skipped("Skipped while Mail/Messages/Safari open")
            }
            if policySkipped > 0 {
                return .succeeded("Databases compact (\(policySkipped) >100 MB skipped)")
            }
            return .succeeded("Databases already compact")
        }

        if dryRun {
            let suffix = policySkipped > 0 ? " (\(policySkipped) >100 MB skipped)" : ""
            return .succeeded("Would vacuum \(fragmented.count) DB(s)\(suffix)")
        }

        var vacuumed = 0
        var savedBytes: Int64 = 0
        var integritySkipped = 0
        var failed = 0

        for item in fragmented {
            // Re-check owning app isn't launched between probe and vacuum.
            let currentRunning = await runningBundleIDs()
            if currentRunning.contains(item.ownerBundle) {
                runningSkipped += 1
                continue
            }

            let checkRes = await ShellRunner.run(
                executable: "/usr/bin/sqlite3",
                arguments: ["-readonly", "-batch", "-cmd", ".timeout 3000", item.path, "PRAGMA integrity_check;"],
                timeoutSeconds: 15
            )
            guard checkRes.exitCode == 0,
                  checkRes.stdout.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "ok" else {
                integritySkipped += 1
                continue
            }

            let vacRes = await ShellRunner.run(
                executable: "/usr/bin/sqlite3",
                arguments: ["-batch", "-cmd", ".timeout 5000", item.path, "VACUUM;"],
                timeoutSeconds: 15
            )
            if vacRes.exitCode == 0 {
                vacuumed += 1
                let afterSize = lstatInfo(atPath: item.path)?.size ?? item.size
                savedBytes += max(0, item.size - afterSize)
            } else if isSQLitePermissionError(vacRes.stderr) {
                permissionSkipped += 1
            } else {
                failed += 1
            }
        }

        if vacuumed > 0 {
            let suffix = policySkipped > 0 ? ", \(policySkipped) >100 MB skipped" : ""
            if savedBytes > 0 {
                return .succeeded("Vacuumed \(vacuumed) DB(s) (\(ByteFormatter.format(savedBytes)) saved\(suffix))")
            }
            return .succeeded("Vacuumed \(vacuumed) DB(s)\(suffix.isEmpty ? "" : " (\(policySkipped) >100 MB skipped)")")
        }
        if failed > 0 {
            return .failed("Failed to vacuum \(failed) DB(s)")
        }
        if integritySkipped > 0 {
            return .skipped("Skipped (integrity check did not pass)")
        }
        if permissionSkipped > 0 {
            return .skipped("Skipped (Full Disk Access required)")
        }
        return .skipped("Skipped while owning apps open")
    }

    // 6. prevent_network_dsstore
    private static func runPreventNetworkDSStore(dryRun: Bool) -> OptimizeTaskStatus {
        let domain = "com.apple.desktopservices" as CFString
        let keys = ["DSDontWriteNetworkStores", "DSDontWriteUSBStores"]
        let missing = keys.filter { key in
            let val = CFPreferencesCopyAppValue(key as CFString, domain)
            return !cfValueIsTruthy(val)
        }

        if missing.isEmpty {
            return .succeeded("Already enabled")
        }
        if dryRun {
            return .succeeded("Would disable .DS_Store on network & USB")
        }

        for key in missing {
            CFPreferencesSetAppValue(key as CFString, kCFBooleanTrue, domain)
        }
        let synced = CFPreferencesAppSynchronize(domain)
        return synced
            ? .succeeded("Disabled .DS_Store on network & USB")
            : .failed("Could not save Finder preferences")
    }

    // 7. legacy_overrides_audit
    private static func runLegacyOverridesAudit(dryRun: Bool) -> OptimizeTaskStatus {
        var found: [String] = []

        let globalSleepKey = "NSAppSleepDisabled" as CFString
        let globalVal = CFPreferencesCopyValue(
            globalSleepKey,
            kCFPreferencesAnyApplication,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        )
        let hasAppSleepOverride = cfValueIsTruthy(globalVal)
        if hasAppSleepOverride {
            found.append("NSAppSleepDisabled")
        }

        let diskImagesDomain = "com.apple.frameworks.diskimages" as CFString
        let diskImageKeys = ["skip-verify", "skip-verify-locked", "skip-verify-remote"]
        var truthyDiskImageKeys: [String] = []
        for key in diskImageKeys {
            let val = CFPreferencesCopyAppValue(key as CFString, diskImagesDomain)
            if cfValueIsTruthy(val) {
                truthyDiskImageKeys.append(key)
                found.append(key)
            }
        }

        if found.isEmpty {
            return .succeeded("No legacy overrides found")
        }
        if dryRun {
            return .succeeded("Would remove \(found.count) legacy override(s)")
        }

        var syncOK = true
        if hasAppSleepOverride {
            CFPreferencesSetValue(
                globalSleepKey,
                nil,
                kCFPreferencesAnyApplication,
                kCFPreferencesCurrentUser,
                kCFPreferencesAnyHost
            )
            syncOK = CFPreferencesSynchronize(
                kCFPreferencesAnyApplication,
                kCFPreferencesCurrentUser,
                kCFPreferencesAnyHost
            ) && syncOK
        }
        if !truthyDiskImageKeys.isEmpty {
            for key in truthyDiskImageKeys {
                CFPreferencesSetAppValue(key as CFString, nil, diskImagesDomain)
            }
            syncOK = CFPreferencesAppSynchronize(diskImagesDomain) && syncOK
        }

        return syncOK
            ? .succeeded("Removed \(found.count) legacy override(s)")
            : .failed("Could not sync removed overrides")
    }

    // 8. network_stack_optimize (ROOT)
    private static func evaluateNetworkStackOptimize(dryRun: Bool, vpnState: VPNState) async -> PreflightOutcome {
        switch vpnState {
        case .active:
            return PreflightOutcome(.skipped("Skipped while VPN is active"))
        case .unknown:
            return PreflightOutcome(.skipped("Skipped (could not verify VPN state)"))
        case .inactive:
            break
        }

        let routeRes = await ShellRunner.run(executable: "/sbin/route", arguments: ["-n", "get", "default"], timeoutSeconds: 5)
        let routeHealthy = routeRes.exitCode == 0
        let dnsResult = await canResolveHostname("example.com", timeoutSeconds: 5)

        if routeHealthy && dnsResult == .resolved {
            return PreflightOutcome(.succeeded("Network stack healthy (no reset needed)"))
        }
        if dnsResult == .timedOut {
            return PreflightOutcome(.skipped("Skipped (DNS probe timed out)"))
        }

        if !routeHealthy {
            if dryRun {
                return PreflightOutcome(.succeeded("Would reset routing table & ARP cache"))
            }
            let cmd = "rc=0; /sbin/route -n flush || rc=$?; /usr/sbin/arp -a -d || rc=$?; (exit $rc)"
            return PreflightOutcome(.pending, command: cmd, successDetail: "Reset routing table & ARP cache")
        }

        if dryRun {
            return PreflightOutcome(.succeeded("Would clear ARP cache (routing healthy)"))
        }

        let cmd = "/usr/sbin/arp -a -d"
        return PreflightOutcome(.pending, command: cmd, successDetail: "Cleared ARP cache (routing healthy)")
    }

    // 9. disk_permissions_repair (ROOT)
    private static func evaluateDiskPermissionsRepair(dryRun: Bool) -> PreflightOutcome {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let uid = getuid()
        let homeStat = lstatInfo(atPath: home)
        let ownedByUser = homeStat?.uid == uid
        let homeWritable = access(home, W_OK) == 0
        let libraryPath = "\(home)/Library"
        let prefsPath = "\(home)/Library/Preferences"
        let libraryHealthy = lstatInfo(atPath: libraryPath) == nil || access(libraryPath, W_OK) == 0
        let prefsHealthy = lstatInfo(atPath: prefsPath) == nil || access(prefsPath, W_OK) == 0

        if ownedByUser && homeWritable && libraryHealthy && prefsHealthy {
            return PreflightOutcome(.succeeded("Home folder permissions healthy"))
        }

        if dryRun {
            return PreflightOutcome(.succeeded("Would reset home folder permissions"))
        }

        let cmd = "/usr/sbin/diskutil resetUserPermissions / \(uid)"
        return PreflightOutcome(.pending, command: cmd, successDetail: "Reset home folder permissions")
    }

    // 10. spotlight_index_optimize (ROOT)
    private static func evaluateSpotlightIndexOptimize(dryRun: Bool) async -> PreflightOutcome {
        let statusRes = await ShellRunner.run(executable: "/usr/bin/mdutil", arguments: ["-s", "/"], timeoutSeconds: 5)
        guard statusRes.exitCode == 0,
              statusRes.stdout.localizedCaseInsensitiveContains("Indexing enabled") else {
            return PreflightOutcome(.skipped("Spotlight indexing disabled"))
        }

        guard StatusService.readPowerAdapterInfo().isPluggedIn else {
            return PreflightOutcome(.skipped("Connect AC power to rebuild index"))
        }

        let probe1 = await runSpotlightProbe()
        if probe1.exitCode == 0 && !probe1.timedOut && probe1.elapsed <= 3.0 {
            return PreflightOutcome(.succeeded("Spotlight index responsive"))
        }
        if probe1.exitCode != 0 && !probe1.timedOut {
            return PreflightOutcome(.skipped("Spotlight probe unavailable"))
        }

        try? await Task.sleep(nanoseconds: 500_000_000)

        let probe2 = await runSpotlightProbe()
        if probe2.exitCode == 0 && !probe2.timedOut && probe2.elapsed <= 3.0 {
            return PreflightOutcome(.succeeded("Spotlight index responsive"))
        }
        if probe2.exitCode != 0 && !probe2.timedOut {
            return PreflightOutcome(.skipped("Spotlight probe unavailable"))
        }

        if dryRun {
            return PreflightOutcome(.succeeded("Would rebuild slow Spotlight index"))
        }

        return PreflightOutcome(.pending, command: "/usr/bin/mdutil -E /", successDetail: "Triggered Spotlight index rebuild")
    }

    // 11. spotlight_orphan_rules_cleanup
    private static func runSpotlightOrphanRulesCleanup(
        dryRun: Bool,
        installedBundleIDs: Set<String>
    ) async -> OptimizeTaskStatus {
        let domain = "com.apple.Spotlight" as CFString
        let key = "EnabledPreferenceRules" as CFString
        guard let rawRules = CFPreferencesCopyAppValue(key, domain) as? [String],
              !rawRules.isEmpty else {
            return .succeeded("No orphan Spotlight rules")
        }

        // Fail-closed: only prune if Spotlight itself responds cleanly for Finder.
        let health = await ShellRunner.run(
            executable: "/usr/bin/mdfind",
            arguments: ["kMDItemCFBundleIdentifier == 'com.apple.finder'"],
            timeoutSeconds: 4
        )
        guard health.exitCode == 0,
              !health.stdout.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .skipped("Spotlight unavailable; skipped safely")
        }

        let runningBundles = await runningBundleIDs()

        var kept: [String] = []
        var orphans: [String] = []

        for rule in rawRules {
            guard isCandidateReverseDNSRule(rule) else {
                kept.append(rule)
                continue
            }
            let lower = rule.lowercased()
            if installedBundleIDs.contains(lower) || runningBundles.contains(lower) {
                kept.append(rule)
                continue
            }

            let lookup = await ShellRunner.run(
                executable: "/usr/bin/mdfind",
                arguments: ["kMDItemCFBundleIdentifier == '\(rule)'"],
                timeoutSeconds: 4
            )
            // Fail-closed: keep rule if lookup errors or returns any match.
            if lookup.exitCode != 0 || !lookup.stdout.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                kept.append(rule)
            } else {
                orphans.append(rule)
            }
        }

        if orphans.isEmpty {
            return .succeeded("No orphan Spotlight rules")
        }
        if dryRun {
            return .succeeded("Would prune \(orphans.count) orphan rule(s)")
        }

        let latestRules = CFPreferencesCopyAppValue(key, domain) as? [String] ?? []
        guard latestRules == rawRules else {
            return .skipped("Skipped (Spotlight rules changed concurrently)")
        }

        let updatedValue: CFPropertyList? = kept.isEmpty ? nil : (kept as CFPropertyList)
        CFPreferencesSetAppValue(key, updatedValue, domain)
        let synced = CFPreferencesAppSynchronize(domain)
        return synced
            ? .succeeded("Pruned \(orphans.count) orphan rule(s)")
            : .failed("Could not update Spotlight preferences")
    }

    // 12. periodic_maintenance (ROOT)
    private static func evaluatePeriodicMaintenance(dryRun: Bool) -> PreflightOutcome {
        guard FileManager.default.isExecutableFile(atPath: "/usr/sbin/periodic") else {
            return PreflightOutcome(.skipped("Handled automatically by launchd on this macOS"))
        }

        if let info = lstatInfo(atPath: "/var/log/daily.out") {
            if Date().timeIntervalSince1970 - info.mtime < periodicMaxAgeSeconds {
                return PreflightOutcome(.skipped("Ran recently (within 7 days)"))
            }
        }

        if dryRun {
            return PreflightOutcome(.succeeded("Would run daily/weekly/monthly scripts"))
        }

        return PreflightOutcome(
            .pending,
            command: "/usr/sbin/periodic daily weekly monthly",
            successDetail: "Completed periodic maintenance"
        )
    }

    // 13. shared_file_list_repair
    private static func runSharedFileListRepair(dryRun: Bool) -> OptimizeTaskStatus {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let dir = "\(home)/Library/Application Support/com.apple.sharedfilelist"
        let entries: [String]
        do {
            entries = try FileManager.default.contentsOfDirectory(atPath: dir)
        } catch let error as NSError {
            if error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError {
                return .succeeded("All shared file lists healthy")
            }
            if error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoPermissionError {
                return .skipped("Skipped (Full Disk Access required)")
            }
            if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError,
               underlying.domain == NSPOSIXErrorDomain,
               (underlying.code == Int(EPERM) || underlying.code == Int(EACCES)) {
                return .skipped("Skipped (Full Disk Access required)")
            }
            return .skipped("Skipped (could not read shared file lists)")
        }

        let validExts: Set<String> = ["sfl2", "sfl3", "sfl4"]
        var corrupt: [String] = []

        for name in entries {
            let lowerName = name.lowercased()
            if name.contains("ApplicationRecentDocuments")
                || lowerName.contains("com.apple.settings")
                || lowerName.contains("com.apple.systemsettings")
                || lowerName.contains("systempreferences") {
                continue
            }
            let ext = (name as NSString).pathExtension.lowercased()
            guard validExts.contains(ext) else { continue }

            let path = "\(dir)/\(name)"
            guard let info = lstatInfo(atPath: path),
                  info.isRegularFile,
                  !info.isSymlink,
                  info.size > 0 else { continue }

            // Skip unreadable files (EPERM/EACCES); never mark permission errors as corrupt.
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
                  !data.isEmpty else { continue }

            do {
                _ = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
            } catch {
                if ShellRunner.isSafeRemovalPath(path) {
                    corrupt.append(path)
                }
            }
        }

        if corrupt.isEmpty {
            return .succeeded("All shared file lists healthy")
        }
        if dryRun {
            return .succeeded("Would remove \(corrupt.count) corrupt list(s)")
        }

        var removed = 0
        for path in corrupt {
            if ShellRunner.removeItem(atPath: path, moveToTrash: true) {
                removed += 1
            }
        }
        return removed == corrupt.count
            ? .succeeded("Removed \(removed) corrupt list(s)")
            : .failed("Removed \(removed)/\(corrupt.count) corrupt list(s)")
    }

    // 14. disk_verify (Opt-in, isSelected: false by default)
    private static func runDiskVerify(dryRun: Bool) async -> OptimizeTaskStatus {
        if dryRun {
            return .skipped("Opt-in (select to run)")
        }
        let res = await ShellRunner.run(executable: "/usr/sbin/diskutil", arguments: ["verifyVolume", "/"], timeoutSeconds: 30)
        if res.exitCode == 0 {
            return .succeeded("Startup APFS volume appears OK")
        }
        if res.stderr.localizedCaseInsensitiveContains("Timed out") {
            return .failed("APFS check timed out")
        }
        return .failed("APFS check reported issues")
    }

    // 15. login_items_audit (Read-only, 100% silent native plist audit — zero sfltool/osascript)
    private static func runLoginItemsAudit() -> OptimizeTaskStatus {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let fm = FileManager.default
        var brokenLabels: [String] = []
        var seenBroken = Set<String>()

        func checkCandidatePath(_ rawPath: String, label: String?) {
            let path: String
            if rawPath.hasPrefix("file://"), let parsed = URL(string: rawPath), parsed.isFileURL {
                path = parsed.path
            } else {
                path = rawPath
            }
            guard path.hasPrefix("/"), !path.hasPrefix("/Volumes/") else { return }
            guard !fm.fileExists(atPath: path) else { return }
            let name = (label?.isEmpty == false) ? label! : (path as NSString).lastPathComponent
            if seenBroken.insert(name).inserted {
                brokenLabels.append(name)
            }
        }

        // ~/Library/Preferences/loginwindow.plist -> AutoLaunchedApplicationDictionary
        let loginWindowPlist = "\(home)/Library/Preferences/loginwindow.plist"
        if let info = lstatInfo(atPath: loginWindowPlist),
           info.isRegularFile, !info.isSymlink, info.size > 0,
           let data = try? Data(contentsOf: URL(fileURLWithPath: loginWindowPlist)),
           let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
           let autoLaunch = plist["AutoLaunchedApplicationDictionary"] as? [[String: Any]] {
            for entry in autoLaunch {
                if let path = entry["Path"] as? String {
                    let label = (entry["Name"] as? String) ?? (path as NSString).lastPathComponent
                    checkCandidatePath(path, label: label)
                }
            }
        }

        // ~/Library/Preferences/com.apple.loginitems.plist -> SessionItems.CustomListItems (no bookmark resolution)
        let loginItemsPlist = "\(home)/Library/Preferences/com.apple.loginitems.plist"
        if let info = lstatInfo(atPath: loginItemsPlist),
           info.isRegularFile, !info.isSymlink, info.size > 0,
           let data = try? Data(contentsOf: URL(fileURLWithPath: loginItemsPlist)),
           let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
           let sessionItems = plist["SessionItems"] as? [String: Any],
           let customItems = sessionItems["CustomListItems"] as? [[String: Any]] {
            for entry in customItems {
                let label = entry["Name"] as? String
                if let path = entry["Path"] as? String {
                    checkCandidatePath(path, label: label)
                } else if let urlStr = entry["URL"] as? String {
                    checkCandidatePath(urlStr, label: label)
                }
            }
        }

        // ~/Library/LaunchAgents/*.plist referencing missing .app bundles
        let agentsDir = "\(home)/Library/LaunchAgents"
        if let entries = try? fm.contentsOfDirectory(atPath: agentsDir) {
            for name in entries where name.hasSuffix(".plist") {
                let path = "\(agentsDir)/\(name)"
                guard let info = lstatInfo(atPath: path),
                      info.isRegularFile, !info.isSymlink, info.size > 0,
                      let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
                      let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] else {
                    continue
                }
                let executable: String?
                if let prog = plist["Program"] as? String, !prog.isEmpty {
                    executable = prog
                } else if let args = plist["ProgramArguments"] as? [String], let first = args.first, !first.isEmpty {
                    executable = first
                } else {
                    executable = nil
                }
                guard let execPath = executable,
                      execPath.hasPrefix("/"),
                      !execPath.hasPrefix("/Volumes/"),
                      let appBundlePath = enclosingAppBundlePath(for: execPath) else { continue }
                checkCandidatePath(appBundlePath, label: (appBundlePath as NSString).lastPathComponent)
            }
        }

        if brokenLabels.isEmpty {
            return .succeeded("All login items valid")
        }
        if brokenLabels.count == 1 {
            return .skipped("1 stale item (\(brokenLabels[0])) — advisory")
        }
        return .skipped("\(brokenLabels.count) stale item(s) — advisory")
    }

    // 16. quarantine_cleanup
    private static func runQuarantineCleanup(dryRun: Bool) async -> OptimizeTaskStatus {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let dbPath = "\(home)/Library/Preferences/com.apple.LaunchServices.QuarantineEventsV2"
        guard let info = lstatInfo(atPath: dbPath), info.isRegularFile, !info.isSymlink else {
            return .skipped("Quarantine database not present")
        }

        switch checkSQLiteHeader(atPath: dbPath) {
        case .valid:
            break
        case .permissionDenied:
            return .skipped("Skipped (permission required)")
        case .invalid:
            return .skipped("Quarantine database unreadable")
        }

        let prunePredicate = "LSQuarantineTimeStamp < (strftime('%s','now','-30 days') - 978307200)"
        let countRes = await ShellRunner.run(
            executable: "/usr/bin/sqlite3",
            arguments: ["-readonly", "-batch", "-cmd", ".timeout 3000", dbPath, "SELECT COUNT(*) FROM LSQuarantineEvent WHERE \(prunePredicate);"],
            timeoutSeconds: 10
        )
        if countRes.exitCode != 0 {
            return isSQLitePermissionError(countRes.stderr)
                ? .skipped("Skipped (permission required)")
                : .skipped("Could not inspect quarantine log")
        }

        let count = Int(countRes.stdout.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        if count == 0 {
            return .succeeded("No quarantine entries older than 30 days")
        }
        if dryRun {
            return .succeeded("Would clear \(count) old quarantine record(s)")
        }

        let delRes = await ShellRunner.run(
            executable: "/usr/bin/sqlite3",
            arguments: ["-batch", "-cmd", ".timeout 5000", dbPath, "DELETE FROM LSQuarantineEvent WHERE \(prunePredicate); VACUUM;"],
            timeoutSeconds: 15
        )
        if delRes.exitCode == 0 {
            return .succeeded("Cleared \(count) old quarantine record(s)")
        }
        if isSQLitePermissionError(delRes.stderr) {
            return .skipped("Skipped (permission required)")
        }
        return .failed("Failed to clear quarantine log")
    }

    // 17. launch_agents_cleanup (Read-only advisory)
    private static func runLaunchAgentsAudit() -> OptimizeTaskStatus {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let dir = "\(home)/Library/LaunchAgents"
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(atPath: dir) else {
            return .succeeded("All LaunchAgents valid")
        }

        var broken: [String] = []
        for name in entries where name.hasSuffix(".plist") {
            let path = "\(dir)/\(name)"
            guard let info = lstatInfo(atPath: path),
                  info.isRegularFile,
                  !info.isSymlink,
                  info.size > 0,
                  let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
                  let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] else {
                continue
            }

            let executable: String?
            if let prog = plist["Program"] as? String, !prog.isEmpty {
                executable = prog
            } else if let args = plist["ProgramArguments"] as? [String], let first = args.first, !first.isEmpty {
                executable = first
            } else {
                executable = nil
            }

            guard let execPath = executable,
                  execPath.hasPrefix("/"),
                  !execPath.hasPrefix("/Volumes/") else { continue }

            if !fm.fileExists(atPath: execPath) {
                broken.append(name)
            }
        }

        if broken.isEmpty {
            return .succeeded("All LaunchAgents valid")
        }
        if broken.count == 1 {
            return .skipped("1 broken agent (\(broken[0])) — advisory")
        }
        return .skipped("\(broken.count) broken agent(s) — advisory")
    }

    // 18. notification_cleanup
    private static func runNotificationCleanup(dryRun: Bool) async -> OptimizeTaskStatus {
        guard let dbPath = resolveNotificationDBPath() else {
            return .skipped("Notification database not found")
        }
        guard let info = lstatInfo(atPath: dbPath), info.isRegularFile, !info.isSymlink else {
            return .skipped("Notification database not found")
        }
        if info.size < notificationMinBytes {
            return .succeeded("Notification DB compact (\(ByteFormatter.format(info.size)))")
        }

        switch checkSQLiteHeader(atPath: dbPath) {
        case .valid:
            break
        case .permissionDenied:
            return .skipped("Skipped (Full Disk Access required)")
        case .invalid:
            return .skipped("Notification database unreadable")
        }

        if dryRun {
            return .succeeded("Would prune old records (\(ByteFormatter.format(info.size)))")
        }

        let res = await ShellRunner.run(
            executable: "/usr/bin/sqlite3",
            arguments: [
                "-batch", "-cmd", ".timeout 5000", dbPath,
                "DELETE FROM record WHERE delivered_date < (strftime('%s','now','-30 days') - 978307200); VACUUM;"
            ],
            timeoutSeconds: 30
        )
        if res.exitCode != 0 {
            return isSQLitePermissionError(res.stderr)
                ? .skipped("Skipped (Full Disk Access required)")
                : .failed("Failed to prune notification DB")
        }

        _ = await ShellRunner.run(
            executable: "/bin/launchctl",
            arguments: ["kill", "SIGTERM", "gui/\(getuid())/com.apple.notificationcenterui.agent"],
            timeoutSeconds: 5
        )

        let afterSize = lstatInfo(atPath: dbPath)?.size ?? info.size
        let saved = max(0, info.size - afterSize)
        return saved > 0
            ? .succeeded("Pruned notifications (\(ByteFormatter.format(saved)) saved)")
            : .succeeded("Pruned notification records")
    }

    // 19. coreduet_cleanup
    private static func runCoreDuetCleanup(dryRun: Bool) async -> OptimizeTaskStatus {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let base = "\(home)/Library/Application Support/Knowledge/knowledgeC.db"
        guard let dbInfo = lstatInfo(atPath: base), dbInfo.isRegularFile, !dbInfo.isSymlink else {
            return .skipped("Knowledge database not found")
        }

        let combinedBefore = combinedFileSizes([base, "\(base)-wal", "\(base)-shm"])
        if combinedBefore < coreDuetMinBytes {
            return .succeeded("Knowledge DB compact (\(ByteFormatter.format(combinedBefore)))")
        }

        switch checkSQLiteHeader(atPath: base) {
        case .valid:
            break
        case .permissionDenied:
            return .skipped("Skipped (Full Disk Access required)")
        case .invalid:
            return .skipped("Knowledge database unreadable")
        }

        if dryRun {
            return .succeeded("Would prune usage data (\(ByteFormatter.format(combinedBefore)))")
        }

        let res = await ShellRunner.run(
            executable: "/usr/bin/sqlite3",
            arguments: [
                "-batch", "-cmd", ".timeout 5000", base,
                "DELETE FROM ZOBJECT WHERE ZCREATIONDATE < (strftime('%s','now','-90 days') - 978307200); VACUUM;"
            ],
            timeoutSeconds: 30
        )
        if res.exitCode != 0 {
            return isSQLitePermissionError(res.stderr)
                ? .skipped("Skipped (Full Disk Access required)")
                : .failed("Failed to prune Knowledge DB")
        }

        // Never unlink -wal or -shm files.
        let combinedAfter = combinedFileSizes([base, "\(base)-wal", "\(base)-shm"])
        let saved = max(0, combinedBefore - combinedAfter)
        return saved > 0
            ? .succeeded("Pruned usage data (\(ByteFormatter.format(saved)) saved)")
            : .succeeded("Pruned old usage records")
    }

    // MARK: - Single Batched Privileged Execution

    private static func executePrivilegedBatch(_ actions: [PrivilegedAction]) async -> [String: OptimizeTaskStatus] {
        var outcomes: [String: OptimizeTaskStatus] = [:]
        var segments: [String] = []
        for action in actions {
            segments.append("{ \(action.shellCommand); } >/dev/null 2>&1; _rc=$?; echo; echo MIRIX_OPT:\(action.actionKey):$_rc")
        }
        let joinedCommand = segments.joined(separator: "; ")

        guard let escapedCommand = appleScriptEscape(joinedCommand) else {
            for action in actions {
                outcomes[action.actionKey] = .failed("Rejected unsafe command characters")
            }
            return outcomes
        }

        let script = "do shell script \"\(escapedCommand)\" with administrator privileges"
        let res = await ShellRunner.run(
            executable: "/usr/bin/osascript",
            arguments: ["-e", script],
            timeoutSeconds: 240
        )

        var returnCodes: [String: Int] = [:]
        for line in res.stdout.components(separatedBy: CharacterSet(charactersIn: "\r\n")) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("MIRIX_OPT:") else { continue }
            let parts = trimmed.split(separator: ":", omittingEmptySubsequences: false)
            if parts.count == 3, let rc = Int(parts[2]) {
                returnCodes[String(parts[1])] = rc
            }
        }

        let isCancelled = res.stderr.contains("-128")
            || res.stderr.localizedCaseInsensitiveContains("user canceled")
            || res.stderr.localizedCaseInsensitiveContains("cancelled")
            || res.stderr.localizedCaseInsensitiveContains("canceled")
        let isTimedOut = !isCancelled && (
            res.stderr.localizedCaseInsensitiveContains("timed out")
                || res.stderr.localizedCaseInsensitiveContains("timeout")
                || res.stderr.contains("-1712")
        )

        for action in actions {
            if let rc = returnCodes[action.actionKey] {
                outcomes[action.actionKey] = rc == 0
                    ? .succeeded(action.successDetail)
                    : .failed("Exit code \(rc)")
            } else if res.exitCode == 0 {
                outcomes[action.actionKey] = .failed("Did not complete")
            } else if isCancelled {
                outcomes[action.actionKey] = .skipped("Admin authorization cancelled")
            } else if isTimedOut {
                outcomes[action.actionKey] = .failed("Timed out, result unknown")
            } else {
                outcomes[action.actionKey] = .failed("Administrator command failed")
            }
        }
        return outcomes
    }

    // MARK: - Helpers

    private static func buildSummary(for results: [OptimizeTaskItem], dryRun: Bool) -> String {
        var succeeded = 0
        var skipped = 0
        var failed = 0
        for item in results {
            switch item.status {
            case .succeeded: succeeded += 1
            case .skipped: skipped += 1
            case .failed: failed += 1
            case .pending, .running: break
            }
        }
        if dryRun {
            return "\(succeeded) ready, \(skipped) skipped"
        }
        if failed > 0 {
            return "\(succeeded) applied, \(skipped) skipped, \(failed) failed"
        }
        return "\(succeeded) applied, \(skipped) skipped"
    }

    private struct LStatInfo {
        let isSymlink: Bool
        let isRegularFile: Bool
        let uid: uid_t
        let size: Int64
        let mtime: TimeInterval
    }

    private static func lstatInfo(atPath path: String) -> LStatInfo? {
        var st = stat()
        guard lstat(path, &st) == 0 else { return nil }
        let fileType = st.st_mode & S_IFMT
        return LStatInfo(
            isSymlink: fileType == S_IFLNK,
            isRegularFile: fileType == S_IFREG,
            uid: st.st_uid,
            size: Int64(st.st_size),
            mtime: TimeInterval(st.st_mtimespec.tv_sec) + TimeInterval(st.st_mtimespec.tv_nsec) / 1_000_000_000.0
        )
    }

    private static func combinedFileSizes(_ paths: [String]) -> Int64 {
        var total: Int64 = 0
        for path in paths {
            guard let info = lstatInfo(atPath: path), info.isRegularFile, !info.isSymlink else { continue }
            total += info.size
        }
        return total
    }

    private static func isSQLiteSidecar(_ name: String) -> Bool {
        name.hasSuffix("-wal") || name.hasSuffix("-shm") || name.hasSuffix("-journal")
    }

    private enum HeaderCheck {
        case valid
        case permissionDenied
        case invalid
    }

    private static func checkSQLiteHeader(atPath path: String) -> HeaderCheck {
        let fd = open(path, O_RDONLY | O_NOFOLLOW)
        if fd < 0 {
            return (errno == EPERM || errno == EACCES) ? .permissionDenied : .invalid
        }
        defer { close(fd) }
        var buf = [UInt8](repeating: 0, count: 16)
        let n = read(fd, &buf, 16)
        if n != 16 {
            return .invalid
        }
        return Data(buf) == sqliteMagic ? .valid : .invalid
    }

    private static func isSQLitePermissionError(_ stderr: String) -> Bool {
        let low = stderr.lowercased()
        return low.contains("authorization denied")
            || low.contains("permission denied")
            || low.contains("operation not permitted")
            || low.contains("unable to open database")
    }

    private static func cfValueIsTruthy(_ value: CFPropertyList?) -> Bool {
        guard let value else { return false }
        let typeID = CFGetTypeID(value)
        if typeID == CFBooleanGetTypeID() {
            return CFBooleanGetValue((value as! CFBoolean))
        }
        if typeID == CFNumberGetTypeID() {
            var intVal: Int64 = 0
            if CFNumberGetValue((value as! CFNumber), .sInt64Type, &intVal) {
                return intVal != 0
            }
            return false
        }
        if typeID == CFStringGetTypeID() {
            let s = (value as! String).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return s == "true" || s == "yes" || s == "1"
        }
        return false
    }

    private static func runningBundleIDs() async -> Set<String> {
        await MainActor.run {
            Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleIdentifier?.lowercased() })
        }
    }

    private static func enclosingAppBundlePath(for execPath: String) -> String? {
        guard execPath.hasPrefix("/") else { return nil }
        let parts = execPath.split(separator: "/", omittingEmptySubsequences: true)
        var built = ""
        for part in parts {
            built += "/\(part)"
            if part.lowercased().hasSuffix(".app") {
                return built
            }
        }
        return nil
    }

    private static func checkVPNState() async -> VPNState {
        let scutilRes = await ShellRunner.run(executable: "/usr/sbin/scutil", arguments: ["--nc", "list"], timeoutSeconds: 5)
        if scutilRes.exitCode != 0 {
            return .unknown
        }
        for line in scutilRes.stdout.components(separatedBy: .newlines) {
            if line.range(of: #"^\*\s+\(Connected\)"#, options: .regularExpression) != nil {
                return .active
            }
        }

        let routeRes = await ShellRunner.run(executable: "/sbin/route", arguments: ["-n", "get", "default"], timeoutSeconds: 5)
        if routeRes.exitCode != 0 {
            return routeRes.stderr == "Timed out" ? .unknown : .inactive
        }
        for line in routeRes.stdout.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("interface:") else { continue }
            let iface = trimmed.dropFirst("interface:".count).trimmingCharacters(in: .whitespaces)
            if iface.range(of: #"^utun[0-9]+$"#, options: .regularExpression) != nil {
                return .active
            }
        }
        return .inactive
    }

    private static func readMDNSResponderLabel() -> String {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: mDNSResponderPlistPath)),
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              let label = plist["Label"] as? String,
              allowedMDNSResponderLabels.contains(label) else {
            return "com.apple.mDNSResponder"
        }
        return label
    }

    private static func canResolveHostname(_ host: String, timeoutSeconds: Double) async -> DNSProbeResult {
        await withCheckedContinuation { continuation in
            let lock = NSLock()
            var finished = false
            let finish: (DNSProbeResult) -> Void = { result in
                lock.lock()
                defer { lock.unlock() }
                guard !finished else { return }
                finished = true
                continuation.resume(returning: result)
            }

            let timer = DispatchSource.makeTimerSource(queue: .global())
            timer.schedule(deadline: .now() + timeoutSeconds)
            timer.setEventHandler { finish(.timedOut) }
            timer.resume()

            DispatchQueue.global(qos: .userInitiated).async {
                var hints = addrinfo()
                hints.ai_family = AF_UNSPEC
                hints.ai_socktype = SOCK_STREAM
                var res: UnsafeMutablePointer<addrinfo>?
                let status = getaddrinfo(host, nil, &hints, &res)
                if let res { freeaddrinfo(res) }
                timer.cancel()
                finish(status == 0 ? .resolved : .failed)
            }
        }
    }

    private static func runSpotlightProbe() async -> (exitCode: Int32, elapsed: Double, timedOut: Bool) {
        let timeout = 3.5
        let start = CFAbsoluteTimeGetCurrent()
        let res = await ShellRunner.run(
            executable: "/usr/bin/mdfind",
            arguments: ["kMDItemFSName == 'Applications'"],
            timeoutSeconds: timeout
        )
        let elapsed = CFAbsoluteTimeGetCurrent() - start
        let timedOut = (res.stderr == "Timed out" || elapsed >= timeout)
        return (res.exitCode, elapsed, timedOut)
    }

    private static func collectInstalledBundleIDs() -> Set<String> {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let roots = ["/Applications", "/System/Applications", "\(home)/Applications"]
        let fm = FileManager.default
        var ids = Set<String>()

        func inspectDir(_ dir: String, depth: Int) {
            guard depth <= 2, let entries = try? fm.contentsOfDirectory(atPath: dir) else { return }
            for name in entries {
                let path = "\(dir)/\(name)"
                if name.hasSuffix(".app") {
                    let infoPath = "\(path)/Contents/Info.plist"
                    if let data = try? Data(contentsOf: URL(fileURLWithPath: infoPath)),
                       let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
                       let bundleID = plist["CFBundleIdentifier"] as? String,
                       !bundleID.isEmpty {
                        ids.insert(bundleID.lowercased())
                    }
                } else if depth < 2, let info = lstatInfo(atPath: path), !info.isSymlink {
                    var isDir: ObjCBool = false
                    if fm.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue {
                        inspectDir(path, depth: depth + 1)
                    }
                }
            }
        }

        for root in roots {
            inspectDir(root, depth: 0)
        }
        return ids
    }

    private static func isCandidateReverseDNSRule(_ rule: String) -> Bool {
        let lower = rule.lowercased()
        if lower.hasPrefix("system.") || lower.hasPrefix("com.apple.") { return false }
        guard rule.contains(".") else { return false }
        guard let first = rule.split(separator: ".").first, !first.isEmpty else { return false }
        guard first.range(of: #"^[a-z0-9-]+$"#, options: .regularExpression) != nil else { return false }
        return rule.range(of: #"^[a-z0-9-]+(\.[A-Za-z0-9_-]+)+$"#, options: .regularExpression) != nil
    }

    private static func resolveNotificationDBPath() -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let primary = "\(home)/Library/Group Containers/group.com.apple.usernoted/db2/db"
        if FileManager.default.fileExists(atPath: primary) {
            return primary
        }
        if let darwinUserDir = darwinUserDirectory() {
            let fallback = (darwinUserDir as NSString).appendingPathComponent("com.apple.notificationcenter/db2/db")
            if FileManager.default.fileExists(atPath: fallback) {
                return fallback
            }
        }
        return nil
    }

    private static func darwinUserDirectory() -> String? {
        let len = confstr(_CS_DARWIN_USER_DIR, nil, 0)
        guard len > 0 else { return nil }
        var buf = [CChar](repeating: 0, count: len)
        guard confstr(_CS_DARWIN_USER_DIR, &buf, buf.count) > 0 else { return nil }
        return String(cString: buf)
    }

    private static func shellSingleQuote(_ value: String) -> String? {
        if value.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F || CharacterSet.newlines.contains($0) }) {
            return nil
        }
        return "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func appleScriptEscape(_ value: String) -> String? {
        if value.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F || CharacterSet.newlines.contains($0) }) {
            return nil
        }
        return value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }
}
