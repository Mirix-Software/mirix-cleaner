import Foundation
import AppKit
import Darwin

struct UninstallExecutionResult: Sendable {
    let removedCount: Int
    let freedBytes: Int64
    let failedApps: [(name: String, reason: String)]
    let cancelled: Bool
    let usedMole: Bool
}

final class AppsService: @unchecked Sendable {
    private let fm = FileManager.default
    private var home: String { fm.homeDirectoryForCurrentUser.path }

    private struct MoleListedApp: Decodable, Sendable {
        let name: String
        let bundleID: String
        let source: String
        let uninstallName: String
        let path: String
        let size: String

        enum CodingKeys: String, CodingKey {
            case name
            case bundleID = "bundle_id"
            case source
            case uninstallName = "uninstall_name"
            case path
            case size
        }
    }

    func scanInstalledApps() async -> [InstalledApp] {
        // Capture live running apps snapshot on MainActor via NSWorkspace
        let runningInfo: (bundleIDs: Set<String>, paths: Set<String>) = await MainActor.run {
            var bids = Set<String>()
            var paths = Set<String>()
            for running in NSWorkspace.shared.runningApplications {
                if let bid = running.bundleIdentifier?.lowercased() {
                    bids.insert(bid)
                }
                if let path = running.bundleURL?.path {
                    paths.insert(path)
                }
            }
            return (bids, paths)
        }

        let moleListTask = Task { await self.fetchMoleAppListByPath() }

        let scannedApps: [InstalledApp] = await Task.detached(priority: .userInitiated) {
            let searchDirs = ["/Applications", "\(self.home)/Applications"]
            let brewTokens = self.installedHomebrewCaskTokens()
            let moleByPath = await moleListTask.value
            var results: [InstalledApp] = []
            var seen = Set<String>()

            for dir in searchDirs {
                guard let entries = try? self.fm.contentsOfDirectory(atPath: dir) else { continue }
                for entry in entries where entry.hasSuffix(".app") {
                    let fullPath = "\(dir)/\(entry)"
                    let normPath = Self.normalizedPath(fullPath)
                    guard !seen.contains(normPath) else { continue }
                    seen.insert(normPath)

                    let plistPath = "\(fullPath)/Contents/Info.plist"
                    let dict = NSDictionary(contentsOfFile: plistPath)
                    let rawName = URL(fileURLWithPath: fullPath).deletingPathExtension().lastPathComponent
                    let displayName = (dict?["CFBundleDisplayName"] as? String)
                        ?? (dict?["CFBundleName"] as? String)
                        ?? rawName
                    let bundleID = (dict?["CFBundleIdentifier"] as? String) ?? ""
                    let version = (dict?["CFBundleShortVersionString"] as? String)
                        ?? (dict?["CFBundleVersion"] as? String)
                        ?? "1.0"
                    let isMenuBarApp: Bool = {
                        if let b = dict?["LSUIElement"] as? Bool { return b }
                        if let s = dict?["LSUIElement"] as? String { return s == "1" || s.lowercased() == "true" }
                        return false
                    }()

                    // Skip self so user doesn't accidentally uninstall Mirix Cleaner from itself
                    if bundleID == "com.mirix.cleaner" || rawName == "Mirix Cleaner" { continue }

                    let finalName = displayName.isEmpty ? rawName : displayName
                    let size = ShellRunner.deepSize(atPath: fullPath)
                    // Skip tiny URL-handler stubs (< 100 KB) so Installed Apps matches real applications
                    if size < 100_000 { continue }
                    let url = URL(fileURLWithPath: fullPath)
                    let rv = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey, .addedToDirectoryDateKey])
                    let installedDate = rv?.addedToDirectoryDate ?? rv?.creationDate ?? rv?.contentModificationDate

                    // Detect real recent activity from Spotlight + app support/prefs/cache mtimes
                    let (recentActivity, dataBytes) = self.probeRecentActivityAndDataSize(
                        appName: finalName,
                        rawName: rawName,
                        bundleID: bundleID,
                        appPath: fullPath
                    )
                    let lastUsedDate = recentActivity ?? rv?.contentModificationDate

                    let isRunning = runningInfo.paths.contains(fullPath)
                        || (!bundleID.isEmpty && runningInfo.bundleIDs.contains(bundleID.lowercased()))

                    let moleEntry = moleByPath[normPath]
                    let normalizedToken = rawName.lowercased().replacingOccurrences(of: " ", with: "-")
                    let compactToken = rawName.lowercased().replacingOccurrences(of: " ", with: "")
                    let isBrew = (moleEntry?.source.caseInsensitiveCompare("Homebrew") == .orderedSame)
                        || brewTokens.contains(normalizedToken)
                        || brewTokens.contains(compactToken)
                    let isAppStore = self.fm.fileExists(atPath: "\(fullPath)/Contents/_MASReceipt/receipt")

                    let primaryItem = AppLeftoverItem(
                        kind: .application,
                        path: fullPath,
                        displayPath: fullPath,
                        sizeBytes: size,
                        moleSection: .autoRemove,
                        isSelected: true
                    )

                    results.append(InstalledApp(
                        id: fullPath,
                        name: finalName,
                        bundleID: bundleID,
                        version: version,
                        path: fullPath,
                        appSizeBytes: size,
                        dataSizeBytes: dataBytes,
                        lastUsedDate: lastUsedDate,
                        installedDate: installedDate,
                        isRunning: isRunning,
                        isMenuBarApp: isMenuBarApp,
                        isHomebrewCask: isBrew,
                        isAppStore: isAppStore,
                        moUninstallName: moleEntry?.uninstallName,
                        moleVerifiedTarget: nil,
                        leftovers: [primaryItem],
                        leftoversScanned: false
                    ))
                }
            }
            return results.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        }.value

        return scannedApps
    }

    private func fetchMoleAppListByPath() async -> [String: MoleListedApp] {
        guard let mo = ShellRunner.moPath else { return [:] }
        let res = await ShellRunner.run(
            executable: mo,
            arguments: ["uninstall", "--list"],
            environment: ["TERM": "dumb"],
            timeoutSeconds: 35
        )
        guard res.exitCode == 0 else { return [:] }
        let clean = ShellRunner.stripANSI(res.stdout)
        guard let start = clean.firstIndex(of: "["),
              let end = clean.lastIndex(of: "]"),
              start <= end else {
            return [:]
        }
        let jsonStr = String(clean[start...end])
        guard let data = jsonStr.data(using: .utf8),
              let entries = try? JSONDecoder().decode([MoleListedApp].self, from: data) else {
            return [:]
        }
        var byPath: [String: MoleListedApp] = [:]
        for entry in entries {
            byPath[Self.normalizedPath(entry.path)] = entry
        }
        return byPath
    }

    private func installedHomebrewCaskTokens() -> Set<String> {
        var tokens = Set<String>()
        for root in ["/opt/homebrew/Caskroom", "/usr/local/Caskroom"] {
            if let names = try? fm.contentsOfDirectory(atPath: root) {
                for n in names where !n.hasPrefix(".") {
                    tokens.insert(n.lowercased())
                    tokens.insert(n.lowercased().replacingOccurrences(of: "-", with: ""))
                }
            }
        }
        return tokens
    }

    private func probeRecentActivityAndDataSize(
        appName: String,
        rawName: String,
        bundleID: String,
        appPath: String
    ) -> (latestDate: Date?, dataSizeBytes: Int64) {
        var latest = spotlightLastUsedDate(for: appPath)

        func bumpDate(_ path: String) {
            guard let attrs = try? fm.attributesOfItem(atPath: path),
                  let mod = attrs[.modificationDate] as? Date else { return }
            if latest == nil || mod > latest! {
                latest = mod
            }
        }

        var dataBytes: Int64 = 0
        var counted = Set<String>()

        let supportCandidates = Set([appName, rawName, bundleID].filter { $0.count >= 3 })
        for name in supportCandidates {
            let supp = "\(home)/Library/Application Support/\(name)"
            if fm.fileExists(atPath: supp), !counted.contains(supp) {
                counted.insert(supp)
                bumpDate(supp)
                dataBytes += ShellRunner.deepSize(atPath: supp)
            }
            let cache = "\(home)/Library/Caches/\(name)"
            if fm.fileExists(atPath: cache) {
                bumpDate(cache)
            }
        }

        if !bundleID.isEmpty {
            let pref = "\(home)/Library/Preferences/\(bundleID).plist"
            if fm.fileExists(atPath: pref) { bumpDate(pref) }

            let container = "\(home)/Library/Containers/\(bundleID)"
            if fm.fileExists(atPath: container), !counted.contains(container) {
                counted.insert(container)
                bumpDate(container)
                dataBytes += ShellRunner.deepSize(atPath: container)
            }

            let saved = "\(home)/Library/Saved Application State/\(bundleID).savedState"
            if fm.fileExists(atPath: saved) { bumpDate(saved) }
        }

        return (latest, dataBytes)
    }

    /// Scans associated leftovers using bundled `mo uninstall --dry-run` so discovery matches Mole CLI 1-to-1,
    /// falling back to native scanning only if Mole is unavailable or skips an ambiguous name.
    func scanLeftovers(for app: InstalledApp) async -> (items: [AppLeftoverItem], verifiedTarget: String?) {
        if let mo = ShellRunner.moPath {
            let candidates = Array(Set([
                app.moUninstallName,
                app.name,
                URL(fileURLWithPath: app.path).deletingPathExtension().lastPathComponent
            ].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }))

            // Try Mole's exact uninstall_name first so Homebrew casks and localized names match on the first pass.
            var orderedCandidates: [String] = []
            if let exact = app.moUninstallName, !exact.isEmpty {
                orderedCandidates.append(exact)
            }
            for c in candidates where !orderedCandidates.contains(c) {
                orderedCandidates.append(c)
            }

            for target in orderedCandidates {
                let res = await ShellRunner.run(
                    executable: mo,
                    arguments: ["uninstall", "--dry-run", "--", target],
                    environment: ["TERM": "dumb"],
                    timeoutSeconds: 45
                )
                if let parsed = parseMoleDryRunOutput(
                    stdout: res.stdout,
                    expectedAppPath: app.path,
                    appSizeBytes: app.appSizeBytes
                ) {
                    return (parsed, target)
                }
            }
        }

        let fallback = await scanLeftoversNativeFallback(for: app)
        return (fallback, nil)
    }

    private func parseMoleDryRunOutput(
        stdout: String,
        expectedAppPath: String,
        appSizeBytes: Int64
    ) -> [AppLeftoverItem]? {
        enum Section {
            case none
            case filesToRemove
            case personalToRemove
            case personalKept
        }

        let expectedNorm = Self.normalizedPath(expectedAppPath)
        let clean = ShellRunner.stripANSI(stdout)
        var section: Section = .none
        var matchedAppHeaders = 0
        var matchedExpectedApp = false
        var items: [AppLeftoverItem] = []
        var seenNormPaths = Set<String>()

        func appendParsedItem(rawContent: String, moleSection: MoleUninstallSection, isSelected: Bool) {
            let (rawPath, parsedBytes) = Self.splitMolePathAndSize(rawContent)
            let expanded = Self.expandTilde(rawPath, home: home)
            guard ShellRunner.isSafeRemovalPath(expanded) else { return }
            let norm = Self.normalizedPath(expanded)
            guard !seenNormPaths.contains(norm) else { return }
            seenNormPaths.insert(norm)

            let isPrimaryApp = (norm == expectedNorm)
            if isPrimaryApp {
                matchedExpectedApp = true
            }
            let size: Int64
            if isPrimaryApp {
                size = parsedBytes ?? appSizeBytes
            } else if let parsedBytes {
                size = parsedBytes
            } else if fm.fileExists(atPath: expanded) {
                size = ShellRunner.deepSize(atPath: expanded)
            } else {
                size = 0
            }

            let kind = isPrimaryApp
                ? LeftoverKind.application
                : Self.classifyLeftoverKind(path: expanded, moleSection: moleSection)

            items.append(AppLeftoverItem(
                kind: kind,
                path: expanded,
                displayPath: isPrimaryApp ? expanded : ShellRunner.displayPath(expanded),
                sizeBytes: size,
                moleSection: moleSection,
                isSelected: isSelected
            ))
        }

        for rawLine in clean.components(separatedBy: .newlines) {
            let effectiveLine: String
            if let lastCR = rawLine.lastIndex(of: "\r") {
                effectiveLine = String(rawLine[rawLine.index(after: lastCR)...])
            } else {
                effectiveLine = rawLine
            }
            let trimmed = effectiveLine.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }

            if trimmed.hasPrefix("Dry run complete") {
                break
            }
            if trimmed == "Files to be removed:" {
                section = .filesToRemove
                continue
            }
            if trimmed.hasPrefix("Personal data to remove") {
                section = .personalToRemove
                continue
            }
            if trimmed.hasPrefix("Personal data kept") {
                section = .personalKept
                continue
            }

            switch section {
            case .none:
                continue
            case .filesToRemove:
                if trimmed.hasPrefix("◎ System: ") {
                    let body = String(trimmed.dropFirst("◎ System: ".count))
                    appendParsedItem(rawContent: body, moleSection: .systemAuto, isSelected: true)
                } else if trimmed.hasPrefix("◎ Review only: ") {
                    let body = String(trimmed.dropFirst("◎ Review only: ".count))
                    appendParsedItem(rawContent: body, moleSection: .reviewOnly, isSelected: false)
                } else if effectiveLine.hasPrefix("◎ ") {
                    // Only unindented `◎ <AppName>` lines are app headers; indented `  ◎ ...` are per-app warnings/notes.
                    matchedAppHeaders += 1
                } else if trimmed.hasPrefix("✓ ") {
                    let body = String(trimmed.dropFirst("✓ ".count))
                    appendParsedItem(rawContent: body, moleSection: .autoRemove, isSelected: true)
                }
            case .personalToRemove:
                if trimmed.hasPrefix("✓ ") {
                    let body = String(trimmed.dropFirst("✓ ".count))
                    appendParsedItem(rawContent: body, moleSection: .personalDefaultRemove, isSelected: true)
                }
            case .personalKept:
                if trimmed.hasPrefix("⊙ ") {
                    let body = String(trimmed.dropFirst("⊙ ".count))
                    appendParsedItem(rawContent: body, moleSection: .personalKept, isSelected: false)
                }
            }
        }

        guard matchedAppHeaders == 1, matchedExpectedApp, !items.isEmpty else {
            return nil
        }

        // Keep the primary .app bundle first for consistent UI presentation.
        if let appIdx = items.firstIndex(where: { $0.kind == .application }), appIdx != 0 {
            let primary = items.remove(at: appIdx)
            items.insert(primary, at: 0)
        }
        return items
    }

    private func scanLeftoversNativeFallback(for app: InstalledApp) async -> [AppLeftoverItem] {
        await Task.detached(priority: .userInitiated) {
            var items: [AppLeftoverItem] = [
                AppLeftoverItem(
                    kind: .application,
                    path: app.path,
                    displayPath: app.path,
                    sizeBytes: app.appSizeBytes,
                    moleSection: .autoRemove,
                    isSelected: true
                )
            ]
            var seenPaths = Set<String>([Self.normalizedPath(app.path)])

            func addIfFound(kind: LeftoverKind, path: String) {
                guard ShellRunner.isSafeRemovalPath(path) else { return }
                let norm = Self.normalizedPath(path)
                guard !seenPaths.contains(norm), self.fm.fileExists(atPath: path) else { return }
                seenPaths.insert(norm)
                let size = ShellRunner.deepSize(atPath: path)
                let section: MoleUninstallSection = kind.isUserData ? .personalKept : .autoRemove
                items.append(AppLeftoverItem(
                    kind: kind,
                    path: path,
                    displayPath: ShellRunner.displayPath(path),
                    sizeBytes: size,
                    moleSection: section,
                    isSelected: !kind.isUserData
                ))
            }

            func isSafePathToken(_ token: String) -> Bool {
                guard !token.isEmpty, token != ".", token != "..",
                      !token.contains("/"), !token.contains(".."), !token.contains("\0") else {
                    return false
                }
                return true
            }

            let bid = isSafePathToken(app.bundleID) ? app.bundleID : ""
            let appName = isSafePathToken(app.name) ? app.name : ""
            let cleanNameRaw = app.name.replacingOccurrences(of: " ", with: "")
            let cleanName = isSafePathToken(cleanNameRaw) ? cleanNameRaw : ""
            let tokens: [String] = Array(Set([bid, appName, cleanName].filter { $0.count >= 4 }))

            if !bid.isEmpty {
                let userTemp = NSTemporaryDirectory()
                let userVarRoot = (userTemp as NSString).deletingLastPathComponent
                for sub in ["C", "T"] {
                    let subDir = "\(userVarRoot)/\(sub)"
                    if let entries = try? self.fm.contentsOfDirectory(atPath: subDir) {
                        for e in entries where e.lowercased().hasPrefix(bid.lowercased()) {
                            addIfFound(kind: .tempCache, path: "\(subDir)/\(e)")
                        }
                    }
                }
                addIfFound(kind: .httpStorage, path: "\(self.home)/Library/HTTPStorages/\(bid)")
                addIfFound(kind: .httpStorage, path: "\(self.home)/Library/HTTPStorages/\(bid).binarycookies")
                addIfFound(kind: .cookies, path: "\(self.home)/Library/Cookies/\(bid).binarycookies")
                addIfFound(kind: .appScripts, path: "\(self.home)/Library/Application Scripts/\(bid)")
                addIfFound(kind: .savedState, path: "\(self.home)/Library/Saved Application State/\(bid).savedState")

                let sflDir = "\(self.home)/Library/Application Support/com.apple.sharedfilelist/com.apple.LSSharedFileList.ApplicationRecentDocuments"
                if let entries = try? self.fm.contentsOfDirectory(atPath: sflDir) {
                    for e in entries where e.lowercased().hasPrefix(bid.lowercased()) {
                        addIfFound(kind: .sharedFileList, path: "\(sflDir)/\(e)")
                    }
                }
                let laDir = "\(self.home)/Library/LaunchAgents"
                if let entries = try? self.fm.contentsOfDirectory(atPath: laDir) {
                    for e in entries where e.lowercased().contains(bid.lowercased()) {
                        addIfFound(kind: .launchAgent, path: "\(laDir)/\(e)")
                    }
                }
                addIfFound(kind: .preferences, path: "\(self.home)/Library/Preferences/\(bid).plist")
                addIfFound(kind: .container, path: "\(self.home)/Library/Containers/\(bid)")
                let gcDir = "\(self.home)/Library/Group Containers"
                if let entries = try? self.fm.contentsOfDirectory(atPath: gcDir) {
                    for e in entries where e.lowercased().contains(bid.lowercased()) {
                        addIfFound(kind: .groupContainer, path: "\(gcDir)/\(e)")
                    }
                }
            }

            for token in tokens {
                addIfFound(kind: .cache, path: "\(self.home)/Library/Caches/\(token)")
                addIfFound(kind: .webKit, path: "\(self.home)/Library/WebKit/\(token)")
                addIfFound(kind: .logs, path: "\(self.home)/Library/Logs/\(token)")
            }

            let supportDir = "\(self.home)/Library/Application Support"
            for candidateName in Set([appName, bid, cleanName].filter { $0.count >= 3 }) {
                let appSupp = "\(supportDir)/\(candidateName)"
                if self.fm.fileExists(atPath: appSupp) {
                    addIfFound(kind: .appSupport, path: appSupp)
                }
            }

            return items
        }.value
    }

    /// Executes real app uninstallation directly via bundled `mo uninstall` (with PTY confirmation and
    /// native macOS admin password fallback when sudo is needed), honoring user checkbox choices.
    func uninstallApps(
        _ apps: [InstalledApp],
        passwordProvider: (@Sendable (String, Int) async -> String?)? = nil
    ) async -> UninstallExecutionResult {
        let promptHandler: @Sendable (String, Int) async -> String? = passwordProvider ?? { appName, attempt in
            await Self.promptForAdminPassword(appName: appName, attempt: attempt)
        }

        var removedApps = 0
        var freed: Int64 = 0
        var failedApps: [(name: String, reason: String)] = []
        var cancelled = false
        var usedMole = false

        for app in apps {
            let primarySelected = app.leftovers.first(where: { $0.kind == .application })?.isSelected ?? true
            let allMandatorySelected = app.leftovers
                .filter { $0.moleSection.isMandatoryUnderMole && $0.kind != .application }
                .allSatisfy(\.isSelected)

            if primarySelected, allMandatorySelected, let mo = ShellRunner.moPath, let target = app.moleVerifiedTarget {
                usedMole = true
                let personalDefault = Set(
                    app.leftovers
                        .filter { $0.moleSection == .personalDefaultRemove }
                        .map { Self.normalizedPath($0.path) }
                )
                let allPersonal = Set(
                    app.leftovers
                        .filter { $0.moleSection.isPersonalData }
                        .map { Self.normalizedPath($0.path) }
                )
                let selectedPersonal = Set(
                    app.leftovers
                        .filter { $0.moleSection.isPersonalData && $0.isSelected }
                        .map { Self.normalizedPath($0.path) }
                )

                var moArgs = ["uninstall"]

                if selectedPersonal == personalDefault {
                    // Exact Mole default (`own` personal data)
                } else if !allPersonal.isEmpty && selectedPersonal == allPersonal {
                    moArgs.append("--with-data")
                } else if selectedPersonal.isEmpty {
                    moArgs.append("--keep-data")
                } else {
                    // Custom user subset: let Mole handle app, caches, launchd, Dock, and Brew cask,
                    // then move only the exact user-selected personal paths to Trash.
                    moArgs.append("--keep-data")
                }
                moArgs.append(contentsOf: ["--", target])

                let runRes = await runMoleUninstall(
                    moPath: mo,
                    arguments: moArgs,
                    expectedAppPath: app.path,
                    appDisplayName: app.name,
                    passwordProvider: promptHandler
                )

                let appRemoved = !fm.fileExists(atPath: app.path)
                if appRemoved {
                    // Move any user-selected personal data still on disk (covers both custom subsets and
                    // Mole `--with-data` holdback paths like Group Containers / browser profiles).
                    let remainingSelectedPersonal = app.leftovers.filter {
                        $0.moleSection.isPersonalData && $0.isSelected && fm.fileExists(atPath: $0.path)
                    }
                    var failedPersonalCount = 0
                    for extra in remainingSelectedPersonal {
                        if !ShellRunner.removeItem(atPath: extra.path, moveToTrash: true) {
                            failedPersonalCount += 1
                        }
                    }
                    removedApps += 1
                    for item in app.leftovers where !item.moleSection.isReviewOnly && !fm.fileExists(atPath: item.path) {
                        freed += item.sizeBytes
                    }
                    if failedPersonalCount > 0 {
                        failedApps.append((app.name, "Removed app, but \(failedPersonalCount) personal data item(s) could not be moved to Trash"))
                    }
                } else if runRes.cancelled {
                    cancelled = true
                    break
                } else {
                    let reason = Self.extractFailureReason(from: runRes.output, exitCode: runRes.exitCode)
                    failedApps.append((app.name, reason))
                }
            } else {
                // Fallback when Mole is absent, app was ambiguous, or user unchecked the .app / mandatory items.
                if primarySelected, !app.bundleID.isEmpty {
                    await MainActor.run {
                        for proc in NSRunningApplication.runningApplications(withBundleIdentifier: app.bundleID) {
                            proc.terminate()
                        }
                    }
                    try? await Task.sleep(nanoseconds: 350_000_000)
                }

                let targets = app.leftovers.filter { $0.isSelected && !$0.moleSection.isReviewOnly }
                let fallbackRes = await Task.detached(priority: .userInitiated) { () -> (Bool, Int64) in
                    var appGone = false
                    var bytes: Int64 = 0
                    for item in targets {
                        if ShellRunner.removeItem(atPath: item.path, moveToTrash: true) {
                            bytes += item.sizeBytes
                            if item.kind == .application {
                                appGone = true
                            }
                        }
                    }
                    return (appGone, bytes)
                }.value

                if fallbackRes.0 {
                    removedApps += 1
                    freed += fallbackRes.1
                } else if primarySelected {
                    failedApps.append((app.name, "Could not move application to Trash"))
                } else {
                    freed += fallbackRes.1
                }
            }
        }

        return UninstallExecutionResult(
            removedCount: removedApps,
            freedBytes: freed,
            failedApps: failedApps,
            cancelled: cancelled,
            usedMole: usedMole
        )
    }

    private struct MoleRunResult: Sendable {
        let exitCode: Int32
        let output: String
        let cancelled: Bool
    }

    /// Verifies that the live PTY preview printed by `mo uninstall` matches the single expected `.app`
    /// bundle before sending Enter, preventing TOCTOU or substring-match deletion of unrelated apps.
    private func livePreviewMatchesExpectedApp(_ text: String, expectedAppPath: String) -> Bool {
        let expectedNorm = Self.normalizedPath(expectedAppPath)
        guard text.contains("Remove 1 app") else { return false }

        var inFilesSection = false
        var appHeaderCount = 0
        var matchedExpected = false

        for rawLine in text.components(separatedBy: .newlines) {
            let effectiveLine: String
            if let lastCR = rawLine.lastIndex(of: "\r") {
                effectiveLine = String(rawLine[rawLine.index(after: lastCR)...])
            } else {
                effectiveLine = rawLine
            }
            let trimmed = effectiveLine.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            if trimmed == "Files to be removed:" {
                inFilesSection = true
                continue
            }
            if trimmed.hasPrefix("Personal data to remove") || trimmed.hasPrefix("Personal data kept") || trimmed.hasPrefix("Remove ") {
                inFilesSection = false
                continue
            }
            guard inFilesSection else { continue }
            if trimmed.hasPrefix("✓ ") {
                let (rawPath, _) = Self.splitMolePathAndSize(String(trimmed.dropFirst("✓ ".count)))
                let expanded = Self.expandTilde(rawPath, home: home)
                if Self.normalizedPath(expanded) == expectedNorm {
                    matchedExpected = true
                }
            } else if effectiveLine.hasPrefix("◎ ") {
                appHeaderCount += 1
            }
        }
        return appHeaderCount == 1 && matchedExpected
    }

    /// Runs `mo uninstall` inside a macOS PTY via `/usr/bin/script -qF /dev/null` so Mole's TTY confirmation
    /// and Touch ID / sudo flows operate natively without unsafe `fork()` inside SwiftUI.
    private func runMoleUninstall(
        moPath: String,
        arguments: [String],
        expectedAppPath: String,
        appDisplayName: String,
        passwordProvider: @escaping @Sendable (String, Int) async -> String?,
        timeoutSeconds: Double = 600
    ) async -> MoleRunResult {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/usr/bin/script")
                proc.arguments = ["-qF", "/dev/null", moPath] + arguments
                proc.environment = ShellRunner.subprocessEnvironment(extra: ["TERM": "dumb"])

                let inPipe = Pipe()
                let outPipe = Pipe()
                // Prevent SIGPIPE if child exits right before a PTY write.
                _ = fcntl(inPipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
                proc.standardInput = inPipe
                proc.standardOutput = outPipe
                proc.standardError = outPipe

                let lock = NSLock()
                let writeQueue = DispatchQueue(label: "com.mirix.mole.uninstall.stdin")
                let eofGroup = DispatchGroup()
                eofGroup.enter()
                var eofSignaled = false
                var inputClosed = false
                var collected = Data()
                var confirmScheduled = false
                var confirmSent = false
                var previewMismatchAbort = false
                var passwordInFlight = false
                var handledPasswordByteOffset = 0
                var passwordAttempts = 0
                var userCancelled = false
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
                let writeToStdinSync: (Data) -> Void = { data in
                    writeQueue.sync {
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
                let finish: (MoleRunResult) -> Void = { result in
                    lock.lock()
                    defer { lock.unlock() }
                    guard !resumed else { return }
                    resumed = true
                    continuation.resume(returning: result)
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

                    var shouldSendConfirm = false
                    var shouldAbortMismatch = false
                    var passwordAttemptToRun: Int? = nil

                    lock.lock()
                    collected.append(chunk)
                    let chunkText = ShellRunner.stripANSI(String(decoding: chunk, as: UTF8.self))

                    if !confirmScheduled && chunkText.contains("Enter confirm") {
                        let fullText = ShellRunner.stripANSI(String(decoding: collected, as: UTF8.self))
                        confirmScheduled = true
                        if self.livePreviewMatchesExpectedApp(fullText, expectedAppPath: expectedAppPath) {
                            shouldSendConfirm = true
                        } else {
                            previewMismatchAbort = true
                            shouldAbortMismatch = true
                        }
                    } else if !confirmScheduled && collected.count >= 64 {
                        // Catch `"Enter confirm"` split across two adjacent chunks without regex-scanning the whole buffer.
                        let tailLen = min(collected.count, 512)
                        let tailSlice = collected.suffix(tailLen)
                        let tailText = ShellRunner.stripANSI(String(decoding: tailSlice, as: UTF8.self))
                        if tailText.contains("Enter confirm") {
                            let fullText = ShellRunner.stripANSI(String(decoding: collected, as: UTF8.self))
                            confirmScheduled = true
                            if self.livePreviewMatchesExpectedApp(fullText, expectedAppPath: expectedAppPath) {
                                shouldSendConfirm = true
                            } else {
                                previewMismatchAbort = true
                                shouldAbortMismatch = true
                            }
                        }
                    } else if confirmSent && !passwordInFlight && passwordAttempts < 3 && collected.count > handledPasswordByteOffset {
                        let unseenData = collected.subdata(in: handledPasswordByteOffset..<collected.count)
                        let unseen = ShellRunner.stripANSI(String(decoding: unseenData, as: UTF8.self))
                        if Self.looksLikeSudoPasswordPrompt(unseen) {
                            passwordInFlight = true
                            passwordAttempts += 1
                            handledPasswordByteOffset = collected.count
                            passwordAttemptToRun = passwordAttempts
                        }
                    }
                    lock.unlock()

                    if shouldAbortMismatch {
                        writeToStdinSync(Data([0x1B]))
                        if proc.isRunning { proc.terminate() }
                        return
                    }

                    if shouldSendConfirm {
                        // Allow Mole's drain_pending_input (perl 10ms idle drain) to finish before sending Enter.
                        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.25) {
                            guard proc.isRunning else { return }
                            lock.lock()
                            confirmSent = true
                            handledPasswordByteOffset = collected.count
                            lock.unlock()
                            writeToStdin(Data("\n".utf8))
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
                            let password = await passwordProvider(appDisplayName, attempt)
                            lock.withLock {
                                if timerSuspended {
                                    timer.schedule(deadline: .now() + timeoutSeconds)
                                    timer.resume()
                                    timerSuspended = false
                                }
                            }
                            if let password {
                                // Clear passwordInFlight BEFORE writing so an immediate sudo retry prompt is never missed.
                                lock.withLock {
                                    passwordInFlight = false
                                }
                                writeToStdin(Data((password + "\n").utf8))
                            } else {
                                lock.withLock {
                                    userCancelled = true
                                    passwordInFlight = false
                                }
                                writeToStdinSync(Data([0x03]))
                                if proc.isRunning {
                                    proc.terminate()
                                }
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

                    lock.lock()
                    let rawOutput = ShellRunner.stripANSI(String(decoding: collected, as: UTF8.self))
                    let output = previewMismatchAbort
                        ? "Failed: Live Mole preview did not uniquely match \(appDisplayName); uninstall aborted"
                        : rawOutput
                    let wasCancelled = userCancelled
                    lock.unlock()

                    finish(MoleRunResult(exitCode: proc.terminationStatus, output: output, cancelled: wasCancelled))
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
                    finish(MoleRunResult(exitCode: -1, output: error.localizedDescription, cancelled: false))
                }
            }
        }
    }

    @MainActor
    private static func promptForAdminPassword(appName: String, attempt: Int) -> String? {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "Administrator Privileges Required"
        alert.informativeText = attempt > 1
            ? "Incorrect password. Enter your macOS password to uninstall \(appName)."
            : "Mole needs administrator privileges to uninstall \(appName) and its system files."
        alert.addButton(withTitle: "Uninstall")
        alert.addButton(withTitle: "Cancel")

        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.placeholderString = "Password"
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        defer { field.stringValue = "" }

        let response = alert.runModal()
        guard response == .alertFirstButtonReturn else { return nil }
        return field.stringValue
    }

    private static func looksLikeSudoPasswordPrompt(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.hasSuffix("Password:")
    }

    private static func extractFailureReason(from output: String, exitCode: Int32) -> String {
        for rawLine in output.components(separatedBy: .newlines).reversed() {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            if line.contains("Admin access denied") {
                return "Administrator authorization denied"
            }
            if let range = line.range(of: "Uninstall aborted:", options: .caseInsensitive) {
                let msg = String(line[range.upperBound...]).trimmingCharacters(in: .whitespaces)
                if !msg.isEmpty { return msg }
            }
            if line.localizedCaseInsensitiveContains("requires the official")
                || line.localizedCaseInsensitiveContains("cannot be removed safely") {
                return line
            }
            if let range = line.range(of: "Failed:", options: .caseInsensitive) {
                let msg = String(line[range.upperBound...]).trimmingCharacters(in: .whitespaces)
                if !msg.isEmpty { return msg }
            }
            if line.localizedCaseInsensitiveContains("still running") {
                return "Application is still running"
            }
            if line.localizedCaseInsensitiveContains("permission denied") {
                return "Permission denied"
            }
        }
        return exitCode == 0 ? "Application could not be removed" : "Mole uninstall exited with status \(exitCode)"
    }

    private static func normalizedPath(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.path
    }

    private static func expandTilde(_ path: String, home: String) -> String {
        if path == "~" { return home }
        if path.hasPrefix("~/") {
            return home + String(path.dropFirst(1))
        }
        return path
    }

    private static func splitMolePathAndSize(_ content: String) -> (path: String, bytes: Int64?) {
        let trimmed = content.trimmingCharacters(in: .whitespaces)
        if let range = trimmed.range(of: " · ", options: .backwards) {
            let candidateSize = String(trimmed[range.upperBound...]).trimmingCharacters(in: .whitespaces)
            if let parsed = ShellRunner.parseHumanBytesIfValid(candidateSize) {
                let path = String(trimmed[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
                return (path, parsed)
            }
        }
        return (trimmed, nil)
    }

    private static func classifyLeftoverKind(path: String, moleSection: MoleUninstallSection) -> LeftoverKind {
        if path.contains("/var/folders/") { return .tempCache }
        if path.contains("/Library/HTTPStorages/") { return .httpStorage }
        if path.contains("/Library/Cookies/") { return .cookies }
        if path.contains("com.apple.sharedfilelist") { return .sharedFileList }
        if path.contains("/Library/Caches/") { return .cache }
        if path.contains("/Library/WebKit/") { return .webKit }
        if path.contains("/Library/Logs/DiagnosticReports/") { return .diagnostics }
        if path.contains("/Library/Logs/") { return .logs }
        if path.contains("/Library/Saved Application State/") { return .savedState }
        if path.contains("/Library/LaunchAgents/") || path.contains("/Library/LaunchDaemons/") { return .launchAgent }
        if path.contains("/Library/Application Scripts/") { return .appScripts }
        if path.contains("/Library/Group Containers/") { return .groupContainer }
        if path.contains("/Library/Containers/") { return .container }
        if path.contains("/Library/Preferences/") { return .preferences }
        if path.contains("/private/var/db/receipts/") || path.contains("/var/db/receipts/") { return .receipts }
        if path.contains("/Library/Application Support/") { return .appSupport }
        if moleSection == .reviewOnly { return .reviewOnly }
        if moleSection == .systemAuto || path.hasPrefix("/Library/") { return .systemData }
        return .appSupport
    }

    func checkHomebrewUpdates() async -> [AppUpdateItem] {
        guard let brew = ShellRunner.brewPath else { return [] }
        let res = await ShellRunner.run(
            executable: brew,
            arguments: ["outdated", "--cask", "--json=v2"],
            timeoutSeconds: 30
        )
        guard res.exitCode == 0, let data = res.stdout.data(using: .utf8) else { return [] }

        struct BrewOutdatedJSON: Decodable {
            struct CaskItem: Decodable {
                let name: String
                let installed_versions: [String]
                let current_version: String
            }
            let casks: [CaskItem]?
        }

        guard let parsed = try? JSONDecoder().decode(BrewOutdatedJSON.self, from: data),
              let casks = parsed.casks else {
            return []
        }

        return casks.map { cask in
            let niceName = cask.name
                .replacingOccurrences(of: "-", with: " ")
                .capitalized
            return AppUpdateItem(
                id: cask.name,
                name: niceName,
                token: cask.name,
                currentVersion: cask.installed_versions.first ?? "installed",
                latestVersion: cask.current_version,
                appPath: nil
            )
        }
    }

    func upgradeCask(token: String) async -> Bool {
        guard let brew = ShellRunner.brewPath else { return false }
        let res = await ShellRunner.run(
            executable: brew,
            arguments: ["upgrade", "--cask", token],
            timeoutSeconds: 180
        )
        return res.exitCode == 0
    }

    func scanStartupItems() async -> [StartupItem] {
        let launchctlRes = await ShellRunner.run(executable: "/bin/launchctl", arguments: ["list"], timeoutSeconds: 10)
        var runningLabels = Set<String>()
        for line in launchctlRes.stdout.components(separatedBy: .newlines) {
            let parts = line.split(whereSeparator: { $0 == "\t" || $0 == " " })
            if parts.count >= 3 {
                let pid = String(parts[0])
                let label = String(parts[2])
                if pid != "-" {
                    runningLabels.insert(label)
                }
            }
        }

        let runningCopy = runningLabels
        return await Task.detached(priority: .userInitiated) {
            let locations: [(String, String)] = [
                ("User", "\(self.home)/Library/LaunchAgents"),
                ("System", "/Library/LaunchAgents"),
                ("Daemon", "/Library/LaunchDaemons")
            ]
            var results: [StartupItem] = []

            for (scope, dir) in locations {
                guard let entries = try? self.fm.contentsOfDirectory(atPath: dir) else { continue }
                for entry in entries where entry.hasSuffix(".plist") {
                    let full = "\(dir)/\(entry)"
                    guard let dict = NSDictionary(contentsOfFile: full) else { continue }
                    let label = (dict["Label"] as? String) ?? entry.replacingOccurrences(of: ".plist", with: "")
                    var program = (dict["Program"] as? String) ?? ""
                    if program.isEmpty, let args = dict["ProgramArguments"] as? [String], let first = args.first {
                        program = first
                    }
                    let disabled = (dict["Disabled"] as? Bool) ?? false
                    results.append(StartupItem(
                        id: full,
                        label: label,
                        program: ShellRunner.displayPath(program),
                        plistPath: full,
                        scope: scope,
                        isEnabled: !disabled,
                        isRunning: runningCopy.contains(label)
                    ))
                }
            }
            return results.sorted { $0.label.lowercased() < $1.label.lowercased() }
        }.value
    }

    func toggleStartupItem(_ item: StartupItem, enable: Bool) async -> Bool {
        guard item.scope == "User" else { return false }
        let uid = getuid()
        let args = enable
            ? ["bootstrap", "gui/\(uid)", item.plistPath]
            : ["bootout", "gui/\(uid)", item.plistPath]
        let res = await ShellRunner.run(executable: "/bin/launchctl", arguments: args, timeoutSeconds: 10)
        return res.exitCode == 0
    }

    private func spotlightLastUsedDate(for path: String) -> Date? {
        guard let item = MDItemCreate(kCFAllocatorDefault, path as CFString),
              let value = MDItemCopyAttribute(item, kMDItemLastUsedDate) else {
            return nil
        }
        return value as? Date
    }
}
