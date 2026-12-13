import Foundation

final class CleanService: @unchecked Sendable {
    private let fm = FileManager.default
    private var home: String { fm.homeDirectoryForCurrentUser.path }

    /// Primary deep scan powered directly by `mo clean --dry-run` + `~/.config/mole/clean-list.txt`,
    /// supplemented with installers and Trash so every reviewable item has exact paths and sizes.
    func scanAllCategories(
        onProgress: @escaping @Sendable (String, Int64, Int) -> Void
    ) async -> [CleanCategory] {
        var categories: [CleanCategory] = []

        if let mo = ShellRunner.moPath {
            let moOutput = await runMoCleanDryRun(moPath: mo, onSection: { section in
                onProgress(section, 0, 0)
            })

            let parsed = await Task.detached(priority: .userInitiated) {
                self.parseMoCleanOutput(stdout: moOutput)
            }.value
            categories.append(contentsOf: parsed)
        }

        // Supplement with Downloads installers and Trash (not included in clean-list.txt)
        let extras = await Task.detached(priority: .userInitiated) { () -> [CleanCategory] in
            var extraCats: [CleanCategory] = []

            let installers = self.scanInstallers()
            if !installers.isEmpty {
                extraCats.append(CleanCategory(
                    id: "installers",
                    title: "Installers & Disk Images",
                    subtitle: "Downloaded .dmg and .pkg installers sitting in Downloads",
                    safetyNote: "Moved to Trash for safe recovery",
                    iconName: "opticaldiscdrive",
                    items: installers
                ))
            }

            let trashItems = self.scanTrash()
            if !trashItems.isEmpty {
                extraCats.append(CleanCategory(
                    id: "trash",
                    title: "Trash",
                    subtitle: "Items currently waiting in ~/.Trash",
                    safetyNote: "Permanently emptied when cleaned",
                    iconName: "trash",
                    items: trashItems
                ))
            }
            return extraCats
        }.value

        categories.append(contentsOf: extras)

        // Fallback if `mo` wasn't installed or produced nothing
        if categories.isEmpty {
            categories = await fallbackNativeScan(onProgress: onProgress)
        }

        let sorted = categories.sorted { $0.totalBytes > $1.totalBytes }
        let totalB = sorted.reduce(0) { $0 + $1.totalBytes }
        let totalN = sorted.reduce(0) { $0 + $1.items.count }
        onProgress("Scan complete", totalB, totalN)
        return sorted
    }

    private func runMoCleanDryRun(
        moPath: String,
        onSection: @escaping @Sendable (String) -> Void
    ) async -> String {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: moPath)
                proc.arguments = ["clean", "--dry-run"]

                var env = ProcessInfo.processInfo.environment
                env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
                env["NO_COLOR"] = "1"
                env["TERM"] = "dumb"
                proc.environment = env

                let outPipe = Pipe()
                proc.standardOutput = outPipe
                proc.standardError = outPipe

                let lock = NSLock()
                var collected = Data()
                var lineBuf = Data()

                outPipe.fileHandleForReading.readabilityHandler = { handle in
                    let chunk = handle.availableData
                    guard !chunk.isEmpty else { return }
                    lock.lock()
                    collected.append(chunk)
                    lineBuf.append(chunk)
                    while let nl = lineBuf.firstIndex(of: 0x0A) {
                        let lineData = lineBuf.subdata(in: 0..<nl)
                        lineBuf.removeSubrange(0...nl)
                        if let line = String(data: lineData, encoding: .utf8) {
                            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                            if trimmed.hasPrefix("➤ ") {
                                let name = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                                onSection(name)
                            }
                        }
                    }
                    lock.unlock()
                }

