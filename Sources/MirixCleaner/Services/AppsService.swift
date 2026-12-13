import Foundation
import AppKit

final class AppsService: @unchecked Sendable {
    private let fm = FileManager.default
    private var home: String { fm.homeDirectoryForCurrentUser.path }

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

        return await Task.detached(priority: .userInitiated) {
            let searchDirs = ["/Applications", "\(self.home)/Applications"]
            let brewTokens = self.installedHomebrewCaskTokens()
            var results: [InstalledApp] = []
            var seen = Set<String>()

            for dir in searchDirs {
                guard let entries = try? self.fm.contentsOfDirectory(atPath: dir) else { continue }
                for entry in entries where entry.hasSuffix(".app") {
                    let fullPath = "\(dir)/\(entry)"
                    guard !seen.contains(fullPath) else { continue }
                    seen.insert(fullPath)

                    let plistPath = "\(fullPath)/Contents/Info.plist"
                    let dict = NSDictionary(contentsOfFile: plistPath)
                    let rawName = entry.replacingOccurrences(of: ".app", with: "")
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

                    let normalizedToken = rawName.lowercased().replacingOccurrences(of: " ", with: "-")
                    let compactToken = rawName.lowercased().replacingOccurrences(of: " ", with: "")
                    let isBrew = brewTokens.contains(normalizedToken) || brewTokens.contains(compactToken)
                    let isAppStore = self.fm.fileExists(atPath: "\(fullPath)/Contents/_MASReceipt/receipt")

                    let primaryItem = AppLeftoverItem(
                        kind: .application,
                        path: fullPath,
                        displayPath: fullPath,
                        sizeBytes: size,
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
                        leftovers: [primaryItem],
                        leftoversScanned: false
                    ))
                }
            }
            return results.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        }.value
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

    func scanLeftovers(for app: InstalledApp) async -> [AppLeftoverItem] {
        await Task.detached(priority: .userInitiated) {
            var items: [AppLeftoverItem] = [
                AppLeftoverItem(
                    kind: .application,
                    path: app.path,
                    displayPath: app.path,
                    sizeBytes: app.appSizeBytes,
                    isSelected: true
                )
            ]
            var seenPaths = Set<String>([app.path])

            func addIfFound(kind: LeftoverKind, path: String) {
                guard !seenPaths.contains(path), self.fm.fileExists(atPath: path) else { return }
                seenPaths.insert(path)
                let size = ShellRunner.deepSize(atPath: path)
                items.append(AppLeftoverItem(
                    kind: kind,
                    path: path,
                    displayPath: ShellRunner.displayPath(path),
                    sizeBytes: size,
                    isSelected: !kind.isUserData
                ))
            }

            let bid = app.bundleID
            let appName = app.name
            let cleanName = appName.replacingOccurrences(of: " ", with: "")
            let tokens: [String] = Array(Set([bid, appName, cleanName].filter { $0.count >= 4 }))

            // 1. /private/var/folders temporary caches & temp dirs
            if !bid.isEmpty {
                let userTemp = NSTemporaryDirectory() // /var/folders/xx/yyyy/T/
                let userVarRoot = (userTemp as NSString).deletingLastPathComponent
                for sub in ["C", "T"] {
                    let subDir = "\(userVarRoot)/\(sub)"
                    if let entries = try? self.fm.contentsOfDirectory(atPath: subDir) {
                        for e in entries where e.lowercased().hasPrefix(bid.lowercased()) {
                            addIfFound(kind: .tempCache, path: "\(subDir)/\(e)")
                        }
                    }
                }
            }

            // 2. ~/Library/HTTPStorages
            if !bid.isEmpty {
                addIfFound(kind: .httpStorage, path: "\(self.home)/Library/HTTPStorages/\(bid)")
                addIfFound(kind: .httpStorage, path: "\(self.home)/Library/HTTPStorages/\(bid).binarycookies")
            }

            // 3. Shared File List
            if !bid.isEmpty {
                let sflDir = "\(self.home)/Library/Application Support/com.apple.sharedfilelist/com.apple.LSSharedFileList.ApplicationRecentDocuments"
                if let entries = try? self.fm.contentsOfDirectory(atPath: sflDir) {
                    for e in entries where e.lowercased().hasPrefix(bid.lowercased()) {
                        addIfFound(kind: .sharedFileList, path: "\(sflDir)/\(e)")
                    }
                }
            }

            // 4. Caches, WebKit, Saved State, Logs, LaunchAgents
            for token in tokens {
                addIfFound(kind: .cache, path: "\(self.home)/Library/Caches/\(token)")
                addIfFound(kind: .webKit, path: "\(self.home)/Library/WebKit/\(token)")
                addIfFound(kind: .logs, path: "\(self.home)/Library/Logs/\(token)")
            }
            if !bid.isEmpty {
                addIfFound(kind: .savedState, path: "\(self.home)/Library/Saved Application State/\(bid).savedState")
                let laDir = "\(self.home)/Library/LaunchAgents"
                if let entries = try? self.fm.contentsOfDirectory(atPath: laDir) {
                    for e in entries where e.lowercased().contains(bid.lowercased()) {
                        addIfFound(kind: .launchAgent, path: "\(laDir)/\(e)")
                    }
                }
            }

            // 5. Electron caches inside Application Support
            let supportDir = "\(self.home)/Library/Application Support"
            for candidateName in Set([appName, bid, cleanName].filter { $0.count >= 3 }) {
                let appSupp = "\(supportDir)/\(candidateName)"
                if self.fm.fileExists(atPath: appSupp) {
                    for electronSub in ["Crashpad", "blob_storage", "Code Cache", "GPUCache", "Cache", "CachedData"] {
                        addIfFound(kind: .electronCache, path: "\(appSupp)/\(electronSub)")
                    }
                    // The full Application Support folder itself goes into "more to review" (user data)
                    addIfFound(kind: .appSupport, path: appSupp)
                }
            }

            // 6. Preferences, Containers, Group Containers ("more to review" user data)
            if !bid.isEmpty {
                addIfFound(kind: .preferences, path: "\(self.home)/Library/Preferences/\(bid).plist")
                addIfFound(kind: .container, path: "\(self.home)/Library/Containers/\(bid)")
                let gcDir = "\(self.home)/Library/Group Containers"
                if let entries = try? self.fm.contentsOfDirectory(atPath: gcDir) {
                    for e in entries where e.lowercased().contains(bid.lowercased()) {
                        addIfFound(kind: .groupContainer, path: "\(gcDir)/\(e)")
                    }
                }
            }

            return items
        }.value
    }

    func uninstallApps(_ apps: [InstalledApp]) async -> (removedCount: Int, freedBytes: Int64) {
        // Quit running apps on main thread first
        await MainActor.run {
            for app in apps where !app.bundleID.isEmpty {
                let running = NSRunningApplication.runningApplications(withBundleIdentifier: app.bundleID)
                for proc in running {
                    proc.terminate()
                }
            }
        }
        try? await Task.sleep(nanoseconds: 350_000_000)

        return await Task.detached(priority: .userInitiated) {
            var removedApps = 0
            var freed: Int64 = 0
            for app in apps {
                let targets = app.leftovers.filter(\.isSelected)
                var appRemoved = false
                for item in targets {
                    if ShellRunner.removeItem(atPath: item.path, moveToTrash: true) {
                        freed += item.sizeBytes
                        if item.kind == .application {
                            appRemoved = true
                        }
                    }
                }
                if appRemoved {
                    removedApps += 1
                }
            }
            return (removedApps, freed)
        }.value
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
