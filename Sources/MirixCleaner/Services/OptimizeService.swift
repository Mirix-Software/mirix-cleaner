import Foundation

final class OptimizeService: @unchecked Sendable {
    private var caffeinateProcess: Process?
    private let lock = NSLock()

    static func defaultTasks() -> [OptimizeTaskItem] {
        [
            OptimizeTaskItem(id: "Finder Cache Refresh", actionKey: "cache_refresh", title: "Finder Cache Refresh", subtitle: "Refresh QuickLook thumbnails & icon services cache", iconName: "sparkles.rectangle.stack", requiresAdmin: false),
            OptimizeTaskItem(id: "App State Cleanup", actionKey: "saved_state_cleanup", title: "App State Cleanup", subtitle: "Remove old saved application states (30+ days)", iconName: "macwindow.on.rectangle", requiresAdmin: false),
            OptimizeTaskItem(id: "Broken Config Repair", actionKey: "fix_broken_configs", title: "Broken Config Repair", subtitle: "Audit and fix corrupted preferences plist files", iconName: "wrench.and.screwdriver", requiresAdmin: false),
            OptimizeTaskItem(id: "Network Cache Refresh", actionKey: "network_optimization", title: "Network Cache Refresh", subtitle: "Refresh macOS DNS resolver cache (auto-skips active VPN)", iconName: "network", requiresAdmin: false),
            OptimizeTaskItem(id: "Database Optimization", actionKey: "sqlite_vacuum", title: "Database Optimization", subtitle: "Vacuum SQLite databases for Mail, Safari & Messages", iconName: "cylinder.split.1x2", requiresAdmin: false),
            OptimizeTaskItem(id: "Prevent Finder .DS_Store", actionKey: "prevent_network_dsstore", title: "Prevent Finder .DS_Store", subtitle: "Stop Finder writing .DS_Store on network & USB volumes", iconName: "externaldrive.badge.checkmark", requiresAdmin: false),
            OptimizeTaskItem(id: "Spotlight Optimization", actionKey: "spotlight_index_optimize", title: "Spotlight Optimization", subtitle: "Check Spotlight index health and prune orphan rules", iconName: "magnifyingglass", requiresAdmin: false),
            OptimizeTaskItem(id: "Shared File Lists", actionKey: "shared_file_list_repair", title: "Shared File Lists", subtitle: "Repair corrupted Finder favorites and recent documents", iconName: "list.bullet.rectangle", requiresAdmin: false),
            OptimizeTaskItem(id: "Login Items", actionKey: "login_items_audit", title: "Login Items & Launch Agents", subtitle: "Audit login items and broken LaunchAgents", iconName: "bolt.shield", requiresAdmin: false),
            OptimizeTaskItem(id: "Notifications", actionKey: "notification_cleanup", title: "Notifications & Usage Data", subtitle: "Check delivered notification and usage tracking databases", iconName: "bell.badge", requiresAdmin: false)
        ]
    }

    /// Runs `mo optimize` (or `mo optimize --dry-run` for preview), streaming live `➤ Section` progress
    /// and returning parsed real results for every Mole optimization section.
    func runMoOptimize(
        dryRun: Bool,
        onSectionStart: @escaping @Sendable (String, Int) -> Void
    ) async -> (tasks: [OptimizeTaskItem], summary: String) {
        guard let mo = ShellRunner.moPath else {
            return (Self.defaultTasks(), "Mole CLI not found")
        }

        let output = await withCheckedContinuation { (continuation: CheckedContinuation<String, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: mo)
                proc.arguments = dryRun ? ["optimize", "--dry-run"] : ["optimize"]

                proc.environment = ShellRunner.subprocessEnvironment(extra: ["TERM": "dumb"])

                let pipe = Pipe()
                proc.standardInput = FileHandle.nullDevice
                proc.standardOutput = pipe
                proc.standardError = pipe

                let lock = NSLock()
                let eofGroup = DispatchGroup()
                eofGroup.enter()
                var eofSignaled = false
                var collected = Data()
                var lineBuf = Data()
                var stepCount = 0

                let signalEOF: () -> Void = {
                    let shouldLeave: Bool = lock.withLock {
                        if eofSignaled { return false }
                        eofSignaled = true
                        return true
                    }
                    if shouldLeave { eofGroup.leave() }
                }

                let timer = DispatchSource.makeTimerSource(queue: .global())
                timer.schedule(deadline: .now() + 300)
                timer.setEventHandler {
                    if proc.isRunning { proc.terminate() }
                }
                timer.resume()

                pipe.fileHandleForReading.readabilityHandler = { handle in
                    let chunk = handle.availableData
                    if chunk.isEmpty {
                        handle.readabilityHandler = nil
                        signalEOF()
                        return
                    }
                    var sections: [(String, Int)] = []
                    lock.lock()
                    collected.append(chunk)
                    lineBuf.append(chunk)
                    while let nl = lineBuf.firstIndex(of: 0x0A) {
                        let lineData = lineBuf.subdata(in: 0..<nl)
                        lineBuf.removeSubrange(0...nl)
                        let line = ShellRunner.stripANSI(String(decoding: lineData, as: UTF8.self))
                        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                        if trimmed.hasPrefix("➤ ") {
                            stepCount += 1
                            let title = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                            sections.append((title, stepCount))
                        }
                    }
                    lock.unlock()
                    for (title, step) in sections {
                        onSectionStart(title, step)
                    }
                }

                do {
                    try proc.run()
                    proc.waitUntilExit()
                    eofGroup.wait()
                    timer.cancel()
                    pipe.fileHandleForReading.readabilityHandler = nil
                    let text: String = lock.withLock {
                        ShellRunner.stripANSI(String(decoding: collected, as: UTF8.self))
                    }
                    continuation.resume(returning: text)
                } catch {
                    pipe.fileHandleForReading.readabilityHandler = nil
                    signalEOF()
                    timer.cancel()
                    continuation.resume(returning: "")
                }
            }
        }