                do {
                    try proc.run()
                    proc.waitUntilExit()
                    outPipe.fileHandleForReading.readabilityHandler = nil
                    let tail = outPipe.fileHandleForReading.readDataToEndOfFile()
                    lock.lock()
                    collected.append(tail)
                    let text = String(data: collected, encoding: .utf8) ?? ""
                    lock.unlock()
                    continuation.resume(returning: text)
                } catch {
                    continuation.resume(returning: "")
                }
            }
        }
    }

    /// Parses `~/.config/mole/clean-list.txt` plus reviewable `⊙` / `◎` findings from `mo clean --dry-run` stdout.
    private func parseMoCleanOutput(stdout: String) -> [CleanCategory] {
        var sectionItems: [String: [CleanItem]] = [:]
        var sectionOrder: [String] = []
        var seenPaths = Set<String>()

        func ensureSection(_ name: String) {
            if sectionItems[name] == nil {
                sectionItems[name] = []
                sectionOrder.append(name)
            }
        }

        // 1. Parse exact file list generated by `mo clean --dry-run`
        let listPath = "\(home)/.config/mole/clean-list.txt"
        if let content = try? String(contentsOfFile: listPath, encoding: .utf8) {
            var currentSection = "User essentials"
            for rawLine in content.components(separatedBy: .newlines) {
                let line = rawLine.trimmingCharacters(in: .whitespaces)
                if line.isEmpty || line.hasPrefix("#") { continue }
                if line.hasPrefix("=== ") && line.hasSuffix(" ===") {
                    currentSection = String(line.dropFirst(4).dropLast(4))
                    ensureSection(currentSection)
                    continue
                }

                // Format: /path/to/item  # 52.8MB[, counted under ...]
                guard let hashRange = line.range(of: "  # ") else { continue }
                let path = String(line[..<hashRange.lowerBound]).trimmingCharacters(in: .whitespaces)
                let meta = String(line[hashRange.upperBound...]).trimmingCharacters(in: .whitespaces)

                // Avoid double-counting children already counted under their parent folder
                if meta.contains("counted under") { continue }
                guard !seenPaths.contains(path), fm.fileExists(atPath: path) else { continue }
                seenPaths.insert(path)

                let sizeToken = meta.components(separatedBy: ",").first?.trimmingCharacters(in: .whitespaces) ?? "0B"
                let bytes = parseHumanBytes(sizeToken)
                guard bytes > 0 else { continue }

                ensureSection(currentSection)
                let name = (path as NSString).lastPathComponent
                sectionItems[currentSection]?.append(CleanItem(
                    name: name,
                    path: path,
                    sizeBytes: bytes,
                    detail: ShellRunner.displayPath(path),
                    isSelected: true
                ))
            }
        }

        // 2. Parse stdout for `⊙` Large files, `◎` App leftovers, and `○ ... would clean` developer caches
        var currentStdoutSection = ""
        for rawLine in stdout.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("➤ ") {
                currentStdoutSection = String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                continue
            }

            // Reviewable items with explicit paths: `⊙ Gradle caches · 2.04GB · ~/.gradle/caches`
            if line.hasPrefix("⊙ ") || line.hasPrefix("◎ ") {
                let body = String(line.dropFirst(2))
                let parts = body.components(separatedBy: " · ").map { $0.trimmingCharacters(in: .whitespaces) }
                guard !parts.isEmpty else { continue }

                if let pathPart = parts.first(where: { $0.hasPrefix("~/") || $0.hasPrefix("/") }) {
                    let expanded = pathPart.hasPrefix("~/")
                        ? home + String(pathPart.dropFirst(1))
                        : pathPart
                    guard !seenPaths.contains(expanded), fm.fileExists(atPath: expanded) else { continue }
                    seenPaths.insert(expanded)

                    let parsedBytes = parts.compactMap { parseHumanBytesIfValid($0) }.first
                    let bytes = parsedBytes ?? ShellRunner.deepSize(atPath: expanded)
                    guard bytes > 0 else { continue }

                    let secName = currentStdoutSection.isEmpty ? "Large files" : currentStdoutSection
                    ensureSection(secName)
                    sectionItems[secName]?.append(CleanItem(
                        name: parts[0],
                        path: expanded,
                        sizeBytes: bytes,
                        detail: pathPart,
                        isSelected: false // Reviewable items default unchecked for safety
                    ))
                }
            }
        }

        // 3. Also check major `would clean` dev caches reported by `mo` (Homebrew, Go, Cargo, uv, pip)
        let devWellKnown: [(name: String, path: String)] = [
            ("Homebrew Download Cache", "\(home)/Library/Caches/Homebrew"),
            ("Go Build Cache", "\(home)/Library/Caches/go-build"),
            ("uv Python Cache", "\(home)/.cache/uv"),
            ("pip Cache", "\(home)/Library/Caches/pip"),
            ("Xcode DerivedData", "\(home)/Library/Developer/Xcode/DerivedData")
        ]
        for target in devWellKnown where !seenPaths.contains(target.path) && fm.fileExists(atPath: target.path) {
            let bytes = ShellRunner.deepSize(atPath: target.path)
            if bytes >= 5_000_000 {
                seenPaths.insert(target.path)
                ensureSection("Developer tools")
                sectionItems["Developer tools"]?.append(CleanItem(
                    name: target.name,
                    path: target.path,
                    sizeBytes: bytes,
                    detail: ShellRunner.displayPath(target.path),
                    isSelected: true
                ))
            }
        }

        var result: [CleanCategory] = []
        for secName in sectionOrder {
            guard let items = sectionItems[secName], !items.isEmpty else { continue }
            let sortedItems = items.sorted { $0.sizeBytes > $1.sizeBytes }
            let meta = categoryMetadata(for: secName)
            result.append(CleanCategory(
                id: "mo_\(secName.lowercased().replacingOccurrences(of: " ", with: "_"))",
                title: secName,
                subtitle: meta.subtitle,
                safetyNote: meta.safetyNote,
                iconName: meta.icon,
                items: sortedItems
            ))
        }
        return result
    }

    private func categoryMetadata(for section: String) -> (subtitle: String, safetyNote: String, icon: String) {
        switch section.lowercased() {
        case "user essentials":
            return ("User app caches and rotated diagnostic logs detected by Mole CLI", "Rebuilt automatically after removal", "archivebox")
        case "app caches":
            return ("System helper caches, map tiles and app container temp files", "Rebuilt automatically after removal", "square.stack.3d.up")
        case "browsers":
            return ("Temporary web caches keeping cookies, history and sign-ins safe", "Keeps logins and history intact", "globe")
        case "developer tools":
            return ("Package manager, compiler and build caches (npm, Clang, Go, Homebrew, uv)", "Rebuilt automatically on next build", "hammer")
        case "large files":
            return ("Heavy caches and archives flagged by Mole for manual review", "Review each item before removing", "externaldrive")
        case "app leftovers":
            return ("Stale login agents and residual folders from removed apps", "Review before removing", "tray.2")
        default:
            return ("Detected by Mole CLI deep scanner", "Review items before cleaning", "sparkles")
        }
    }

    private func parseHumanBytes(_ raw: String) -> Int64 {
        parseHumanBytesIfValid(raw) ?? 0
    }

    private func parseHumanBytesIfValid(_ raw: String) -> Int64? {
        let s = raw.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "+", with: "")
        let units: [(String, Double)] = [
            ("TB", 1_000_000_000_000),
            ("GB", 1_000_000_000),
            ("MB", 1_000_000),
            ("KB", 1_000),
            ("B", 1)
        ]
        for (suffix, mult) in units {
            if s.uppercased().hasSuffix(suffix) {
                let numStr = String(s.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
                if let val = Double(numStr) {
                    return Int64(val * mult)
                }
            }
        }
        return nil
    }

    func scanAICleanup(olderThanDays: Int) async -> (toolCount: Int, groups: [AICleanupGroup]) {
        await Task.detached(priority: .userInitiated) {
            var detectedTools = Set<String>()
            var cacheEntries: [AICleanupEntry] = []
            var oldSessionEntries: [AICleanupEntry] = []
            var worktreeEntries: [AICleanupEntry] = []
            var orphanedSessionEntries: [AICleanupEntry] = []
            var unusedToolGroups: [AICleanupGroup] = []

            let now = Date()

            let aiCacheTargets: [(tool: String, label: String, path: String)] = [
                ("Claude", "Claude Desktop Cache", "\(self.home)/Library/Application Support/Claude/Cache"),
                ("Claude", "Claude Code Cache", "\(self.home)/Library/Application Support/Claude/Code Cache"),
                ("Claude", "Claude GPU Cache", "\(self.home)/Library/Application Support/Claude/GPUCache"),
                ("Claude Code", "Claude CLI Debug Logs", "\(self.home)/.claude/debug"),
                ("Claude Code", "Claude CLI File History", "\(self.home)/.claude/file-history"),
                ("Cursor", "Cursor Cache", "\(self.home)/Library/Application Support/Cursor/Cache"),
                ("Cursor", "Cursor Cached Data", "\(self.home)/Library/Application Support/Cursor/CachedData"),
                ("Cursor", "Cursor Code Cache", "\(self.home)/Library/Application Support/Cursor/Code Cache"),
                ("Cursor", "Cursor GPU Cache", "\(self.home)/Library/Application Support/Cursor/GPUCache"),
                ("Cursor", "Cursor Logs", "\(self.home)/Library/Application Support/Cursor/logs"),
                ("Antigravity", "Antigravity Cache", "\(self.home)/Library/Application Support/Antigravity/Cache"),
                ("Antigravity", "Antigravity Code Cache", "\(self.home)/Library/Application Support/Antigravity/Code Cache"),
                ("Codex", "Codex Logs & Temp", "\(self.home)/.codex/log"),
                ("Codex", "Codex Cache", "\(self.home)/.codex/cache"),
                ("Gemini CLI", "Gemini CLI Temp", "\(self.home)/.gemini/tmp"),
                ("HuggingFace", "HuggingFace Hub Cache", "\(self.home)/.cache/huggingface"),
                ("Ollama", "Ollama Temp Blobs", "\(self.home)/.ollama/tmp"),
                ("Windsurf", "Windsurf Cache", "\(self.home)/Library/Application Support/Windsurf/Cache"),
                ("Zed", "Zed AI & Build Cache", "\(self.home)/Library/Caches/dev.zed.Zed"),
                ("Xcode / Clang", "Clang Module Cache", "\(self.home)/Library/Developer/Xcode/DerivedData/ModuleCache.noindex")
            ]

            for target in aiCacheTargets {
                if self.fm.fileExists(atPath: target.path) {
                    detectedTools.insert(target.tool)
                    let size = ShellRunner.deepSize(atPath: target.path)
                    if size > 100_000 {
                        cacheEntries.append(AICleanupEntry(
                            name: target.label,
                            path: target.path,
                            sizeBytes: size,
                            ageDays: self.ageInDays(of: target.path, now: now),
                            isSelected: true
                        ))
                    }
                }
            }

            let aiToolRoots: [(name: String, path: String)] = [
                ("Claude Code", "\(self.home)/.claude"),
                ("Codex", "\(self.home)/.codex"),
                ("Cursor", "\(self.home)/.cursor"),
                ("Gemini CLI", "\(self.home)/.gemini"),
                ("T3 Code", "\(self.home)/.t3"),
                ("Ollama", "\(self.home)/.ollama"),
                ("OpenCode", "\(self.home)/.opencode"),
                ("Aider", "\(self.home)/.aider"),
                ("Continue", "\(self.home)/.continue"),
                ("Windsurf", "\(self.home)/.codeium"),
                ("Factory Droid", "\(self.home)/.factory"),
                ("Kimi Code", "\(self.home)/.kimi"),
                ("Qwen Code", "\(self.home)/.qwen"),
                ("Amp", "\(self.home)/.amp"),
                ("GitHub Copilot CLI", "\(self.home)/.copilot")
            ]

            var extraUnusedEntries: [AICleanupEntry] = []
            for tool in aiToolRoots {
                guard self.fm.fileExists(atPath: tool.path) else { continue }
                detectedTools.insert(tool.name)
                let days = self.ageInDays(of: tool.path, now: now)
                if days >= 45 {
                    let size = ShellRunner.deepSize(atPath: tool.path)
                    if size > 500_000 {
                        if unusedToolGroups.count < 3 {
                            unusedToolGroups.append(AICleanupGroup(
                                id: "unused_\(tool.name)",
                                section: .unusedTools,
                                title: tool.name,
                                subtitle: "Unused for \(days) days, uninstalled with its sessions and settings",
                                supportsAgeFilter: false,
                                entries: [
                                    AICleanupEntry(name: tool.name, path: tool.path, sizeBytes: size, ageDays: days, isSelected: false)
                                ]
                            ))
                        } else {
                            extraUnusedEntries.append(AICleanupEntry(name: tool.name, path: tool.path, sizeBytes: size, ageDays: days, isSelected: false))
                        }
                    }
                }
            }

            let sessionRoots = [
                ("Codex", "\(self.home)/.codex/sessions"),
                ("Claude Code", "\(self.home)/.claude/projects")
            ]
            for (toolName, rootPath) in sessionRoots {
                guard let children = try? self.fm.contentsOfDirectory(atPath: rootPath) else { continue }
                detectedTools.insert(toolName)
                for child in children {
                    let full = "\(rootPath)/\(child)"
                    let days = self.ageInDays(of: full, now: now)
                    let size = ShellRunner.deepSize(atPath: full)
                    guard size > 20_000 else { continue }

                    if toolName == "Claude Code" && child.hasPrefix("-") {
                        let decodedPath = "/" + child.dropFirst().replacingOccurrences(of: "-", with: "/")
                        if !self.fm.fileExists(atPath: decodedPath) && days >= 7 {
                            orphanedSessionEntries.append(AICleanupEntry(name: child, path: full, sizeBytes: size, ageDays: days, isSelected: false))
                            continue
                        }
                    }

                    if days >= olderThanDays {
                        oldSessionEntries.append(AICleanupEntry(name: "\(toolName) · \(child)", path: full, sizeBytes: size, ageDays: days, isSelected: false))
                    }
                }
            }

            let worktreeRoots = [
                "\(self.home)/.codex/worktrees",
                "\(self.home)/.claude/worktrees",
                "\(self.home)/.t3/worktrees"
            ]
            for wRoot in worktreeRoots {
                guard let dirs = try? self.fm.contentsOfDirectory(atPath: wRoot) else { continue }
                for d in dirs {
                    let full = "\(wRoot)/\(d)"
                    let days = self.ageInDays(of: full, now: now)
                    let size = ShellRunner.deepSize(atPath: full)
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

            if !orphanedSessionEntries.isEmpty {
                groups.append(AICleanupGroup(
                    id: "ai_gone_projects",
                    section: .sessions,
                    title: "Sessions whose project is gone",
                    subtitle: "\(orphanedSessionEntries.count) sessions in Claude Code whose project folder no longer exists",
                    supportsAgeFilter: false,
                    entries: orphanedSessionEntries.sorted { $0.sizeBytes > $1.sizeBytes }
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

    func cleanPaths(
        _ items: [(name: String, path: String, sizeBytes: Int64)],
        moveToTrash: Bool,
        onProgress: @escaping @Sendable (String, Double) -> Void
    ) async -> (freedBytes: Int64, removedCount: Int) {
        await Task.detached(priority: .userInitiated) {
            var freed: Int64 = 0
            var removed = 0
            let total = max(items.count, 1)
            for (idx, item) in items.enumerated() {
                onProgress(item.name, Double(idx) / Double(total))
                let isTrashItem = item.path.hasPrefix("\(self.home)/.Trash/")
                let ok = ShellRunner.removeItem(atPath: item.path, moveToTrash: moveToTrash && !isTrashItem)
                if ok {
                    freed += item.sizeBytes
                    removed += 1
                }
            }
            onProgress("Done", 1.0)
            return (freed, removed)
        }.value
    }

    private func scanInstallers() -> [CleanItem] {
        let dir = "\(home)/Downloads"
        guard let entries = try? fm.contentsOfDirectory(atPath: dir) else { return [] }
        let exts: Set<String> = ["dmg", "pkg", "mpkg", "iso"]
        var items: [CleanItem] = []
        for entry in entries {
            let ext = (entry as NSString).pathExtension.lowercased()
            guard exts.contains(ext) else { continue }
            let full = "\(dir)/\(entry)"
            let size = ShellRunner.itemSize(atPath: full)
            if size > 0 {
                items.append(CleanItem(name: entry, path: full, sizeBytes: size, detail: ShellRunner.displayPath(full), isSelected: false))
            }
        }
        return items.sorted { $0.sizeBytes > $1.sizeBytes }
    }

    private func scanTrash() -> [CleanItem] {
        let dir = "\(home)/.Trash"
        guard let entries = try? fm.contentsOfDirectory(atPath: dir) else { return [] }
        var items: [CleanItem] = []
        for entry in entries where !entry.hasPrefix(".") {
            let full = "\(dir)/\(entry)"
            let size = ShellRunner.deepSize(atPath: full)
            if size > 0 {
                items.append(CleanItem(name: entry, path: full, sizeBytes: size, detail: "~/.Trash/\(entry)", isSelected: false))
            }
        }
        return items.sorted { $0.sizeBytes > $1.sizeBytes }
    }

    private func fallbackNativeScan(
        onProgress: @escaping @Sendable (String, Int64, Int) -> Void
    ) async -> [CleanCategory] {
        await Task.detached(priority: .userInitiated) {
            onProgress("User App Caches", 0, 0)
            let dir = "\(self.home)/Library/Caches"
            guard let entries = try? self.fm.contentsOfDirectory(atPath: dir) else { return [] }
            var items: [CleanItem] = []
            for e in entries where !e.hasPrefix(".") && !e.hasPrefix("com.apple.") {
                let full = "\(dir)/\(e)"
                let sz = ShellRunner.itemSize(atPath: full)
                if sz >= 1_000_000 {
                    items.append(CleanItem(name: e, path: full, sizeBytes: sz, detail: ShellRunner.displayPath(full)))
                }
            }
            guard !items.isEmpty else { return [] }
            return [CleanCategory(
                id: "user_caches",
                title: "User App Caches",
                subtitle: "Cached app data in ~/Library/Caches",
                safetyNote: "Rebuilt automatically after removal",
                iconName: "archivebox",
                items: items.sorted { $0.sizeBytes > $1.sizeBytes }
            )]
        }.value
    }

    private func ageInDays(of path: String, now: Date) -> Int {
        guard let attrs = try? fm.attributesOfItem(atPath: path),
              let mod = attrs[.modificationDate] as? Date else {
            return 0
        }
        return max(0, Int(now.timeIntervalSince(mod) / 86400))
    }
}
