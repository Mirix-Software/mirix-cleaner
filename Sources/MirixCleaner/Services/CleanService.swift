import Foundation
import AppKit
import Darwin

final class CleanService: @unchecked Sendable {
    private let fm = FileManager.default
    private var home: String { fm.homeDirectoryForCurrentUser.path }
    private static let tempWhitelistStart = "# mirix-temp-whitelist-start"
    private static let tempWhitelistEnd = "# mirix-temp-whitelist-end"

    /// Primary deep scan powered directly by `mo clean --dry-run` + `~/.config/mole/clean-list.txt`,
    /// supplemented with `mo installer --dry-run` and Trash so every reviewable item has exact paths and sizes.
    func scanAllCategories(
        onProgress: @escaping @Sendable (String, Int64, Int) -> Void
    ) async -> [CleanCategory] {
        // Remove any stale temporary whitelist block if a prior clean run terminated unexpectedly.
        stripStaleTempWhitelist()

        var categories: [CleanCategory] = []

        async let installersTask = scanInstallers()

        if let mo = ShellRunner.moPath {
            let dryRun = await runMoCleanDryRun(moPath: mo, onSection: { section in
                onProgress(section, 0, 0)
            })

            if dryRun.exitCode == 0 {
                let parsed = await Task.detached(priority: .userInitiated) {
                    self.parseMoCleanOutput(stdout: dryRun.stdout)
                }.value
                categories.append(contentsOf: parsed)
            }
        }

        // Supplement with Mole installer scan (12 macOS locations) and dedicated Trash category
        let installers = await installersTask
        let trashItems = await Task.detached(priority: .userInitiated) { self.scanTrash() }.value

        if !installers.isEmpty {
            categories.append(CleanCategory(
                id: "installers",
                title: "Installers & Disk Images",
                subtitle: "Installer archives (.dmg, .pkg, .zip, .iso) detected by Mole across Downloads, Desktop & iCloud",
                safetyNote: "Moved to Trash for safe recovery",
                iconName: "opticaldiscdrive",
                items: installers
            ))
        }

        if !trashItems.isEmpty {
            categories.append(CleanCategory(
                id: "trash",
                title: "Trash",
                subtitle: "Items currently waiting in ~/.Trash",
                safetyNote: "Permanently emptied when cleaned",
                iconName: "trash",
                items: trashItems
            ))
        }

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
    ) async -> (stdout: String, exitCode: Int32) {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: moPath)
                proc.arguments = ["clean", "--dry-run"]
                proc.environment = ShellRunner.subprocessEnvironment(extra: ["TERM": "dumb"])

                let outPipe = Pipe()
                proc.standardInput = FileHandle.nullDevice
                proc.standardOutput = outPipe
                proc.standardError = outPipe

                let lock = NSLock()
                let eofGroup = DispatchGroup()
                eofGroup.enter()
                var eofSignaled = false
                var collected = Data()
                var lineBuf = Data()

                let signalEOF: () -> Void = {
                    let shouldLeave: Bool = lock.withLock {
                        if eofSignaled { return false }
                        eofSignaled = true
                        return true
                    }
                    if shouldLeave { eofGroup.leave() }
                }

                let timer = DispatchSource.makeTimerSource(queue: .global())
                timer.schedule(deadline: .now() + 120)
                timer.setEventHandler {
                    if proc.isRunning { proc.terminate() }
                }
                timer.resume()

                outPipe.fileHandleForReading.readabilityHandler = { handle in
                    let chunk = handle.availableData
                    if chunk.isEmpty {
                        handle.readabilityHandler = nil
                        signalEOF()
                        return
                    }
                    var sections: [String] = []
                    lock.lock()
                    collected.append(chunk)
                    lineBuf.append(chunk)
                    while let nl = lineBuf.firstIndex(of: 0x0A) {
                        let lineData = lineBuf.subdata(in: 0..<nl)
                        lineBuf.removeSubrange(0...nl)
                        let line = ShellRunner.stripANSI(String(decoding: lineData, as: UTF8.self))
                        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                        if trimmed.hasPrefix("➤ ") {
                            let name = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                            sections.append(name)
                        }
                    }
                    lock.unlock()
                    for name in sections {
                        onSection(name)
                    }
                }