        return parseOptimizeOutput(output)
    }

    private func parseOptimizeOutput(_ output: String) -> (tasks: [OptimizeTaskItem], summary: String) {
        var parsed: [OptimizeTaskItem] = []
        var currentTitle: String? = nil
        var currentLines: [String] = []
        var warningLine: String? = nil
        var skippedLine: String? = nil
        var summaryLine = "All macOS maintenance checks completed"

        func flushCurrent() {
            guard let title = currentTitle else { return }
            let detail = currentLines.first ?? "Completed"
            let status: OptimizeTaskStatus
            if let warn = warningLine {
                status = .failed(warn)
            } else if let skipped = skippedLine {
                status = .skipped(skipped)
            } else if detail.localizedCaseInsensitiveContains("skipped") || detail.localizedCaseInsensitiveContains("unavailable") {
                status = .skipped(detail)
            } else {
                status = .succeeded(detail)
            }
            parsed.append(OptimizeTaskItem(
                id: title,
                actionKey: title.lowercased().replacingOccurrences(of: " ", with: "_"),
                title: title,
                subtitle: currentLines.joined(separator: " · "),
                iconName: iconForSection(title),
                requiresAdmin: false,
                isSelected: true,
                status: status
            ))
            currentTitle = nil
            currentLines = []
            warningLine = nil
            skippedLine = nil
        }

        for raw in output.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if line.hasPrefix("===") {
                flushCurrent()
                continue
            }
            if line.hasPrefix("➤ ") {
                flushCurrent()
                currentTitle = String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                continue
            }
            if currentTitle != nil {
                if line.hasPrefix("○ ") || line.hasPrefix("✓ ") {
                    currentLines.append(String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces))
                } else if line.hasPrefix("- ") {
                    let msg = String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                    if !msg.isEmpty {
                        currentLines.append(msg)
                        if skippedLine == nil { skippedLine = msg }
                    }
                } else if line.hasPrefix("◎ ") || line.hasPrefix("⚠ ") {
                    let msg = String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                    if !msg.isEmpty {
                        currentLines.append(msg)
                        if warningLine == nil { warningLine = msg }
                    }
                }
            } else {
                if line.contains("optimizations") || line.contains("unchanged") || line.contains("applied") {
                    summaryLine = line
                }
            }
        }
        flushCurrent()

        return (parsed.isEmpty ? Self.defaultTasks() : parsed, summaryLine)
    }

    private func iconForSection(_ title: String) -> String {
        let low = title.lowercased()
        if low.contains("finder") { return "sparkles.rectangle.stack" }
        if low.contains("state") { return "macwindow.on.rectangle" }
        if low.contains("config") { return "wrench.and.screwdriver" }
        if low.contains("network") { return "network" }
        if low.contains("database") { return "cylinder.split.1x2" }
        if low.contains("ds_store") { return "externaldrive.badge.checkmark" }
        if low.contains("spotlight") { return "magnifyingglass" }
        if low.contains("permission") { return "lock.shield" }
        if low.contains("disk") { return "internaldrive" }
        if low.contains("login") || low.contains("launch") { return "bolt.shield" }
        if low.contains("notification") { return "bell.badge" }
        return "checkmark.seal"
    }

    func setKeepAwake(_ enabled: Bool) {
        lock.lock()
        defer { lock.unlock() }
        if enabled {
            if caffeinateProcess?.isRunning == true { return }
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/caffeinate")
            proc.arguments = ["-d", "-i"]
            do {
                try proc.run()
                caffeinateProcess = proc
            } catch {
                caffeinateProcess = nil
            }
        } else {
            if let proc = caffeinateProcess, proc.isRunning {
                proc.terminate()
            }
            caffeinateProcess = nil
        }
    }

    func cleanup() {
        setKeepAwake(false)
    }
}