                do {
                    try proc.run()
                    proc.waitUntilExit()
                    eofGroup.wait()
                    timer.cancel()
                    outPipe.fileHandleForReading.readabilityHandler = nil
                    let text: String = lock.withLock {
                        ShellRunner.stripANSI(String(decoding: collected, as: UTF8.self))
                    }
                    continuation.resume(returning: (text, proc.terminationStatus))
                } catch {
                    outPipe.fileHandleForReading.readabilityHandler = nil
                    signalEOF()
                    timer.cancel()
                    continuation.resume(returning: ("", -1))
                }
            }
        }
    }

    /// Parses `~/.config/mole/clean-list.txt` plus reviewable `⊙` / `◎` findings from `mo clean --dry-run` stdout.
    private func parseMoCleanOutput(stdout: String) -> [CleanCategory] {
        var sectionItems: [String: [CleanItem]] = [:]
        var sectionOrder: [String] = []
        var seenPaths = Set<String>()
        let trashPrefix = "\(home)/.Trash/"
        let trashRoot = "\(home)/.Trash"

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
                guard let hashRange = line.range(of: "  # ", options: .backwards) else { continue }
                let path = String(line[..<hashRange.lowerBound]).trimmingCharacters(in: .whitespaces)
                let meta = String(line[hashRange.upperBound...]).trimmingCharacters(in: .whitespaces)

                // Keep ~/.Trash managed exclusively in the dedicated Trash category (Mole lists Trash inside User essentials).
                let normPath = URL(fileURLWithPath: path).standardizedFileURL.path
                if normPath == trashRoot || normPath.hasPrefix(trashPrefix) { continue }

                // Avoid double-counting children already counted under their parent folder
                if meta.contains("counted under") { continue }
                guard !seenPaths.contains(normPath), fm.fileExists(atPath: path) else { continue }
                seenPaths.insert(normPath)

                let sizeToken = meta.components(separatedBy: ",").first?.trimmingCharacters(in: .whitespaces) ?? "0B"
                let isSizeUnknown = meta.localizedCaseInsensitiveContains("size unknown")
                let bytes = ShellRunner.parseHumanBytesIfValid(sizeToken) ?? (isSizeUnknown ? ShellRunner.deepSize(atPath: path) : 0)
                guard bytes > 0 || isSizeUnknown else { continue }

                ensureSection(currentSection)
                let name = (path as NSString).lastPathComponent
                sectionItems[currentSection]?.append(CleanItem(
                    name: name,
                    path: path,
                    sizeBytes: bytes,
                    detail: ShellRunner.displayPath(path),
                    isMoleManaged: true,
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

                    let parsedBytes = parts.compactMap { ShellRunner.parseHumanBytesIfValid($0) }.first
                    let bytes = parsedBytes ?? ShellRunner.deepSize(atPath: expanded)
                    guard bytes > 0 else { continue }

                    let secName = currentStdoutSection.isEmpty ? "Large files" : currentStdoutSection
                    ensureSection(secName)
                    sectionItems[secName]?.append(CleanItem(
                        name: parts[0],
                        path: expanded,
                        sizeBytes: bytes,
                        detail: pathPart,
                        isMoleManaged: false,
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
                    isMoleManaged: true,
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

    /// Executes cleanup powered directly by bundled `mo clean` (system caches, brew cleanup, Docker/simulators,
    /// snapshots, and `mo history` logging), while temporarily whitelisting any unchecked Mole paths or Trash
    /// so user checkbox selections are strictly respected. Extra non-Mole items (Installers, reviewable items,
    /// individual Trash entries) are handled right after `mo clean`.
    /// Mole 1.77.0 default protections (`lib/core/base.sh` `DEFAULT_WHITELIST_PATTERNS`).
    /// Must be preserved whenever creating a temporary `~/.config/mole/whitelist` where none existed,
    /// because Mole 1.7.5+ treats an existing whitelist file as a full replacement for defaults.
    private func moleDefaultWhitelistPatterns() -> [String] {
        [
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
            "\(home)/Library/Mobile Documents*",
            "FINDER_METADATA",
            "DS_STORE"
        ]
    }

    /// Executes cleanup honoring `moveCachesToTrash`:
    /// - When `moveToTrash == true`, moves ONLY the user-selected Mole-discovered items safely to Trash (`FileManager.trashItem`).
    /// - When `moveToTrash == false` ("Delete permanently"), runs real bundled `mo clean` (with `DEFAULT_WHITELIST_PATTERNS`
    ///   and unchecked paths preserved in a crash-safe temporary whitelist), followed by any extra selected non-Mole items.
    func executeClean(
        categories: [CleanCategory],
        moveToTrash: Bool,
        onProgress: @escaping @Sendable (String, Double) -> Void,
        passwordProvider: (@Sendable (Int) async -> String?)? = nil
    ) async -> (freedBytes: Int64, removedCount: Int) {
        let allItems = categories.flatMap(\.items)
        let selectedMoleItems = allItems.filter { $0.isMoleManaged && $0.isSelected }
        let uncheckedMolePaths = allItems.filter { $0.isMoleManaged && !$0.isSelected }.map(\.path)
        let trashCat = categories.first { $0.id == "trash" }

        // Respect `moveCachesToTrash`: `mo clean` removes permanently via `rm -rf`, so only invoke it when permanent deletion is opted in.
        let canUseMoClean = !moveToTrash && ShellRunner.moPath != nil && !selectedMoleItems.isEmpty
        let letMoEmptyTrash = canUseMoClean && (trashCat.map { !$0.items.isEmpty && $0.items.allSatisfy(\.isSelected) } ?? false)
        let hasSelectedSystemPaths = selectedMoleItems.contains {
            $0.path.hasPrefix("/Library/") || $0.path.hasPrefix("/private/var/") || $0.path.hasPrefix("/System/")
        }

        let extraSelectedItems: [(name: String, path: String, sizeBytes: Int64)] = categories.flatMap { cat -> [(String, String, Int64)] in
            if cat.id == "trash" && letMoEmptyTrash {
                return []
            }
            return cat.items
                .filter { !$0.isMoleManaged && $0.isSelected }
                .map { ($0.name, $0.path, $0.sizeBytes) }
        }

        var totalFreed: Int64 = 0
        var totalRemoved = 0
        var ranMoClean = false

        if let mo = ShellRunner.moPath, canUseMoClean {
            var tempProtectPaths = uncheckedMolePaths
            if !letMoEmptyTrash {
                tempProtectPaths.append("\(home)/.Trash")
            }

            if let backup = try? installTempWhitelist(paths: tempProtectPaths) {
                defer { restoreWhitelist(backup: backup) }
                ranMoClean = true

                let promptHandler: @Sendable (Int) async -> String? = passwordProvider ?? { attempt in
                    await Self.promptForCleanAdminPassword(attempt: attempt)
                }

                let moOutput = await runMoCleanInteractive(
                    moPath: mo,
                    allowSystemSudo: hasSelectedSystemPaths,
                    onSection: { section, step in
                        let pct = min(0.85, Double(step) / 14.0)
                        onProgress(section, pct)
                    },
                    passwordProvider: promptHandler
                )

                let parsedSummary = parseMoCleanSummary(moOutput)
                var verifiedBytes: Int64 = 0
                var verifiedCount = 0
                for item in selectedMoleItems where !fm.fileExists(atPath: item.path) {
                    verifiedBytes += item.sizeBytes
                    verifiedCount += 1
                }
                if letMoEmptyTrash, let trashCat {
                    for item in trashCat.items where !fm.fileExists(atPath: item.path) {
                        verifiedBytes += item.sizeBytes
                        verifiedCount += 1
                    }
                }

                totalFreed += max(parsedSummary.freedBytes, verifiedBytes)
                totalRemoved += max(parsedSummary.removedCount, verifiedCount)
            }
        }

        if !ranMoClean && !selectedMoleItems.isEmpty {
            let targets = selectedMoleItems.map { ($0.name, $0.path, $0.sizeBytes) }
            let res = await cleanPaths(targets, moveToTrash: moveToTrash) { name, frac in
                let scale = extraSelectedItems.isEmpty ? 1.0 : 0.85
                onProgress(name, frac * scale)
            }
            totalFreed += res.freedBytes
            totalRemoved += res.removedCount
        }

        // Remove any remaining user-selected non-Mole items (Installers from `mo installer`, reviewable items, individual Trash entries).
        let remainingExtra = extraSelectedItems.filter { fm.fileExists(atPath: $0.path) }
        if !remainingExtra.isEmpty {
            let baseProgress = (ranMoClean || !selectedMoleItems.isEmpty) ? 0.85 : 0.0
            let extraRes = await cleanPaths(remainingExtra, moveToTrash: moveToTrash) { name, frac in
                onProgress(name, baseProgress + frac * (1.0 - baseProgress))
            }
            totalFreed += extraRes.freedBytes
            totalRemoved += extraRes.removedCount
        }

        return (totalFreed, totalRemoved)
    }

    private func runMoCleanInteractive(
        moPath: String,
        allowSystemSudo: Bool,
        onSection: @escaping @Sendable (String, Int) -> Void,
        passwordProvider: @escaping @Sendable (Int) async -> String?,
        timeoutSeconds: Double = 300
    ) async -> String {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/usr/bin/script")
                proc.arguments = ["-qF", "/dev/null", moPath, "clean"]
                proc.environment = ShellRunner.subprocessEnvironment(extra: ["TERM": "dumb"])

                let inPipe = Pipe()
                let outPipe = Pipe()
                _ = fcntl(inPipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
                proc.standardInput = inPipe
                proc.standardOutput = outPipe
                proc.standardError = outPipe

                let lock = NSLock()
                let writeQueue = DispatchQueue(label: "com.mirix.mole.clean.stdin")
                let eofGroup = DispatchGroup()
                eofGroup.enter()
                var eofSignaled = false
                var inputClosed = false
                var collected = Data()
                var lineBuf = Data()
                var stepCount = 0
                var sudoPromptScheduled = false
                var sudoPromptSent = false
                var passwordInFlight = false
                var handledPasswordByteOffset = 0
                var passwordAttempts = 0
                var resumed = false

                let signalEOF: () -> Void = {
                    let shouldLeave: Bool = lock.withLock {
                        if eofSignaled { return false }
                        eofSignaled = true
                        return true
                    }
                    if shouldLeave { eofGroup.leave() }
                }
                let writeToStdin: (Data) -> Void = { data in
                    writeQueue.async {
                        guard !inputClosed, proc.isRunning else { return }
                        try? inPipe.fileHandleForWriting.write(contentsOf: data)
                    }
                }
                let closeStdin: () -> Void = {
                    writeQueue.sync {
                        guard !inputClosed else { return }
                        inputClosed = true
                        try? inPipe.fileHandleForWriting.close()
                    }
                }
                let finish: (String) -> Void = { output in
                    lock.lock()
                    defer { lock.unlock() }
                    guard !resumed else { return }
                    resumed = true
                    continuation.resume(returning: output)
                }

                let timer = DispatchSource.makeTimerSource(queue: .global())
                var timerSuspended = false
                timer.schedule(deadline: .now() + timeoutSeconds)
                timer.setEventHandler {
                    if proc.isRunning {
                        proc.terminate()
                    }
                }
                timer.resume()

                outPipe.fileHandleForReading.readabilityHandler = { handle in
                    let chunk = handle.availableData
                    if chunk.isEmpty {
                        handle.readabilityHandler = nil
                        signalEOF()
                        return
                    }

                    var sectionsToReport: [(String, Int)] = []
                    var shouldSendSudoDecision = false
                    var passwordAttemptToRun: Int? = nil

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
                            let name = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                            sectionsToReport.append((name, stepCount))
                        }
                    }

                    if !sudoPromptScheduled {
                        let tailLen = min(collected.count, 512)
                        let tailText = ShellRunner.stripANSI(String(decoding: collected.suffix(tailLen), as: UTF8.self))
                        if tailText.contains("System caches need sudo") && tailText.contains("Enter") {
                            sudoPromptScheduled = true
                            shouldSendSudoDecision = true
                        }
                    } else if allowSystemSudo && sudoPromptSent && !passwordInFlight && passwordAttempts < 3 && collected.count > handledPasswordByteOffset {
                        let unseenData = collected.subdata(in: handledPasswordByteOffset..<collected.count)
                        let unseen = ShellRunner.stripANSI(String(decoding: unseenData, as: UTF8.self))
                        if unseen.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("Password:") {
                            passwordInFlight = true
                            passwordAttempts += 1
                            handledPasswordByteOffset = collected.count
                            passwordAttemptToRun = passwordAttempts
                        }
                    }
                    lock.unlock()

                    for (name, step) in sectionsToReport {
                        onSection(name, step)
                    }

                    if shouldSendSudoDecision {
                        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.25) {
                            guard proc.isRunning else { return }
                            lock.lock()
                            sudoPromptSent = true
                            handledPasswordByteOffset = collected.count
                            lock.unlock()
                            // Press Space to skip unpreviewed system caches unless user explicitly selected system items.
                            let keyBytes: Data = allowSystemSudo ? Data("\n".utf8) : Data(" ".utf8)
                            writeToStdin(keyBytes)
                        }
                    }

                    if let attempt = passwordAttemptToRun {
                        Task {
                            lock.withLock {
                                if !timerSuspended {
                                    timer.suspend()
                                    timerSuspended = true
                                }
                            }
                            let password = await passwordProvider(attempt)
                            lock.withLock {
                                if timerSuspended {
                                    timer.schedule(deadline: .now() + timeoutSeconds)
                                    timer.resume()
                                    timerSuspended = false
                                }
                            }
                            if let password {
                                // Clear passwordInFlight BEFORE writing so an immediate sudo retry prompt is never missed.
                                lock.withLock { passwordInFlight = false }
                                writeToStdin(Data((password + "\n").utf8))
                            } else {
                                // Send Ctrl-D (EOF) so `sudo -v` exits cleanly and `mo clean` continues user-level cleanup.
                                lock.withLock {
                                    passwordAttempts = 3
                                    passwordInFlight = false
                                }
                                writeToStdin(Data([0x04]))
                            }
                        }
                    }
                }

                do {
                    try proc.run()
                    proc.waitUntilExit()
                    eofGroup.wait()
                    lock.withLock {
                        if timerSuspended {
                            timer.resume()
                            timerSuspended = false
                        }
                        timer.cancel()
                    }
                    outPipe.fileHandleForReading.readabilityHandler = nil
                    closeStdin()

                    let text: String = lock.withLock {
                        ShellRunner.stripANSI(String(decoding: collected, as: UTF8.self))
                    }
                    finish(text)
                } catch {
                    outPipe.fileHandleForReading.readabilityHandler = nil
                    signalEOF()
                    lock.withLock {
                        if timerSuspended {
                            timer.resume()
                            timerSuspended = false
                        }
                        timer.cancel()
                    }
                    closeStdin()
                    finish("")
                }
            }
        }
    }

    @MainActor
    private static func promptForCleanAdminPassword(attempt: Int) -> String? {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "Administrator Privileges Required"
        alert.informativeText = attempt > 1
            ? "Incorrect password. Enter your macOS password to clean system caches, or skip to clean user caches only."
            : "Mole needs administrator privileges to clean system caches and logs. You can also skip system caches."
        alert.addButton(withTitle: "Clean System Caches")
        alert.addButton(withTitle: "Skip System Caches")

        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.placeholderString = "Password"
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        defer { field.stringValue = "" }

        let response = alert.runModal()
        guard response == .alertFirstButtonReturn else { return nil }
        return field.stringValue
    }

    private enum WhitelistError: Error {
        case unreadableExistingFile
        case unsafeWhitelistPath
    }

    private struct WhitelistBackup {
        let resolvedPath: String
        let existed: Bool
        let cleanedOriginal: String
    }

    private var moleWhitelistPath: String {
        "\(home)/.config/mole/whitelist"
    }

    private func resolvedWhitelistPath() -> String {
        let raw = moleWhitelistPath
        if fm.fileExists(atPath: raw) {
            return URL(fileURLWithPath: raw).resolvingSymlinksInPath().path
        }
        return raw
    }

    private func stripStaleTempWhitelist() {
        let path = resolvedWhitelistPath()
        guard fm.fileExists(atPath: path),
              let raw = try? String(contentsOfFile: path, encoding: .utf8),
              raw.contains(Self.tempWhitelistStart) else {
            return
        }
        let cleaned = Self.removingTempWhitelistBlock(from: raw)
        if cleaned.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            try? fm.removeItem(atPath: path)
        } else {
            try? cleaned.write(toFile: path, atomically: true, encoding: .utf8)
        }
    }

    private func isValidWhitelistLiteralPath(_ path: String) -> Bool {
        guard path.hasPrefix("/"),
              !path.contains("\n"), !path.contains("\r"), !path.contains("\0"),
              !path.contains("*"), !path.contains("?"), !path.contains("["), !path.contains("]"),
              !path.contains("//"),
              !path.split(separator: "/").contains("..") else {
            return false
        }
        return true
    }

    private func installTempWhitelist(paths: [String]) throws -> WhitelistBackup {
        let wlPath = resolvedWhitelistPath()
        let existed = fm.fileExists(atPath: wlPath)
        let cleanedOriginal: String
        if existed {
            guard let rawOriginal = try? String(contentsOfFile: wlPath, encoding: .utf8) else {
                throw WhitelistError.unreadableExistingFile
            }
            cleanedOriginal = Self.removingTempWhitelistBlock(from: rawOriginal)
        } else {
            cleanedOriginal = ""
        }

        let uniquePaths = Array(Set(paths.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })).sorted()
        for p in uniquePaths where !isValidWhitelistLiteralPath(p) {
            throw WhitelistError.unsafeWhitelistPath
        }
        guard !uniquePaths.isEmpty else {
            return WhitelistBackup(resolvedPath: wlPath, existed: existed, cleanedOriginal: cleanedOriginal)
        }

        let parent = (wlPath as NSString).deletingLastPathComponent
        try fm.createDirectory(atPath: parent, withIntermediateDirectories: true)

        var lines: [String] = []
        if !cleanedOriginal.isEmpty {
            lines.append(cleanedOriginal.hasSuffix("\n") ? String(cleanedOriginal.dropLast()) : cleanedOriginal)
        }
        lines.append(Self.tempWhitelistStart)
        // Preserve Mole's 18 built-in defaults when creating a brand-new whitelist file so replacement semantics
        // never expose JetBrains/Gradle/Ollama/Surge/Playwright/iCloud caches to deletion.
        if !existed {
            lines.append(contentsOf: moleDefaultWhitelistPatterns())
        }
        lines.append(contentsOf: uniquePaths)
        lines.append(Self.tempWhitelistEnd)
        let combined = lines.joined(separator: "\n") + "\n"
        try combined.write(toFile: wlPath, atomically: true, encoding: .utf8)

        return WhitelistBackup(resolvedPath: wlPath, existed: existed, cleanedOriginal: cleanedOriginal)
    }

    private func restoreWhitelist(backup: WhitelistBackup) {
        if backup.existed {
            try? backup.cleanedOriginal.write(toFile: backup.resolvedPath, atomically: true, encoding: .utf8)
        } else {
            try? fm.removeItem(atPath: backup.resolvedPath)
        }
    }

    private static func removingTempWhitelistBlock(from content: String) -> String {
        var out: [String] = []
        var inside = false
        for line in content.components(separatedBy: .newlines) {
            if line == tempWhitelistStart {
                inside = true
                continue
            }
            if line == tempWhitelistEnd {
                inside = false
                continue
            }
            if !inside {
                out.append(line)
            }
        }
        while out.last == "" {
            out.removeLast()
        }
        return out.isEmpty ? "" : (out.joined(separator: "\n") + "\n")
    }

    private func parseMoCleanSummary(_ output: String) -> (freedBytes: Int64, removedCount: Int) {
        var freedBytes: Int64 = 0
        var removedCount = 0
        for rawLine in output.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard let range = line.range(of: "Removed:") else { continue }
            let rest = String(line[range.upperBound...]).trimmingCharacters(in: .whitespaces)
            let parts = rest.components(separatedBy: " · ").map { $0.trimmingCharacters(in: .whitespaces) }
            if let first = parts.first, let bytes = ShellRunner.parseHumanBytesIfValid(first) {
                freedBytes = max(freedBytes, bytes)
            }
            for part in parts.dropFirst() {
                if part.localizedCaseInsensitiveContains("item"),
                   let digits = part.split(separator: " ").first,
                   let count = Int(digits) {
                    removedCount = max(removedCount, count)
                }
            }
        }
        return (freedBytes, removedCount)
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
            return (freed, removed)
        }.value
    }

    /// Scans installer archives across all 12 macOS locations via bundled `mo installer --dry-run --debug`,
    /// falling back to `~/Downloads` only when `mo` is unavailable.
    private func scanInstallers() async -> [CleanItem] {
        let brewCachePrefix = "\(home)/Library/Caches/Homebrew/"
        if let mo = ShellRunner.moPath {
            let res = await ShellRunner.run(
                executable: mo,
                arguments: ["installer", "--dry-run", "--debug"],
                environment: ["TERM": "dumb"],
                timeoutSeconds: 45
            )
            let combined = ShellRunner.stripANSI(res.stdout + "\n" + res.stderr)
            var foundPaths: [String] = []
            var seen = Set<String>()
            for rawLine in combined.components(separatedBy: .newlines) {
                let line = rawLine.trimmingCharacters(in: .whitespaces)
                guard let marker = line.range(of: "Found installer:") else { continue }
                var pathPart = String(line[marker.upperBound...]).trimmingCharacters(in: .whitespaces)
                if pathPart.hasPrefix("* ") {
                    pathPart = String(pathPart.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                }
                let norm = URL(fileURLWithPath: pathPart).standardizedFileURL.path
                // Exclude Homebrew cache downloads already tracked under Developer tools.
                if norm.hasPrefix(brewCachePrefix) { continue }
                guard ShellRunner.isSafeRemovalPath(pathPart), !seen.contains(norm), fm.fileExists(atPath: pathPart) else { continue }
                seen.insert(norm)
                foundPaths.append(pathPart)
            }
            if res.exitCode == 0 {
                return await Task.detached(priority: .userInitiated) {
                    var items: [CleanItem] = []
                    for full in foundPaths {
                        let size = ShellRunner.deepSize(atPath: full)
                        if size > 0 {
                            let name = (full as NSString).lastPathComponent
                            items.append(CleanItem(
                                name: name,
                                path: full,
                                sizeBytes: size,
                                detail: ShellRunner.displayPath(full),
                                isMoleManaged: false,
                                isSelected: false
                            ))
                        }
                    }
                    return items.sorted { $0.sizeBytes > $1.sizeBytes }
                }.value
            }
        }

        // Fallback when `mo` is unavailable
        return await Task.detached(priority: .userInitiated) {
            let dir = "\(self.home)/Downloads"
            guard let entries = try? self.fm.contentsOfDirectory(atPath: dir) else { return [] }
            let exts: Set<String> = ["dmg", "pkg", "mpkg", "iso", "xip"]
            var items: [CleanItem] = []
            for entry in entries {
                let ext = (entry as NSString).pathExtension.lowercased()
                guard exts.contains(ext) else { continue }
                let full = "\(dir)/\(entry)"
                let size = ShellRunner.deepSize(atPath: full)
                if size > 0 {
                    items.append(CleanItem(name: entry, path: full, sizeBytes: size, detail: ShellRunner.displayPath(full), isMoleManaged: false, isSelected: false))
                }
            }
            return items.sorted { $0.sizeBytes > $1.sizeBytes }
        }.value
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
