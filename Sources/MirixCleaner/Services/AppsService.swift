import Foundation
import AppKit
import Darwin
import Security

struct UninstallExecutionResult: Sendable {
    let removedCount: Int
    let freedBytes: Int64
    let failedApps: [(name: String, reason: String)]
    let cancelled: Bool
    let usedMole: Bool
    let usedAdminRemoval: Bool

    init(
        removedCount: Int,
        freedBytes: Int64,
        failedApps: [(name: String, reason: String)],
        cancelled: Bool,
        usedMole: Bool,
        usedAdminRemoval: Bool = false
    ) {
        self.removedCount = removedCount
        self.freedBytes = freedBytes
        self.failedApps = failedApps
        self.cancelled = cancelled
        self.usedMole = usedMole
        self.usedAdminRemoval = usedAdminRemoval
    }
}

final class AppsService: @unchecked Sendable {
    private static let parallelWorkerLimit = 8

    private struct HomebrewCaskMap: Sendable {
        /// Exact normalized `.app` path -> Homebrew cask token (from Caskroom symlinks).
        let byAppPath: [String: String]
        /// Fallback lowercase/compact token -> cask token (only for casks without a live `.app` symlink).
        let fallbackByKey: [String: String]
    }

    private struct AppCandidate: Sendable {
        let fullPath: String
        let normPath: String
        let rawName: String
        let finalName: String
        let bundleID: String
        let version: String
        let isMenuBarApp: Bool
        let isRunning: Bool
        let caskToken: String?
        let isAppStore: Bool
    }

    private struct CodeSigningMetadata: Sendable {
        let teamIdentifier: String?
        let applicationGroups: [String]
    }

    private struct LeftoverCandidate: Sendable {
        let kind: LeftoverKind
        let path: String
        let normPath: String
        let section: MoleUninstallSection
        let isSelected: Bool
    }

    private static let genericNames: Set<String> = [
        "app", "apps", "helper", "code", "notes", "mail", "books", "music",
        "photos", "files", "clock", "local", "docker", "home", "data", "cache",
        "caches", "logs", "log", "temp", "tmp", "test", "sync", "cloud", "drive",
        "chat", "work", "team", "play", "news", "maps", "tips", "time", "text",
        "edit", "view", "find", "info", "menu", "tool", "tools", "agent", "daemon",
        "server", "client", "update", "updater", "install", "installer", "launcher",
        "viewer", "player", "reader", "writer", "browser", "finder", "safari",
        "system", "macos", "apple", "mac", "os", "desktop", "mobile", "studio",
        "preview", "beta", "alpha", "nightly", "canary", "dev", "insider",
        "insiders", "edge", "stable", "release", "rc", "lts", "library", "support",
        "preferences", "config", "share", "user", "users", "default", "common",
        "shared", "main", "core", "base", "util", "utils"
    ]

    /// Names that are never safe even for exact `Application Support`/`Caches` name-only matching.
    private static let ultraGenericExactNames: Set<String> = [
        "app", "apps", "helper", "home", "data", "cache", "caches", "logs", "log",
        "temp", "tmp", "default", "common", "shared", "system", "macos", "apple",
        "config", "share", "library", "support", "preferences"
    ]

    /// Mega-vendor names blocked as the result of stripping a channel suffix (e.g. "Microsoft Edge" -> "Microsoft").
    private static let vendorNames: Set<String> = [
        "microsoft", "google", "apple", "adobe", "mozilla", "jetbrains", "oracle",
        "cisco", "amazon", "meta", "facebook", "dropbox", "atlassian", "github",
        "gitlab", "openai", "anthropic", "valve", "unity", "epic", "nvidia", "intel",
        "amd", "logitech", "razer", "sony", "samsung", "opera", "brave"
    ]

    /// Independent CLI/dotfile tool roots never touched via XDG discovery.
    private static let independentCLIRoots: Set<String> = [
        "git", "ssh", "gnupg", "gpg", "cargo", "rustup", "npm", "nvm", "node",
        "pnpm", "yarn", "bun", "deno", "docker", "colima", "podman", "orbstack",
        "claude", "gemini", "codex", "t3", "cursor", "vscode", "code", "gh",
        "gcloud", "aws", "azure", "kube", "kubectl", "helm", "terraform", "ansible",
        "vim", "nvim", "neovim", "emacs", "tmux", "zsh", "bash", "fish", "starship",
        "brew", "homebrew", "pip", "pipx", "poetry", "uv", "conda", "pyenv", "rbenv",
        "rvm", "go", "golang", "maven", "gradle", "java", "sdkman", "composer", "php",
        "ruby", "python", "python3", "perl", "swift", "xcode", "mole", "config",
        "cache", "local", "share", "fonts", "fontconfig", "gtk-3.0", "gtk-4.0",
        "qt5ct", "qt6ct", "htop", "btop", "curl", "wget", "httpie", "jq", "yq",
        "rg", "ripgrep", "fd", "bat", "eza", "fzf", "zoxide", "direnv", "mise",
        "asdf", "op", "1password", "bitwarden", "raycast", "ghostty", "alacritty",
        "kitty", "wezterm"
    ]

    private static let channelSuffixes: [String] = [
        "Developer Edition",
        "Technology Preview",
        "Insiders",
        "Insider",
        "Nightly",
        "Preview",
        "Canary",
        "Release",
        "Stable",
        "Alpha",
        "Beta",
        "Edge",
        "Dev",
        "LTS",
        "RC"
    ]

    private static let channelBundleTokens: [String] = [
        "canary", "beta", "nightly", "dev", "insiders", "insider", "preview", "alpha"
    ]

    private static let sharedFrameworkBundleIDPrefixes: [String] = [
        "com.apple.",
        "org.sparkle-project.",
        "com.electron.",
        "io.sentry.",
        "com.plausiblelabs.",
        "com.google.keystone.",
        "org.chromium."
    ]

    private static let knownBrowserVendorDirs: Set<String> = [
        "google", "bravesoftware", "microsoft", "mozilla", "chromium", "vivaldi",
        "opera software", "yandex", "arc", "zen", "comet", "dia", "helium",
        "torproject", "waterfox", "librewolf", "floorp"
    ]

    private static let caskroomRoots = ["/opt/homebrew/Caskroom", "/usr/local/Caskroom"]

    private var home: String { FileManager.default.homeDirectoryForCurrentUser.path }

    // MARK: - Phase 1: Fast App Discovery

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
                    paths.insert(Self.normalizedPath(path))
                }
            }
            return (bids, paths)
        }

        let homePath = self.home
        let candidates: [AppCandidate] = await Self.runOffCooperativePool {
            let fm = FileManager.default
            let caskMap = Self.buildHomebrewCaskMap()
            let searchDirs = ["/Applications", "\(homePath)/Applications"]
            var discovered: [AppCandidate] = []
            var seen = Set<String>()

            for dir in searchDirs {
                guard let entries = try? fm.contentsOfDirectory(atPath: dir) else { continue }
                for entry in entries where entry.hasSuffix(".app") {
                    let fullPath = "\(dir)/\(entry)"
                    let normPath = Self.normalizedPath(fullPath)
                    guard seen.insert(normPath).inserted else { continue }

                    let dict = NSDictionary(contentsOfFile: "\(fullPath)/Contents/Info.plist")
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
                        if let s = dict?["LSUIElement"] as? String {
                            return s == "1" || s.lowercased() == "true"
                        }
                        return false
                    }()

                    // Skip self so user doesn't accidentally uninstall Mirix Cleaner from itself
                    if bundleID == "com.mirix.cleaner" || rawName == "Mirix Cleaner" { continue }

                    let finalName = displayName.isEmpty ? rawName : displayName
                    let isRunning = runningInfo.paths.contains(normPath)
                        || (!bundleID.isEmpty && runningInfo.bundleIDs.contains(bundleID.lowercased()))

                    let normalizedToken = rawName.lowercased().replacingOccurrences(of: " ", with: "-")
                    let compactToken = rawName.lowercased().replacingOccurrences(of: " ", with: "")
                    let exactCaskToken = caskMap.byAppPath[normPath]
                    let caskToken = exactCaskToken
                        ?? caskMap.fallbackByKey[normalizedToken]
                        ?? caskMap.fallbackByKey[compactToken]

                    let isAppStore = Self.pathExists("\(fullPath)/Contents/_MASReceipt/receipt")

                    discovered.append(AppCandidate(
                        fullPath: fullPath,
                        normPath: normPath,
                        rawName: rawName,
                        finalName: finalName,
                        bundleID: bundleID,
                        version: version,
                        isMenuBarApp: isMenuBarApp,
                        isRunning: isRunning,
                        caskToken: caskToken,
                        isAppStore: isAppStore
                    ))
                }
            }
            return discovered
        }

        // Size all .app bundles and read shallow metadata in parallel (bounded to 8 workers)
        let scanned = await Self.boundedMap(candidates, maxConcurrency: Self.parallelWorkerLimit) { candidate -> InstalledApp? in
            let sizePath: String
            if Self.isSymlink(candidate.fullPath) {
                let resolved = URL(fileURLWithPath: candidate.fullPath).resolvingSymlinksInPath().path
                guard Self.pathIsDirectory(resolved) else { return nil }
                sizePath = resolved
            } else {
                sizePath = candidate.fullPath
            }
            let size = FastDiskScanner.directorySizeSingleThread(atPath: sizePath)
            // Skip tiny URL-handler stubs (< 100 KB) so Installed Apps matches real applications
            guard size >= 100_000 else { return nil }

            let url = URL(fileURLWithPath: candidate.fullPath)
            let rv = try? url.resourceValues(forKeys: [
                .creationDateKey,
                .contentModificationDateKey,
                .addedToDirectoryDateKey
            ])
            let installedDate = rv?.addedToDirectoryDate ?? rv?.creationDate ?? rv?.contentModificationDate

            let recentActivity = Self.probeRecentActivityShallow(
                home: homePath,
                appName: candidate.finalName,
                rawName: candidate.rawName,
                bundleID: candidate.bundleID,
                appPath: candidate.fullPath
            )
            let lastUsedDate = recentActivity ?? rv?.contentModificationDate

            let primaryItem = AppLeftoverItem(
                kind: .application,
                path: candidate.fullPath,
                displayPath: candidate.fullPath,
                sizeBytes: size,
                moleSection: .autoRemove,
                isSelected: true
            )

            return InstalledApp(
                id: candidate.fullPath,
                name: candidate.finalName,
                bundleID: candidate.bundleID,
                version: candidate.version,
                path: candidate.fullPath,
                appSizeBytes: size,
                dataSizeBytes: 0,
                lastUsedDate: lastUsedDate,
                installedDate: installedDate,
                isRunning: candidate.isRunning,
                isMenuBarApp: candidate.isMenuBarApp,
                isHomebrewCask: candidate.caskToken != nil,
                isAppStore: candidate.isAppStore,
                moUninstallName: candidate.caskToken,
                moleVerifiedTarget: nil,
                leftovers: [primaryItem],
                leftoversScanned: false
            )
        }

        return scanned
            .compactMap { $0 }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    // MARK: - Phase 2: Non-Blocking Data Size Enrichment

    func enrichAppDataSizes(for apps: [InstalledApp]) async -> [String: Int64] {
        let homePath = self.home
        struct DataProbeTarget: Sendable {
            let appID: String
            let name: String
            let rawName: String
            let bundleID: String
        }
        let targets = apps.map { app in
            DataProbeTarget(
                appID: app.id,
                name: app.name,
                rawName: URL(fileURLWithPath: app.path).deletingPathExtension().lastPathComponent,
                bundleID: app.bundleID
            )
        }

        let pairs = await Self.boundedMap(targets, maxConcurrency: Self.parallelWorkerLimit) { target -> (String, Int64) in
            var seen = Set<String>()
            var total: Int64 = 0

            let supportCandidates = Set([target.name, target.rawName, target.bundleID].filter {
                $0.count >= 3 && Self.isSafeToken($0)
            })
            for candidate in supportCandidates {
                let supp = "\(homePath)/Library/Application Support/\(candidate)"
                let norm = Self.normalizedPath(supp)
                if seen.insert(norm).inserted, Self.pathExists(supp) {
                    total += FastDiskScanner.directorySizeSingleThread(atPath: supp)
                }
            }

            if Self.isValidBundleID(target.bundleID) {
                let container = "\(homePath)/Library/Containers/\(target.bundleID)"
                let norm = Self.normalizedPath(container)
                if seen.insert(norm).inserted, Self.pathExists(container) {
                    total += FastDiskScanner.directorySizeSingleThread(atPath: container)
                }
            }

            return (target.appID, total)
        }

        var result: [String: Int64] = [:]
        result.reserveCapacity(pairs.count)
        for (id, bytes) in pairs where bytes > 0 {
            result[id] = bytes
        }
        return result
    }

    // MARK: - Native Leftover Discovery

    func scanLeftovers(for app: InstalledApp) async -> (items: [AppLeftoverItem], verifiedTarget: String?) {
        let homePath = self.home
        var candidates: [LeftoverCandidate] = await Self.runOffCooperativePool {
            Self.discoverLeftoverCandidates(for: app, home: homePath)
        }

        let matchedBOMPaths = candidates
            .filter { $0.kind == .receipts && $0.path.hasSuffix(".bom") }
            .map(\.path)
        if !matchedBOMPaths.isEmpty {
            let primaryNorm = Self.normalizedPath(app.path)
            let existingNorms = Set(candidates.map(\.normPath))
            let bomExtras = await Self.discoverBOMLeftovers(
                bomPaths: matchedBOMPaths,
                primaryNormPath: primaryNorm,
                existingNormPaths: existingNorms
            )
            candidates.append(contentsOf: bomExtras)
        }

        let sizedItems = await Self.boundedMap(candidates, maxConcurrency: Self.parallelWorkerLimit) { candidate -> AppLeftoverItem in
            let isPrimary = candidate.kind == .application
            let size = isPrimary
                ? app.appSizeBytes
                : FastDiskScanner.directorySizeSingleThread(atPath: candidate.path)
            return AppLeftoverItem(
                kind: candidate.kind,
                path: candidate.path,
                displayPath: isPrimary ? candidate.path : ShellRunner.displayPath(candidate.path),
                sizeBytes: size,
                moleSection: candidate.section,
                isSelected: candidate.isSelected
            )
        }

        let sorted = sizedItems.sorted { a, b in
            if a.kind == .application && b.kind != .application { return true }
            if b.kind == .application && a.kind != .application { return false }
            let sa = Self.sectionSortRank(a.moleSection)
            let sb = Self.sectionSortRank(b.moleSection)
            if sa != sb { return sa < sb }
            if a.sizeBytes != b.sizeBytes { return a.sizeBytes > b.sizeBytes }
            return a.displayPath.localizedCaseInsensitiveCompare(b.displayPath) == .orderedAscending
        }

        return (sorted, app.moUninstallName ?? app.name)
    }

    private static func discoverLeftoverCandidates(for app: InstalledApp, home: String) -> [LeftoverCandidate] {
        let fm = FileManager.default
        let primaryNorm = normalizedPath(app.path)
        var results: [LeftoverCandidate] = [
            LeftoverCandidate(
                kind: .application,
                path: app.path,
                normPath: primaryNorm,
                section: .autoRemove,
                isSelected: true
            )
        ]
        var seen = Set<String>([primaryNorm])

        func addIfFound(
            _ path: String,
            kind: LeftoverKind? = nil,
            section: MoleUninstallSection,
            isSelected: Bool
        ) {
            if section != .reviewOnly {
                guard ShellRunner.isSafeRemovalPath(path) else { return }
            } else {
                guard path.hasPrefix("/"),
                      !path.contains("\0"),
                      !path.split(separator: "/").contains("..") else {
                    return
                }
            }
            let norm = normalizedPath(path)
            guard !seen.contains(norm), pathExists(path) else { return }
            seen.insert(norm)
            let resolvedKind = kind ?? classifyLeftoverKind(path: path, moleSection: section)
            results.append(LeftoverCandidate(
                kind: resolvedKind,
                path: path,
                normPath: norm,
                section: section,
                isSelected: isSelected
            ))
        }

        /// Reads a directory's entries once and indexes exact lowercase names -> actual on-disk names.
        struct DirIndex {
            let dir: String
            let entries: [String]
            let byLower: [String: String]

            init(_ dir: String) {
                self.dir = dir
                let list = (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []
                self.entries = list
                var map: [String: String] = [:]
                map.reserveCapacity(list.count)
                for e in list {
                    let key = e.lowercased()
                    if map[key] == nil {
                        map[key] = e
                    }
                }
                self.byLower = map
            }

            func path(exact name: String) -> String? {
                guard let actual = byLower[name.lowercased()] else { return nil }
                return "\(dir)/\(actual)"
            }
        }

        let infoPlist = NSDictionary(contentsOfFile: "\(app.path)/Contents/Info.plist")
        let cfBundleName = (infoPlist?["CFBundleName"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let rawName = URL(fileURLWithPath: app.path).deletingPathExtension().lastPathComponent
        let validBundleID = isValidBundleID(app.bundleID) ? app.bundleID : ""
        let signingMeta = readCodeSigningMetadata(appPath: app.path)
        let embeddedBundleIDs = collectEmbeddedBundleIDs(appPath: app.path, excluding: validBundleID)
        var allBundleIDs: [String] = []
        var seenBIDLower = Set<String>()
        if !validBundleID.isEmpty, seenBIDLower.insert(validBundleID.lowercased()).inserted {
            allBundleIDs.append(validBundleID)
        }
        for ebid in embeddedBundleIDs where seenBIDLower.insert(ebid.lowercased()).inserted {
            allBundleIDs.append(ebid)
        }
        let allBundleIDsLower = allBundleIDs.map { $0.lowercased() }

        let siblingAppNames = collectSiblingAppNames(home: home, excludingNormalizedAppPath: primaryNorm)
        let (exactVariants, nonGenericVariants, xdgVariants, strippedVariants) = buildNameVariants(
            displayName: app.name,
            rawName: rawName,
            cfBundleName: cfBundleName,
            bundleID: validBundleID,
            siblingAppNames: siblingAppNames
        )

        let userTemp = URL(fileURLWithPath: NSTemporaryDirectory()).standardizedFileURL
        let userVarRoot = userTemp.deletingLastPathComponent().path

        // Cache directory listings once per directory
        let cachesIdx = DirIndex("\(home)/Library/Caches")
        let appSupportIdx = DirIndex("\(home)/Library/Application Support")
        let appSupportCachesIdx = DirIndex("\(home)/Library/Application Support/Caches")
        let appSupportCrashReporterIdx = DirIndex("\(home)/Library/Application Support/CrashReporter")
        let logsIdx = DirIndex("\(home)/Library/Logs")
        let diagIdx = DirIndex("\(home)/Library/Logs/DiagnosticReports")
        let savedStateIdx = DirIndex("\(home)/Library/Saved Application State")
        let webKitIdx = DirIndex("\(home)/Library/WebKit")
        let webKitContentIdx = DirIndex("\(home)/Library/WebKit/com.apple.WebKit.WebContent")
        let httpStoragesIdx = DirIndex("\(home)/Library/HTTPStorages")
        let cookiesIdx = DirIndex("\(home)/Library/Cookies")
        let scriptsIdx = DirIndex("\(home)/Library/Application Scripts")
        let autosaveIdx = DirIndex("\(home)/Library/Autosave Information")
        let sflIdx = DirIndex("\(home)/Library/Application Support/com.apple.sharedfilelist/com.apple.LSSharedFileList.ApplicationRecentDocuments")
        let bugsnagIdx = DirIndex("\(home)/Library/Application Support/com.bugsnag.Bugsnag")
        let crashlyticsIdx = DirIndex("\(home)/Library/Caches/com.crashlytics.data")
        let plausibleIdx = DirIndex("\(home)/Library/Caches/com.plausiblelabs.crashreporter.data")
        let sentryIdx = DirIndex("\(home)/Library/Caches/SentryCrash")
        let ksCrashIdx = DirIndex("\(home)/Library/Caches/KSCrash")
        let nsurlDownloadsIdx = DirIndex("\(home)/Library/Caches/com.apple.nsurlsessiond/Downloads")
        let userLaunchAgentsIdx = DirIndex("\(home)/Library/LaunchAgents")
        let fileProviderIdx = DirIndex("\(home)/Library/Application Support/FileProvider")
        let containersIdx = DirIndex("\(home)/Library/Containers")
        let daemonContainersIdx = DirIndex("\(home)/Library/Daemon Containers")
        let groupContainersIdx = DirIndex("\(home)/Library/Group Containers")
        let prefsIdx = DirIndex("\(home)/Library/Preferences")
        let prefsByHostIdx = DirIndex("\(home)/Library/Preferences/ByHost")
        let syncedPrefsIdx = DirIndex("\(home)/Library/SyncedPreferences")
        let servicesIdx = DirIndex("\(home)/Library/Services")
        let quickLookIdx = DirIndex("\(home)/Library/QuickLook")
        let userPrefPanesIdx = DirIndex("\(home)/Library/PreferencePanes")
        let sysPrefPanesIdx = DirIndex("/Library/PreferencePanes")
        let internetPluginsIdx = DirIndex("\(home)/Library/Internet Plug-Ins")
        let sysAppSupportIdx = DirIndex("/Library/Application Support")
        let sysCachesIdx = DirIndex("/Library/Caches")
        let sysPrefsIdx = DirIndex("/Library/Preferences")
        let sysLaunchAgentsIdx = DirIndex("/Library/LaunchAgents")
        let sysLaunchDaemonsIdx = DirIndex("/Library/LaunchDaemons")
        let sysHelperToolsIdx = DirIndex("/Library/PrivilegedHelperTools")
        let receiptsIdx = DirIndex("/private/var/db/receipts")

        // 1. User Library Auto-Remove (.autoRemove, isSelected: true)
        for name in exactVariants {
            if let p = cachesIdx.path(exact: name) {
                addIfFound(p, kind: .cache, section: .autoRemove, isSelected: true)
            }
            if let p = logsIdx.path(exact: name) {
                addIfFound(p, kind: .logs, section: .autoRemove, isSelected: true)
            }
            if let p = savedStateIdx.path(exact: "\(name).savedState") {
                addIfFound(p, kind: .savedState, section: .autoRemove, isSelected: true)
            }
        }
        for name in nonGenericVariants {
            if let p = sentryIdx.path(exact: name) {
                addIfFound(p, kind: .cache, section: .autoRemove, isSelected: true)
            }
            if let p = ksCrashIdx.path(exact: name) {
                addIfFound(p, kind: .cache, section: .autoRemove, isSelected: true)
            }
            if let p = cachesIdx.path(exact: "\(name)-updater") {
                addIfFound(p, kind: .cache, section: .autoRemove, isSelected: true)
            }
            if let p = appSupportCachesIdx.path(exact: "\(name)-updater") {
                addIfFound(p, kind: .cache, section: .autoRemove, isSelected: true)
            }
        }

        // DiagnosticReports/<name>* and Application Support/CrashReporter/<name>* (boundary-safe prefix)
        let diagPrefixes = nonGenericVariants.filter { $0.count >= 3 }.map { $0.lowercased() }
        if !diagPrefixes.isEmpty {
            for entry in diagIdx.entries {
                let lower = entry.lowercased()
                if diagPrefixes.contains(where: { matchesNamePrefixBoundary(entryLower: lower, prefixLower: $0) }) {
                    addIfFound("\(diagIdx.dir)/\(entry)", kind: .diagnostics, section: .autoRemove, isSelected: true)
                }
            }
            for entry in appSupportCrashReporterIdx.entries {
                let lower = entry.lowercased()
                if diagPrefixes.contains(where: { matchesNamePrefixBoundary(entryLower: lower, prefixLower: $0) }) {
                    addIfFound("\(appSupportCrashReporterIdx.dir)/\(entry)", kind: .diagnostics, section: .autoRemove, isSelected: true)
                }
            }
        }
        if !allBundleIDsLower.isEmpty {
            for entry in appSupportCrashReporterIdx.entries {
                let lower = entry.lowercased()
                if allBundleIDsLower.contains(where: { matchesBundleIDPrefixBoundary(entryLower: lower, bundleIDLower: $0) }) {
                    addIfFound("\(appSupportCrashReporterIdx.dir)/\(entry)", kind: .diagnostics, section: .autoRemove, isSelected: true)
                }
            }
        }

        for bid in allBundleIDs {
            if let p = cachesIdx.path(exact: bid) {
                addIfFound(p, kind: .cache, section: .autoRemove, isSelected: true)
            }
            if let p = cachesIdx.path(exact: "\(bid).ShipIt") {
                addIfFound(p, kind: .cache, section: .autoRemove, isSelected: true)
            }
            if let p = plausibleIdx.path(exact: bid) {
                addIfFound(p, kind: .cache, section: .autoRemove, isSelected: true)
            }
            if let p = crashlyticsIdx.path(exact: bid) {
                addIfFound(p, kind: .cache, section: .autoRemove, isSelected: true)
            }
            if let p = nsurlDownloadsIdx.path(exact: bid) {
                addIfFound(p, kind: .cache, section: .autoRemove, isSelected: true)
            }
            if let p = logsIdx.path(exact: bid) {
                addIfFound(p, kind: .logs, section: .autoRemove, isSelected: true)
            }
            if let p = savedStateIdx.path(exact: "\(bid).savedState") {
                addIfFound(p, kind: .savedState, section: .autoRemove, isSelected: true)
            }
            if let p = webKitIdx.path(exact: bid) {
                addIfFound(p, kind: .webKit, section: .autoRemove, isSelected: true)
            }
            if let p = webKitContentIdx.path(exact: bid) {
                addIfFound(p, kind: .webKit, section: .autoRemove, isSelected: true)
            }
            if let p = httpStoragesIdx.path(exact: bid) {
                addIfFound(p, kind: .httpStorage, section: .autoRemove, isSelected: true)
            }
            if let p = httpStoragesIdx.path(exact: "\(bid).binarycookies") {
                addIfFound(p, kind: .httpStorage, section: .autoRemove, isSelected: true)
            }
            if let p = cookiesIdx.path(exact: "\(bid).binarycookies") {
                addIfFound(p, kind: .cookies, section: .autoRemove, isSelected: true)
            }
            if let p = scriptsIdx.path(exact: bid) {
                addIfFound(p, kind: .appScripts, section: .autoRemove, isSelected: true)
            }
            if let p = bugsnagIdx.path(exact: bid) {
                addIfFound(p, kind: .appSupport, section: .autoRemove, isSelected: true)
            }
        }

        if !allBundleIDsLower.isEmpty {
            // Autosave Information/<bid>*
            for entry in autosaveIdx.entries {
                let lower = entry.lowercased()
                if allBundleIDsLower.contains(where: { matchesBundleIDBoundary(entryLower: lower, bundleIDLower: $0) }) {
                    addIfFound("\(autosaveIdx.dir)/\(entry)", kind: .savedState, section: .autoRemove, isSelected: true)
                }
            }

            // SharedFileList ApplicationRecentDocuments/<bid>.sfl*
            for entry in sflIdx.entries {
                let lower = entry.lowercased()
                if allBundleIDsLower.contains(where: { lower.hasPrefix("\($0).sfl") }) {
                    addIfFound("\(sflIdx.dir)/\(entry)", kind: .sharedFileList, section: .autoRemove, isSelected: true)
                }
            }

            // /var/folders/.../{C,T}/<bid>*
            for sub in ["C", "T"] {
                let subDir = "\(userVarRoot)/\(sub)"
                guard let entries = try? fm.contentsOfDirectory(atPath: subDir) else { continue }
                for entry in entries {
                    let lower = entry.lowercased()
                    if allBundleIDsLower.contains(where: { matchesBundleIDPrefixBoundary(entryLower: lower, bundleIDLower: $0) }) {
                        addIfFound("\(subDir)/\(entry)", kind: .tempCache, section: .autoRemove, isSelected: true)
                    }
                }
            }
        }

        // ~/Library/LaunchAgents/*.plist (bundleID boundary OR Program/ProgramArguments referencing app.path)
        for entry in userLaunchAgentsIdx.entries where entry.hasSuffix(".plist") {
            let full = "\(userLaunchAgentsIdx.dir)/\(entry)"
            let stemLower = String(entry.dropLast(".plist".count)).lowercased()
            let matchedByBID = allBundleIDsLower.contains { matchesBundleIDBoundary(entryLower: stemLower, bundleIDLower: $0) }
            if matchedByBID || launchPlistReferencesAppPath(full, normalizedAppPath: primaryNorm) {
                addIfFound(full, kind: .launchAgent, section: .autoRemove, isSelected: true)
            }
        }

        // NativeMessagingHosts/*.json referencing app.path
        var nmhDirs: [String] = []
        for entry in appSupportIdx.entries {
            let level1 = "\(appSupportIdx.dir)/\(entry)"
            let nmh1 = "\(level1)/NativeMessagingHosts"
            if pathIsDirectory(nmh1) {
                nmhDirs.append(nmh1)
            }
            if knownBrowserVendorDirs.contains(entry.lowercased()),
               let subEntries = try? fm.contentsOfDirectory(atPath: level1) {
                for sub in subEntries {
                    let nmh2 = "\(level1)/\(sub)/NativeMessagingHosts"
                    if pathIsDirectory(nmh2) {
                        nmhDirs.append(nmh2)
                    }
                }
            }
        }
        for nmhDir in nmhDirs {
            guard let files = try? fm.contentsOfDirectory(atPath: nmhDir) else { continue }
            for file in files where file.hasSuffix(".json") {
                let full = "\(nmhDir)/\(file)"
                if nativeMessagingHostReferencesAppPath(full, normalizedAppPath: primaryNorm) {
                    addIfFound(full, kind: .appSupport, section: .autoRemove, isSelected: true)
                }
            }
        }

        // 2. System Auto-Remove (.systemAuto, isSelected: true)
        for name in nonGenericVariants {
            if let p = sysCachesIdx.path(exact: name) {
                addIfFound(p, kind: .cache, section: .systemAuto, isSelected: true)
            }
        }
        for bid in allBundleIDs {
            if let p = sysCachesIdx.path(exact: bid) {
                addIfFound(p, kind: .cache, section: .systemAuto, isSelected: true)
            }
            if let p = sysPrefsIdx.path(exact: "\(bid).plist") {
                addIfFound(p, kind: .preferences, section: .systemAuto, isSelected: true)
            }
        }
        for entry in sysLaunchAgentsIdx.entries where entry.hasSuffix(".plist") {
            let full = "\(sysLaunchAgentsIdx.dir)/\(entry)"
            let stemLower = String(entry.dropLast(".plist".count)).lowercased()
            let matchedByBID = allBundleIDsLower.contains { matchesBundleIDBoundary(entryLower: stemLower, bundleIDLower: $0) }
            if matchedByBID || launchPlistReferencesAppPath(full, normalizedAppPath: primaryNorm) {
                addIfFound(full, kind: .launchAgent, section: .systemAuto, isSelected: true)
            }
        }
        for entry in sysLaunchDaemonsIdx.entries where entry.hasSuffix(".plist") {
            let full = "\(sysLaunchDaemonsIdx.dir)/\(entry)"
            let stemLower = String(entry.dropLast(".plist".count)).lowercased()
            let matchedByBID = allBundleIDsLower.contains { matchesBundleIDBoundary(entryLower: stemLower, bundleIDLower: $0) }
            if matchedByBID || launchPlistReferencesAppPath(full, normalizedAppPath: primaryNorm) {
                addIfFound(full, kind: .launchAgent, section: .systemAuto, isSelected: true)
            }
        }
        if !allBundleIDsLower.isEmpty {
            for entry in sysHelperToolsIdx.entries {
                let lower = entry.lowercased()
                if allBundleIDsLower.contains(where: { matchesBundleIDBoundary(entryLower: lower, bundleIDLower: $0) }) {
                    addIfFound("\(sysHelperToolsIdx.dir)/\(entry)", kind: .systemData, section: .systemAuto, isSelected: true)
                }
            }
        }
        // /Library/Application Support/<exact bid> is app-specific; name matches stay reviewOnly
        for bid in allBundleIDs {
            if let p = sysAppSupportIdx.path(exact: bid) {
                addIfFound(p, kind: .systemData, section: .systemAuto, isSelected: true)
            }
        }

        // 3. Personal Data Kept by Default (.personalKept, isSelected: false)
        for name in exactVariants {
            if let p = appSupportIdx.path(exact: name) {
                addIfFound(p, kind: .appSupport, section: .personalKept, isSelected: false)
            }
            if let p = prefsIdx.path(exact: "\(name).plist") {
                addIfFound(p, kind: .preferences, section: .personalKept, isSelected: false)
            }
        }
        // Channel/version-stripped base names only ever land in "More to review" (never auto-removed)
        for name in strippedVariants {
            if let p = appSupportIdx.path(exact: name) {
                addIfFound(p, kind: .appSupport, section: .personalKept, isSelected: false)
            }
            if let p = prefsIdx.path(exact: "\(name).plist") {
                addIfFound(p, kind: .preferences, section: .personalKept, isSelected: false)
            }
            if let p = cachesIdx.path(exact: name) {
                addIfFound(p, kind: .cache, section: .personalKept, isSelected: false)
            }
            if let p = logsIdx.path(exact: name) {
                addIfFound(p, kind: .logs, section: .personalKept, isSelected: false)
            }
            if let p = savedStateIdx.path(exact: "\(name).savedState") {
                addIfFound(p, kind: .savedState, section: .personalKept, isSelected: false)
            }
        }

        // Vendor-nested ~/Library/{Application Support,Caches,Logs}/<vendor>/<variant|bid>
        if !validBundleID.isEmpty {
            let parts = validBundleID.split(separator: ".")
            if parts.count >= 3 {
                let vendor = String(parts[1])
                if vendor.count >= 3,
                   !genericNames.contains(vendor.lowercased()) {
                    let vendorSpecs: [(DirIndex, LeftoverKind, MoleUninstallSection, Bool)] = [
                        (appSupportIdx, .appSupport, .personalKept, false),
                        (cachesIdx, .cache, .autoRemove, true),
                        (logsIdx, .logs, .autoRemove, true)
                    ]
                    for (rootIdx, kind, section, defaultSelected) in vendorSpecs {
                        guard let vendorDir = rootIdx.path(exact: vendor) else { continue }
                        let nestedIdx = DirIndex(vendorDir)
                        for name in nonGenericVariants {
                            if let p = nestedIdx.path(exact: name) {
                                addIfFound(p, kind: kind, section: section, isSelected: defaultSelected)
                            }
                        }
                        for name in strippedVariants {
                            if let p = nestedIdx.path(exact: name) {
                                addIfFound(p, kind: kind, section: .personalKept, isSelected: false)
                            }
                        }
                        for bid in allBundleIDs {
                            if let p = nestedIdx.path(exact: bid) {
                                addIfFound(p, kind: kind, section: section, isSelected: defaultSelected)
                            }
                        }
                    }
                }
            }
        }

        for bid in allBundleIDs {
            if let p = appSupportIdx.path(exact: bid) {
                addIfFound(p, kind: .appSupport, section: .personalKept, isSelected: false)
            }
            if let p = fileProviderIdx.path(exact: bid) {
                addIfFound(p, kind: .appSupport, section: .personalKept, isSelected: false)
            }
            if let p = containersIdx.path(exact: bid) {
                addIfFound(p, kind: .container, section: .personalKept, isSelected: false)
            }
            if let p = daemonContainersIdx.path(exact: bid) {
                addIfFound(p, kind: .container, section: .personalKept, isSelected: false)
            }
            if let p = prefsIdx.path(exact: "\(bid).plist") {
                addIfFound(p, kind: .preferences, section: .personalKept, isSelected: false)
            }
            if let p = prefsIdx.path(exact: "\(bid).LSSharedFileList.plist") {
                addIfFound(p, kind: .sharedFileList, section: .personalKept, isSelected: false)
            }
            if let p = prefsIdx.path(exact: bid) {
                addIfFound(p, kind: .preferences, section: .personalKept, isSelected: false)
            }
            if let p = syncedPrefsIdx.path(exact: "\(bid).plist") {
                addIfFound(p, kind: .preferences, section: .personalKept, isSelected: false)
            }
        }

        // Code-signed application-groups entitlements -> ~/Library/Group Containers/<groupID>
        for groupID in signingMeta.applicationGroups {
            let gLower = groupID.lowercased()
            if gLower.hasPrefix("group.com.apple.") && !validBundleID.lowercased().hasPrefix("com.apple.") {
                continue
            }
            if let p = groupContainersIdx.path(exact: groupID) {
                addIfFound(p, kind: .groupContainer, section: .personalKept, isSelected: false)
            }
        }
        // Team-ID-prefixed Group Containers matching <teamID>.<bundleID>*
        if let teamID = signingMeta.teamIdentifier, !allBundleIDsLower.isEmpty {
            let teamPrefix = "\(teamID.lowercased())."
            for entry in groupContainersIdx.entries {
                let lower = entry.lowercased()
                guard lower.hasPrefix(teamPrefix) else { continue }
                let rest = String(lower.dropFirst(teamPrefix.count))
                if allBundleIDsLower.contains(where: { matchesBundleIDPrefixBoundary(entryLower: rest, bundleIDLower: $0) }) {
                    addIfFound("\(groupContainersIdx.dir)/\(entry)", kind: .groupContainer, section: .personalKept, isSelected: false)
                }
            }
        }

        if !allBundleIDsLower.isEmpty {
            let bidSet = Set(allBundleIDsLower)
            // UUID containers whose .com.apple.containermanagerd.metadata.plist MCMMetadataIdentifier matches
            for entry in containersIdx.entries where isUUIDString(entry) {
                let containerPath = "\(containersIdx.dir)/\(entry)"
                let metaPath = "\(containerPath)/.com.apple.containermanagerd.metadata.plist"
                if let meta = NSDictionary(contentsOfFile: metaPath),
                   let ident = (meta["MCMMetadataIdentifier"] as? String)?.lowercased(),
                   bidSet.contains(ident) {
                    addIfFound(containerPath, kind: .container, section: .personalKept, isSelected: false)
                }
            }
            // UUID daemon containers whose .com.apple.containermanagerd.metadata.plist MCMMetadataIdentifier matches
            for entry in daemonContainersIdx.entries where isUUIDString(entry) {
                let containerPath = "\(daemonContainersIdx.dir)/\(entry)"
                let metaPath = "\(containerPath)/.com.apple.containermanagerd.metadata.plist"
                if let meta = NSDictionary(contentsOfFile: metaPath),
                   let ident = (meta["MCMMetadataIdentifier"] as? String)?.lowercased(),
                   bidSet.contains(ident) {
                    addIfFound(containerPath, kind: .container, section: .personalKept, isSelected: false)
                }
            }

            // Group Containers/* with bundleID boundary match
            for entry in groupContainersIdx.entries {
                let lower = entry.lowercased()
                if allBundleIDsLower.contains(where: { matchesBundleIDBoundary(entryLower: lower, bundleIDLower: $0) }) {
                    addIfFound("\(groupContainersIdx.dir)/\(entry)", kind: .groupContainer, section: .personalKept, isSelected: false)
                }
            }

            // Preferences/ByHost/<bid>.*.plist
            for entry in prefsByHostIdx.entries where entry.hasSuffix(".plist") {
                let lower = entry.lowercased()
                if allBundleIDsLower.contains(where: { bidLower in
                    guard lower.hasPrefix("\(bidLower).") else { return false }
                    let endIdx = lower.index(lower.startIndex, offsetBy: bidLower.count)
                    return !hasDisallowedChannelSuffix(entryLower: lower, after: endIdx, bundleIDLower: bidLower)
                }) {
                    addIfFound("\(prefsByHostIdx.dir)/\(entry)", kind: .preferences, section: .personalKept, isSelected: false)
                }
            }
        }

        // User Services, QuickLook, PreferencePanes, and Internet Plug-Ins
        for name in nonGenericVariants {
            if let p = servicesIdx.path(exact: "\(name).workflow") {
                addIfFound(p, kind: .appSupport, section: .personalKept, isSelected: false)
            }
            if let p = quickLookIdx.path(exact: "\(name).qlgenerator") {
                addIfFound(p, kind: .appSupport, section: .personalKept, isSelected: false)
            }
            if let p = userPrefPanesIdx.path(exact: "\(name).prefPane") {
                addIfFound(p, kind: .appSupport, section: .personalKept, isSelected: false)
            }
        }
        for bid in allBundleIDs {
            if let p = servicesIdx.path(exact: "\(bid).workflow") {
                addIfFound(p, kind: .appSupport, section: .personalKept, isSelected: false)
            }
            if let p = quickLookIdx.path(exact: "\(bid).qlgenerator") {
                addIfFound(p, kind: .appSupport, section: .personalKept, isSelected: false)
            }
            if let p = userPrefPanesIdx.path(exact: "\(bid).prefPane") {
                addIfFound(p, kind: .appSupport, section: .personalKept, isSelected: false)
            }
        }
        if !diagPrefixes.isEmpty || !allBundleIDsLower.isEmpty {
            for entry in internetPluginsIdx.entries {
                let lower = entry.lowercased()
                let matchesName = diagPrefixes.contains(where: { matchesNamePrefixBoundary(entryLower: lower, prefixLower: $0) })
                let matchesBID = allBundleIDsLower.contains(where: { matchesBundleIDBoundary(entryLower: lower, bundleIDLower: $0) })
                if matchesName || matchesBID {
                    addIfFound("\(internetPluginsIdx.dir)/\(entry)", kind: .appSupport, section: .personalKept, isSelected: false)
                }
            }
        }

        // XDG directories (strictly excluding independent CLI roots and generic names)
        if !xdgVariants.isEmpty {
            let xdgRoots = ["\(home)/.config", "\(home)/.cache", "\(home)/.local/share"]
            for root in xdgRoots {
                let idx = DirIndex(root)
                for safeName in xdgVariants {
                    if let p = idx.path(exact: safeName) {
                        addIfFound(p, kind: .appSupport, section: .personalKept, isSelected: false)
                    }
                }
            }
        }

        // 4. Review-Only System Leftovers (.reviewOnly, isSelected: false)
        for name in nonGenericVariants {
            if let p = sysAppSupportIdx.path(exact: name) {
                addIfFound(p, kind: .reviewOnly, section: .reviewOnly, isSelected: false)
            }
            if let p = sysPrefPanesIdx.path(exact: "\(name).prefPane") {
                addIfFound(p, kind: .reviewOnly, section: .reviewOnly, isSelected: false)
            }
        }
        for bid in allBundleIDs {
            if let p = sysPrefPanesIdx.path(exact: "\(bid).prefPane") {
                addIfFound(p, kind: .reviewOnly, section: .reviewOnly, isSelected: false)
            }
        }
        if !allBundleIDsLower.isEmpty {
            for entry in receiptsIdx.entries where entry.hasSuffix(".bom") || entry.hasSuffix(".plist") {
                let extLen = entry.hasSuffix(".plist") ? ".plist".count : ".bom".count
                let stemLower = String(entry.dropLast(extLen)).lowercased()
                if allBundleIDsLower.contains(where: { matchesBundleIDBoundary(entryLower: stemLower, bundleIDLower: $0) }) {
                    addIfFound("\(receiptsIdx.dir)/\(entry)", kind: .receipts, section: .reviewOnly, isSelected: false)
                }
            }
        }

        return results
    }

    private static func discoverBOMLeftovers(
        bomPaths: [String],
        primaryNormPath: String,
        existingNormPaths: Set<String>
    ) async -> [LeftoverCandidate] {
        let maxBOMFiles = 5
        let maxTotalLines = 50_000
        let maxNonAppLines = 4_000
        let maxTotalItems = 40
        let primaryPrefix = primaryNormPath + "/"

        // Ordered from most specific to least specific so nested plugin containers collapse cleanly.
        let allowedRoots: [String] = [
            "/Library/Audio/Plug-Ins/Components",
            "/Library/Audio/Plug-Ins/VST3",
            "/Library/Audio/Plug-Ins/VST",
            "/Library/Audio/Plug-Ins/HAL",
            "/Library/Audio/Plug-Ins/MAS",
            "/Library/Audio/Plug-Ins",
            "/Library/Application Support",
            "/Library/Frameworks",
            "/Library/PreferencePanes",
            "/Library/PrivilegedHelperTools",
            "/Library/LaunchAgents",
            "/Library/LaunchDaemons",
            "/Library/Internet Plug-Ins",
            "/Library/QuickLook",
            "/Library/Spotlight",
            "/Library/Caches",
            "/Library/Preferences",
            "/usr/local/bin",
            "/usr/local/sbin",
            "/usr/local/lib",
            "/usr/local/libexec",
            "/usr/local/include",
            "/usr/local/share"
        ]
        let sharedShareContainers: Set<String> = [
            "man", "doc", "info", "zsh", "bash-completion", "fish",
            "locale", "aclocal", "icons", "applications"
        ]
        let sharedLibContainers: Set<String> = [
            "pkgconfig", "cmake", "node_modules", "perl5", "ruby"
        ]

        var seen = existingNormPaths
        var extras: [LeftoverCandidate] = []

        for bomPath in bomPaths.prefix(maxBOMFiles) {
            if extras.count >= maxTotalItems { break }
            let fileName = (bomPath as NSString).lastPathComponent.lowercased()
            guard fileName.hasSuffix(".bom"), !fileName.hasPrefix("com.apple.") else { continue }

            let receiptPlistPath = String(bomPath.dropLast(".bom".count)) + ".plist"
            let rawPrefix = (NSDictionary(contentsOfFile: receiptPlistPath)?["InstallPrefixPath"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? "/"
            let installPrefix: String = {
                if rawPrefix.isEmpty || rawPrefix == "/" { return "" }
                var p = rawPrefix.hasPrefix("/") ? rawPrefix : "/\(rawPrefix)"
                while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
                return p
            }()

            let res = await ShellRunner.run(
                executable: "/usr/bin/lsbom",
                arguments: ["-f", "-l", "-s", bomPath],
                timeoutSeconds: 2.0
            )
            guard res.exitCode == 0 || !res.stdout.isEmpty else { continue }

            let stdout = res.stdout
            let seenSnapshot = seen
            let remainingCapacity = maxTotalItems - extras.count
            let parsedExtras: [LeftoverCandidate] = await runOffCooperativePool {
                var localSeen = seenSnapshot
                var localExtras: [LeftoverCandidate] = []
                var totalLines = 0
                var nonAppLines = 0

                for rawLine in stdout.components(separatedBy: .newlines) {
                    totalLines += 1
                    if totalLines > maxTotalLines || nonAppLines >= maxNonAppLines || localExtras.count >= remainingCapacity {
                        break
                    }

                    var rel = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !rel.isEmpty, rel != ".", rel != "./", !rel.contains("\0") else { continue }
                    if rel.hasPrefix("./") {
                        rel.removeFirst(2)
                    } else if rel.hasPrefix("/") {
                        rel.removeFirst()
                    }
                    guard !rel.isEmpty else { continue }
                    let relParts = rel.split(separator: "/")
                    guard !relParts.contains(".."), !relParts.contains(".") else { continue }

                    let fullPath = normalizedPath("\(installPrefix)/\(rel)")
                    guard fullPath.hasPrefix("/"),
                          fullPath != primaryNormPath,
                          !fullPath.hasPrefix(primaryPrefix) else {
                        continue
                    }
                    nonAppLines += 1

                    // Collapse individual files under each supported root to its top-level package/item.
                    var candidatePath: String? = nil
                    for root in allowedRoots {
                        let rootPrefix = root + "/"
                        guard fullPath.hasPrefix(rootPrefix) else { continue }
                        let remainder = String(fullPath.dropFirst(rootPrefix.count))
                        let parts = remainder.split(separator: "/").map(String.init)
                        guard let first = parts.first, !first.isEmpty else { break }

                        if root == "/Library/Application Support"
                            && vendorNames.contains(first.lowercased())
                            && parts.count >= 2 {
                            candidatePath = "\(root)/\(first)/\(parts[1])"
                        } else if (root == "/usr/local/share" && sharedShareContainers.contains(first.lowercased()))
                            || (root == "/usr/local/lib" && sharedLibContainers.contains(first.lowercased())) {
                            break
                        } else {
                            candidatePath = "\(root)/\(first)"
                        }
                        break
                    }

                    guard let resolved = candidatePath else { continue }
                    let norm = normalizedPath(resolved)
                    guard !localSeen.contains(norm),
                          ShellRunner.isSafeRemovalPath(norm),
                          pathExists(norm) else {
                        continue
                    }
                    localSeen.insert(norm)
                    localExtras.append(LeftoverCandidate(
                        kind: .reviewOnly,
                        path: resolved,
                        normPath: norm,
                        section: .reviewOnly,
                        isSelected: false
                    ))
                }
                return localExtras
            }
            for item in parsedExtras {
                seen.insert(item.normPath)
                extras.append(item)
            }
        }

        return extras
    }

    // MARK: - Fast Native Uninstaller

    func uninstallApps(
        _ apps: [InstalledApp],
        passwordProvider: (@Sendable (String, Int) async -> String?)? = nil
    ) async -> UninstallExecutionResult {
        _ = passwordProvider
        let uid = getuid()
        let gid = getgid()
        let homePath = self.home

        struct AppPlan: Sendable {
            let app: InstalledApp
            let primarySelected: Bool
            let selectedItems: [AppLeftoverItem]
            let existedBeforeByNormPath: Set<String>
        }

        let plans: [AppPlan] = apps.map { app in
            let primaryItem = app.leftovers.first(where: { $0.kind == .application })
            let primarySelected = primaryItem?.isSelected ?? true
            let selectedItems = app.leftovers.filter { $0.isSelected && !$0.moleSection.isReviewOnly }
            var existedBefore = Set<String>()
            for item in selectedItems where Self.pathExists(item.path) {
                existedBefore.insert(Self.normalizedPath(item.path))
            }
            return AppPlan(
                app: app,
                primarySelected: primarySelected,
                selectedItems: selectedItems,
                existedBeforeByNormPath: existedBefore
            )
        }

        // Snapshot exact Caskroom app symlinks BEFORE removing any .app bundles so pkg-installed
        // casks matched via fallbackByKey never have their Caskroom receipt wiped.
        let hasPrimarySelected = plans.contains(where: \.primarySelected)
        let exactCaskByAppPath: [String: String] = hasPrimarySelected
            ? await Self.runOffCooperativePool { Self.buildHomebrewCaskMap().byAppPath }
            : [:]

        // Snapshot currently running primary apps so root-owned running apps go through graceful
        // termination in Step 2 instead of having their bundle moved while still active.
        let runningPrimaryNormPaths: Set<String> = await MainActor.run {
            var running = Set<String>()
            for plan in plans where plan.primarySelected {
                let normApp = Self.normalizedPath(plan.app.path)
                let bids: Set<String> = plan.app.bundleID.isEmpty ? [] : [plan.app.bundleID.lowercased()]
                if !Self.matchingRunningApps(bundleIDs: bids, normAppPaths: [normApp]).isEmpty {
                    running.insert(normApp)
                }
            }
            return running
        }

        // 1. Pre-identify selected items likely needing admin (root-owned or non-writable parent)
        //    and prompt BEFORE killing apps, unloading user LaunchAgents, or trashing user files.
        //    Non-running root-owned .app bundles are moved to Trash here before Step 2 quits
        //    other apps so cancelling the admin prompt (-128) leaves everything untouched.
        var primaryAppsByLeftoverPath: [String: Set<String>] = [:]
        for plan in plans where plan.primarySelected {
            let normApp = Self.normalizedPath(plan.app.path)
            for item in plan.selectedItems where item.kind != .application {
                let normItem = Self.normalizedPath(item.path)
                guard normItem != normApp else { continue }
                primaryAppsByLeftoverPath[normItem, default: []].insert(normApp)
            }
        }

        let preAdminPaths: [String] = await Self.runOffCooperativePool {
            var paths: [String] = []
            var seen = Set<String>()
            for plan in plans {
                let normApp = Self.normalizedPath(plan.app.path)
                if plan.primarySelected && runningPrimaryNormPaths.contains(normApp) {
                    continue
                }
                let includeRootLeftovers = !plan.primarySelected || Self.likelyNeedsAdminRemoval(path: normApp)
                for item in plan.selectedItems {
                    if item.kind != .application && !includeRootLeftovers {
                        continue
                    }
                    let norm = Self.normalizedPath(item.path)
                    guard !seen.contains(norm),
                          ShellRunner.isSafeRemovalPath(norm),
                          Self.pathExists(norm),
                          Self.likelyNeedsAdminRemoval(path: norm) else {
                        continue
                    }
                    seen.insert(norm)
                    paths.append(norm)
                }
            }
            return Self.sanitizeAdminPaths(paths)
        }

        var adminCancelled = false
        var adminError: String? = nil
        var usedAdminRemoval = false
        var attemptedAdminNormPaths = Set<String>()
        var failedPreAdminAppNormPaths = Set<String>()

        if !preAdminPaths.isEmpty {
            attemptedAdminNormPaths.formUnion(preAdminPaths)
            let res = await Self.removeWithSingleAdminPrompt(
                paths: preAdminPaths,
                uid: uid,
                gid: gid,
                home: homePath,
                primaryAppsByLeftoverPath: primaryAppsByLeftoverPath
            )
            if res.cancelled {
                return UninstallExecutionResult(
                    removedCount: 0,
                    freedBytes: 0,
                    failedApps: [],
                    cancelled: true,
                    usedMole: false,
                    usedAdminRemoval: false
                )
            }
            if let err = res.errorMessage {
                adminError = err
            }
            let attemptedPreAdminSnapshot = attemptedAdminNormPaths
            let adminOutcome = await Self.runOffCooperativePool {
                let removedAny = preAdminPaths.contains { !Self.pathExists($0) }
                let failedAppPaths = Set(plans.compactMap { plan -> String? in
                    guard plan.primarySelected else { return nil }
                    let normApp = Self.normalizedPath(plan.app.path)
                    return (attemptedPreAdminSnapshot.contains(normApp) && Self.pathExists(normApp)) ? normApp : nil
                })
                return (removedAny, failedAppPaths)
            }
            if adminOutcome.0 {
                usedAdminRemoval = true
            }
            failedPreAdminAppNormPaths = adminOutcome.1
        }

        let preFilteredPlans = plans.filter { !failedPreAdminAppNormPaths.contains(Self.normalizedPath($0.app.path)) }

        // 2. Gracefully terminate running apps whose primary bundle is selected (never force-terminate).
        //    Apps still running after the wait are excluded along with their leftovers.
        let quitTargets: [(normAppPath: String, bundleID: String)] = preFilteredPlans
            .filter(\.primarySelected)
            .map { (normAppPath: Self.normalizedPath($0.app.path), bundleID: $0.app.bundleID) }
        let stillRunningAppNormPaths = await Self.terminateAppsGracefully(plans: quitTargets)
        let activePlans: [AppPlan] = stillRunningAppNormPaths.isEmpty
            ? preFilteredPlans
            : preFilteredPlans.filter { plan in
                guard plan.primarySelected else { return true }
                return !stillRunningAppNormPaths.contains(Self.normalizedPath(plan.app.path))
            }

        // 3. Try trashing non-admin primary .app bundles FIRST before unloading or touching user leftovers
        let attemptedPrimarySnapshot = attemptedAdminNormPaths
        let fallbackPrimaryAdminCandidates: [String] = await Self.runOffCooperativePool {
            var remaining: [String] = []
            var seenAdmin = Set<String>()

            for plan in activePlans where plan.primarySelected {
                for item in plan.selectedItems where item.kind == .application {
                    guard ShellRunner.isSafeRemovalPath(item.path) else { continue }
                    let norm = Self.normalizedPath(item.path)
                    guard !attemptedPrimarySnapshot.contains(norm) else { continue }
                    guard Self.pathExists(item.path) else { continue }

                    _ = ShellRunner.removeItem(atPath: item.path, moveToTrash: true)

                    // Handle dangling symlinks skipped by FileManager.fileExists inside ShellRunner.removeItem
                    if Self.isSymlink(item.path) {
                        let fm = FileManager.default
                        let url = URL(fileURLWithPath: item.path)
                        if (try? fm.trashItem(at: url, resultingItemURL: nil)) == nil {
                            try? fm.removeItem(at: url)
                        }
                    }

                    if Self.pathExists(item.path) && seenAdmin.insert(norm).inserted {
                        remaining.append(norm)
                    }
                }
            }
            return Self.sanitizeAdminPaths(remaining)
        }

        // 4. Single fallback admin prompt for any failed primary .app bundles
        if !fallbackPrimaryAdminCandidates.isEmpty {
            attemptedAdminNormPaths.formUnion(fallbackPrimaryAdminCandidates)
            let res = await Self.removeWithSingleAdminPrompt(
                paths: fallbackPrimaryAdminCandidates,
                uid: uid,
                gid: gid,
                home: homePath,
                primaryAppsByLeftoverPath: primaryAppsByLeftoverPath
            )
            adminCancelled = res.cancelled
            if let err = res.errorMessage {
                adminError = err
            }
            let removedAny = await Self.runOffCooperativePool {
                fallbackPrimaryAdminCandidates.contains { !Self.pathExists($0) }
            }
            if removedAny {
                usedAdminRemoval = true
            }
        }

        // 5. Always run Step 5 for plans whose primary .app is confirmed gone (or not selected),
        //    even if the user cancelled the admin prompt in Step 4, so already-trashed non-admin
        //    apps still have their user LaunchAgents unloaded and user leftovers trashed.
        let readyPlans: [AppPlan] = await Self.runOffCooperativePool {
            activePlans.filter { !$0.primarySelected || !Self.pathExists($0.app.path) }
        }

        let userLaunchAgentsPrefix = "\(homePath)/Library/LaunchAgents/"
        for plan in readyPlans {
            for item in plan.selectedItems where
                item.kind != .application &&
                item.path.hasPrefix(userLaunchAgentsPrefix) &&
                item.path.hasSuffix(".plist") &&
                ShellRunner.isSafeRemovalPath(item.path) &&
                Self.pathExists(item.path) {
                _ = await ShellRunner.run(
                    executable: "/bin/launchctl",
                    arguments: ["bootout", "gui/\(uid)", item.path],
                    timeoutSeconds: 4
                )
            }
        }

        let attemptedLeftoverSnapshot = attemptedAdminNormPaths
        let fallbackLeftoverAdminCandidates: [String] = await Self.runOffCooperativePool {
            var remaining: [String] = []
            var seenAdmin = Set<String>()

            for plan in readyPlans {
                for item in plan.selectedItems where item.kind != .application {
                    guard ShellRunner.isSafeRemovalPath(item.path) else { continue }
                    let norm = Self.normalizedPath(item.path)
                    guard !attemptedLeftoverSnapshot.contains(norm) else { continue }
                    guard Self.pathExists(item.path) else { continue }

                    _ = ShellRunner.removeItem(atPath: item.path, moveToTrash: true)

                    // Handle dangling symlinks skipped by FileManager.fileExists inside ShellRunner.removeItem
                    if Self.isSymlink(item.path) {
                        let fm = FileManager.default
                        let url = URL(fileURLWithPath: item.path)
                        if (try? fm.trashItem(at: url, resultingItemURL: nil)) == nil {
                            try? fm.removeItem(at: url)
                        }
                    }

                    if Self.pathExists(item.path) && seenAdmin.insert(norm).inserted {
                        remaining.append(norm)
                    }
                }
            }
            return Self.sanitizeAdminPaths(remaining)
        }

        // Only skip further admin prompts when the user already cancelled in Step 4.
        if !adminCancelled && !fallbackLeftoverAdminCandidates.isEmpty {
            attemptedAdminNormPaths.formUnion(fallbackLeftoverAdminCandidates)
            let res = await Self.removeWithSingleAdminPrompt(
                paths: fallbackLeftoverAdminCandidates,
                uid: uid,
                gid: gid,
                home: homePath,
                primaryAppsByLeftoverPath: primaryAppsByLeftoverPath
            )
            adminCancelled = res.cancelled
            if let err = res.errorMessage {
                adminError = err
            }
            let removedAny = await Self.runOffCooperativePool {
                fallbackLeftoverAdminCandidates.contains { !Self.pathExists($0) }
            }
            if removedAny {
                usedAdminRemoval = true
            }
        }

        // 6. Compute accurate totals and clean up Homebrew Caskroom records only for exact symlink matches
        var removedApps = 0
        var freed: Int64 = 0
        var failedApps: [(name: String, reason: String)] = []
        var removedCaskTokens = Set<String>()

        for plan in plans {
            let normApp = Self.normalizedPath(plan.app.path)
            if plan.primarySelected && stillRunningAppNormPaths.contains(normApp) {
                failedApps.append((plan.app.name, "Quit \(plan.app.name) first (still running with unsaved state)"))
                continue
            }

            let appGone = !Self.pathExists(plan.app.path)
            if plan.primarySelected && appGone {
                removedApps += 1
                if plan.existedBeforeByNormPath.contains(normApp),
                   let exactToken = exactCaskByAppPath[normApp] {
                    removedCaskTokens.insert(exactToken)
                }
            }

            var failedLeftovers = 0
            for item in plan.selectedItems {
                let norm = Self.normalizedPath(item.path)
                guard plan.existedBeforeByNormPath.contains(norm) else { continue }
                if !Self.pathExists(item.path) {
                    freed += item.sizeBytes
                } else if item.kind != .application {
                    failedLeftovers += 1
                }
            }

            if !adminCancelled {
                if plan.primarySelected && !appGone {
                    let reason = adminError ?? "Could not remove application (permission denied or in use)"
                    failedApps.append((plan.app.name, reason))
                } else if failedLeftovers > 0 {
                    let msg = plan.primarySelected
                        ? "Removed app, but \(failedLeftovers) leftover item(s) could not be removed"
                        : "\(failedLeftovers) selected item(s) could not be removed"
                    failedApps.append((plan.app.name, msg))
                }
            }
        }

        if !removedCaskTokens.isEmpty {
            let tokensCopy = removedCaskTokens
            await Self.runOffCooperativePool {
                for token in tokensCopy {
                    Self.trashHomebrewCaskroomRecord(token: token)
                }
            }
        }

        return UninstallExecutionResult(
            removedCount: removedApps,
            freedBytes: freed,
            failedApps: failedApps,
            cancelled: adminCancelled,
            usedMole: false,
            usedAdminRemoval: usedAdminRemoval
        )
    }

    @MainActor
    private static func matchingRunningApps(bundleIDs: Set<String>, normAppPaths: Set<String>) -> [NSRunningApplication] {
        NSWorkspace.shared.runningApplications.filter { proc in
            guard !proc.isTerminated else { return false }
            if let bid = proc.bundleIdentifier?.lowercased(), bundleIDs.contains(bid) {
                return true
            }
            if let urlPath = proc.bundleURL?.path, normAppPaths.contains(Self.normalizedPath(urlPath)) {
                return true
            }
            return false
        }
    }

    private static func terminateAppsGracefully(
        plans: [(normAppPath: String, bundleID: String)]
    ) async -> Set<String> {
        guard !plans.isEmpty else { return [] }
        let bundleIDs = Set(plans.compactMap { $0.bundleID.isEmpty ? nil : $0.bundleID.lowercased() })
        let normAppPaths = Set(plans.map(\.normAppPath))

        let startedAny = await MainActor.run {
            let running = Self.matchingRunningApps(bundleIDs: bundleIDs, normAppPaths: normAppPaths)
            for proc in running {
                proc.terminate()
            }
            return !running.isEmpty
        }
        guard startedAny else { return [] }

        // Wait up to 2.5 s (25 x 100 ms) for graceful exit; never force-terminate
        for _ in 0..<25 {
            let anyAlive = await MainActor.run {
                !Self.matchingRunningApps(bundleIDs: bundleIDs, normAppPaths: normAppPaths).isEmpty
            }
            if !anyAlive { return [] }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }

        return await MainActor.run {
            let survivors = Self.matchingRunningApps(bundleIDs: bundleIDs, normAppPaths: normAppPaths)
            guard !survivors.isEmpty else { return [] }
            let survivorBIDs = Set(survivors.compactMap { $0.bundleIdentifier?.lowercased() })
            let survivorPaths = Set(survivors.compactMap { $0.bundleURL?.path }.map { Self.normalizedPath($0) })
            var stillRunning = Set<String>()
            for plan in plans {
                if survivorPaths.contains(plan.normAppPath)
                    || (!plan.bundleID.isEmpty && survivorBIDs.contains(plan.bundleID.lowercased())) {
                    stillRunning.insert(plan.normAppPath)
                }
            }
            return stillRunning
        }
    }

    private static func sanitizeAdminPaths(_ paths: [String]) -> [String] {
        var out: [String] = []
        var seen = Set<String>()
        for raw in paths {
            let norm = normalizedPath(raw)
            guard norm.hasPrefix("/"),
                  norm.rangeOfCharacter(from: .controlCharacters) == nil,
                  norm.rangeOfCharacter(from: .newlines) == nil,
                  !norm.contains("\0"),
                  ShellRunner.isSafeRemovalPath(norm),
                  seen.insert(norm).inserted else {
                continue
            }
            out.append(norm)
        }
        return out
    }

    private static func likelyNeedsAdminRemoval(path: String) -> Bool {
        let norm = normalizedPath(path)
        var st = stat()
        guard lstat(norm, &st) == 0 else { return false }
        if st.st_uid == 0 && geteuid() != 0 {
            return true
        }
        let parentDir = (norm as NSString).deletingLastPathComponent
        if !parentDir.isEmpty && access(parentDir, W_OK) != 0 {
            return true
        }
        return false
    }

    private static func removeWithSingleAdminPrompt(
        paths: [String],
        uid: uid_t,
        gid: gid_t,
        home: String,
        primaryAppsByLeftoverPath: [String: Set<String>] = [:]
    ) async -> (cancelled: Bool, errorMessage: String?) {
        let cleanPaths = sanitizeAdminPaths(paths)
        guard !cleanPaths.isEmpty else { return (false, nil) }
        let trashDir = "\(normalizedPath(home))/.Trash"
        guard trashDir.hasPrefix("/"),
              trashDir.rangeOfCharacter(from: .controlCharacters) == nil,
              trashDir.rangeOfCharacter(from: .newlines) == nil,
              !trashDir.contains("\0") else {
            return (false, "Invalid Trash destination path")
        }
        let cleanPathSet = Set(cleanPaths)
        let escapedTrashDir = shellSingleQuote(trashDir)

        var commands: [String] = [
            "rc=0",
            "trashDir=\(escapedTrashDir)",
            "if [ ! -d \"$trashDir\" ]; then /bin/mkdir -p -- \"$trashDir\" && /usr/sbin/chown \(uid):\(gid) -- \"$trashDir\" || exit 1; fi"
        ]
        for path in cleanPaths where path.hasPrefix("/Library/LaunchDaemons/") && path.hasSuffix(".plist") {
            let escaped = shellSingleQuote(path)
            commands.append("/bin/launchctl bootout system \(escaped) 2>/dev/null || true")
        }
        for path in cleanPaths where path.hasPrefix("/Library/LaunchAgents/") && path.hasSuffix(".plist") {
            let escaped = shellSingleQuote(path)
            commands.append("/bin/launchctl bootout gui/\(uid) \(escaped) 2>/dev/null || true")
        }

        var usedTrashNames = Set<String>()
        func makeTrashMoveCommand(for path: String) -> String {
            let baseRaw = (path as NSString).lastPathComponent
            let baseName = (baseRaw.isEmpty || baseRaw == "/" || baseRaw == "." || baseRaw == "..")
                ? "item-\(UUID().uuidString.prefix(8).lowercased())"
                : baseRaw
            var candidateName = baseName
            if usedTrashNames.contains(candidateName) || pathExists("\(trashDir)/\(candidateName)") {
                candidateName = "\(baseName)-\(UUID().uuidString.prefix(8).lowercased())"
            }
            usedTrashNames.insert(candidateName)
            let fallbackName = "\(baseName)-\(UUID().uuidString.prefix(8).lowercased())"
            let escapedSrc = shellSingleQuote(path)
            let escapedDst = shellSingleQuote("\(trashDir)/\(candidateName)")
            let escapedFallback = shellSingleQuote("\(trashDir)/\(fallbackName)")
            return "dst=\(escapedDst); if [ -e \"$dst\" ] || [ -L \"$dst\" ]; then dst=\(escapedFallback); fi; /bin/mv -- \(escapedSrc) \"$dst\" && /usr/sbin/chown -hR \(uid):\(gid) -- \"$dst\""
        }

        var ungatedPaths: [String] = []
        var gatedPaths: [(path: String, owners: [String])] = []
        for path in cleanPaths {
            let owners = (primaryAppsByLeftoverPath[path] ?? [])
                .map { normalizedPath($0) }
                .filter { $0 != path && cleanPathSet.contains($0) }
                .sorted()
            if owners.isEmpty {
                ungatedPaths.append(path)
            } else {
                gatedPaths.append((path: path, owners: owners))
            }
        }

        for path in ungatedPaths {
            commands.append("\(makeTrashMoveCommand(for: path)) || rc=1")
        }
        for entry in gatedPaths {
            let cond = entry.owners
                .map { owner in
                    let escapedOwner = shellSingleQuote(owner)
                    return "[ ! -e \(escapedOwner) ] && [ ! -L \(escapedOwner) ]"
                }
                .joined(separator: " && ")
            commands.append("if \(cond); then \(makeTrashMoveCommand(for: entry.path)) || rc=1; else rc=1; fi")
        }
        commands.append("exit $rc")

        let shellScript = commands.joined(separator: "; ")
        let asScript = "do shell script \"\(appleScriptEscape(shellScript))\" with administrator privileges with prompt \"Mirix Cleaner needs administrator privileges to move remaining app files to Trash.\""

        let res = await ShellRunner.run(
            executable: "/usr/bin/osascript",
            arguments: ["-e", asScript],
            timeoutSeconds: 180
        )

        if res.exitCode == 0 {
            let stillPresent = await runOffCooperativePool {
                cleanPaths.contains { pathExists($0) }
            }
            if stillPresent {
                return (false, "Some items could not be moved to Trash")
            }
            return (false, nil)
        }
        let err = res.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        if err.contains("-128")
            || err.localizedCaseInsensitiveContains("user canceled")
            || err.localizedCaseInsensitiveContains("user cancelled") {
            return (true, nil)
        }
        return (false, err.isEmpty ? "Administrator removal failed" : err)
    }

    private static func trashHomebrewCaskroomRecord(token: String?) {
        guard let token, isSafeSinglePathComponent(token) else { return }
        let fm = FileManager.default
        for root in caskroomRoots {
            let caskDir = "\(root)/\(token)"
            let normCaskDir = normalizedPath(caskDir)
            let caskPrefix = normCaskDir + "/"
            let binDir = root == "/opt/homebrew/Caskroom" ? "/opt/homebrew/bin" : "/usr/local/bin"

            if ShellRunner.isSafeRemovalPath(caskDir), pathExists(caskDir) {
                _ = ShellRunner.removeItem(atPath: caskDir, moveToTrash: true)
            }

            // Clean up broken symlinks in Homebrew bin pointing into the removed Caskroom/<token>/ directory
            guard !pathExists(caskDir),
                  let binEntries = try? fm.contentsOfDirectory(atPath: binDir) else {
                continue
            }
            for entry in binEntries {
                let linkPath = "\(binDir)/\(entry)"
                guard isSymlink(linkPath),
                      let rawDest = try? fm.destinationOfSymbolicLink(atPath: linkPath) else {
                    continue
                }
                let resolvedDest = rawDest.hasPrefix("/")
                    ? rawDest
                    : (binDir as NSString).appendingPathComponent(rawDest)
                let normDest = normalizedPath(resolvedDest)
                if (normDest == normCaskDir || normDest.hasPrefix(caskPrefix))
                    && !fm.fileExists(atPath: linkPath)
                    && ShellRunner.isSafeRemovalPath(linkPath) {
                    try? fm.removeItem(atPath: linkPath)
                }
            }
        }
    }

    // MARK: - Homebrew Cask Mapping

    private static func buildHomebrewCaskMap() -> HomebrewCaskMap {
        let fm = FileManager.default
        var byAppPath: [String: String] = [:]
        var fallbackByKey: [String: String] = [:]

        for root in caskroomRoots {
            guard let tokens = try? fm.contentsOfDirectory(atPath: root) else { continue }
            for token in tokens where !token.hasPrefix(".") {
                let tokenDir = "\(root)/\(token)"
                var hasLiveAppSymlink = false

                if let versions = try? fm.contentsOfDirectory(atPath: tokenDir) {
                    for version in versions where !version.hasPrefix(".") {
                        let versionDir = "\(tokenDir)/\(version)"
                        guard let entries = try? fm.contentsOfDirectory(atPath: versionDir) else { continue }
                        for entry in entries where entry.hasSuffix(".app") {
                            let linkPath = "\(versionDir)/\(entry)"
                            guard let rawDest = try? fm.destinationOfSymbolicLink(atPath: linkPath) else { continue }
                            let resolvedDest = rawDest.hasPrefix("/")
                                ? rawDest
                                : (versionDir as NSString).appendingPathComponent(rawDest)
                            let normDest = normalizedPath(resolvedDest)
                            byAppPath[normDest] = token
                            if pathExists(normDest) {
                                hasLiveAppSymlink = true
                            }
                        }
                    }
                }

                if !hasLiveAppSymlink {
                    let lower = token.lowercased()
                    let compact = lower.replacingOccurrences(of: "-", with: "")
                    if fallbackByKey[lower] == nil { fallbackByKey[lower] = token }
                    if fallbackByKey[compact] == nil { fallbackByKey[compact] = token }
                }
            }
        }

        return HomebrewCaskMap(byAppPath: byAppPath, fallbackByKey: fallbackByKey)
    }

    // MARK: - Metadata & Variant Helpers

    private static func probeRecentActivityShallow(
        home: String,
        appName: String,
        rawName: String,
        bundleID: String,
        appPath: String
    ) -> Date? {
        var latest = spotlightLastUsedDate(for: appPath)

        func bumpDate(_ path: String) {
            var st = stat()
            guard lstat(path, &st) == 0 else { return }
            let ts = TimeInterval(st.st_mtimespec.tv_sec) + TimeInterval(st.st_mtimespec.tv_nsec) / 1_000_000_000.0
            let mod = Date(timeIntervalSince1970: ts)
            if latest == nil || mod > latest! {
                latest = mod
            }
        }

        let candidates = Set([appName, rawName, bundleID].filter { $0.count >= 3 && isSafeToken($0) })
        for name in candidates {
            bumpDate("\(home)/Library/Application Support/\(name)")
            bumpDate("\(home)/Library/Caches/\(name)")
        }

        if isValidBundleID(bundleID) {
            bumpDate("\(home)/Library/Preferences/\(bundleID).plist")
            bumpDate("\(home)/Library/Containers/\(bundleID)")
            bumpDate("\(home)/Library/Saved Application State/\(bundleID).savedState")
        }

        return latest
    }

    private static func collectSiblingAppNames(home: String, excludingNormalizedAppPath: String) -> Set<String> {
        let fm = FileManager.default
        let searchDirs = ["/Applications", "\(home)/Applications"]
        var names = Set<String>()

        func record(_ raw: String) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !trimmed.isEmpty else { return }
            names.insert(trimmed)
            names.insert(trimmed.replacingOccurrences(of: " ", with: ""))
            names.insert(trimmed.replacingOccurrences(of: " ", with: "-"))
            names.insert(trimmed.replacingOccurrences(of: " ", with: "_"))
        }

        for dir in searchDirs {
            guard let entries = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            for entry in entries where entry.hasSuffix(".app") {
                let fullPath = "\(dir)/\(entry)"
                if normalizedPath(fullPath) == excludingNormalizedAppPath { continue }
                let rawName = URL(fileURLWithPath: fullPath).deletingPathExtension().lastPathComponent
                record(rawName)
                if let dict = NSDictionary(contentsOfFile: "\(fullPath)/Contents/Info.plist") {
                    if let dn = dict["CFBundleDisplayName"] as? String { record(dn) }
                    if let bn = dict["CFBundleName"] as? String { record(bn) }
                }
            }
        }
        return names
    }

    private static func buildNameVariants(
        displayName: String,
        rawName: String,
        cfBundleName: String,
        bundleID: String,
        siblingAppNames: Set<String>
    ) -> (exact: [String], nonGeneric: [String], xdg: [String], stripped: [String]) {
        var exactSeeds: [String] = []
        var nonGenericSeeds: [String] = []
        var strippedSeeds: [String] = []
        var seenExactSeeds = Set<String>()
        var seenNonGenericSeeds = Set<String>()
        var seenStrippedSeeds = Set<String>()

        func pushExact(_ raw: String) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard isSafeName(trimmed) else { return }
            guard !ultraGenericExactNames.contains(trimmed.lowercased()) else { return }
            if seenExactSeeds.insert(trimmed.lowercased()).inserted {
                exactSeeds.append(trimmed)
            }
        }

        func pushNonGeneric(_ raw: String) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard isSafeName(trimmed), trimmed.count >= 3 else { return }
            guard !genericNames.contains(trimmed.lowercased()) else { return }
            if seenNonGenericSeeds.insert(trimmed.lowercased()).inserted {
                nonGenericSeeds.append(trimmed)
            }
            pushExact(trimmed)
        }

        func normalizedForms(_ value: String) -> [String] {
            let lower = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return [
                lower,
                lower.replacingOccurrences(of: " ", with: ""),
                lower.replacingOccurrences(of: " ", with: "-"),
                lower.replacingOccurrences(of: " ", with: "_")
            ]
        }

        func pushStripped(_ raw: String) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let lower = trimmed.lowercased()
            guard isSafeName(trimmed), trimmed.count >= 3,
                  !genericNames.contains(lower),
                  !vendorNames.contains(lower) else {
                return
            }
            // Never include a channel/version-stripped base name that matches another installed sibling app
            if normalizedForms(trimmed).contains(where: { siblingAppNames.contains($0) }) {
                return
            }
            if seenStrippedSeeds.insert(lower).inserted {
                strippedSeeds.append(trimmed)
            }
        }

        let rawTrimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawMatchesSibling = normalizedForms(rawTrimmed).contains(where: { siblingAppNames.contains($0) })
        let rawStripped = stripChannelOrVersionSuffix(from: rawTrimmed) ?? stripNumberedSuffix(from: rawTrimmed)
        let rawStrippedForms = rawStripped.map { Set(normalizedForms($0)) } ?? []

        func shouldRouteOnlyToStripped(_ candidate: String) -> Bool {
            let candidateForms = normalizedForms(candidate)
            if let rawStripped,
               candidate.caseInsensitiveCompare(rawStripped) == .orderedSame
                || candidateForms.contains(where: { rawStrippedForms.contains($0) }) {
                return true
            }
            if !rawMatchesSibling && candidateForms.contains(where: { siblingAppNames.contains($0) }) {
                return true
            }
            return false
        }

        for (isDisplayName, seed) in [(true, displayName), (false, rawName)] {
            let trimmed = seed.trimmingCharacters(in: .whitespacesAndNewlines)
            guard isSafeName(trimmed) else { continue }
            if isDisplayName && shouldRouteOnlyToStripped(trimmed) {
                pushStripped(trimmed)
            } else {
                pushExact(trimmed)
                if !genericNames.contains(trimmed.lowercased()) && trimmed.count >= 3 {
                    pushNonGeneric(trimmed)
                }
            }

            if let channelStripped = stripChannelOrVersionSuffix(from: trimmed) {
                pushStripped(channelStripped)
            }

            if !cfBundleName.isEmpty,
               let numStripped = stripNumberedSuffix(from: trimmed),
               numStripped.caseInsensitiveCompare(cfBundleName) == .orderedSame {
                pushStripped(numStripped)
            }
        }

        // CamelCase bundleID leaf (e.g. one.ayugram.AyuGramDesktop -> AyuGramDesktop, AyuGram Desktop)
        if !bundleID.isEmpty, let leafSub = bundleID.split(separator: ".").last {
            let leaf = String(leafSub)
            if isSafeName(leaf), leaf.count >= 3, !genericNames.contains(leaf.lowercased()) {
                if shouldRouteOnlyToStripped(leaf) {
                    pushStripped(leaf)
                } else {
                    pushNonGeneric(leaf)
                }
                let spaced = splitCamelCase(leaf)
                if spaced != leaf, isSafeName(spaced), !genericNames.contains(spaced.lowercased()) {
                    if shouldRouteOnlyToStripped(spaced) {
                        pushStripped(spaced)
                    } else {
                        pushNonGeneric(spaced)
                    }
                }
            }
        }

        func expandForms(_ seeds: [String]) -> [String] {
            var out: [String] = []
            var seen = Set<String>()
            for seed in seeds {
                let forms = [
                    seed,
                    seed.replacingOccurrences(of: " ", with: ""),
                    seed.replacingOccurrences(of: " ", with: "-"),
                    seed.replacingOccurrences(of: " ", with: "_")
                ]
                for f in forms {
                    for v in [f, f.lowercased()] {
                        guard isSafeName(v) else { continue }
                        if seen.insert(v.lowercased()).inserted {
                            out.append(v)
                        }
                    }
                }
            }
            return out
        }

        let exact = expandForms(exactSeeds)
        let nonGeneric = expandForms(nonGenericSeeds)
        let exactLowerSet = Set(exact.map { $0.lowercased() })
        let stripped = expandForms(strippedSeeds).filter { !exactLowerSet.contains($0.lowercased()) }

        var xdg: [String] = []
        var seenXDG = Set<String>()
        for seed in nonGenericSeeds {
            let forms = [
                seed.lowercased(),
                seed.lowercased().replacingOccurrences(of: " ", with: ""),
                seed.lowercased().replacingOccurrences(of: " ", with: "-"),
                seed.lowercased().replacingOccurrences(of: " ", with: "_")
            ]
            for f in forms {
                guard f.count >= 3,
                      isSafeName(f),
                      !genericNames.contains(f),
                      !independentCLIRoots.contains(f) else { continue }
                if seenXDG.insert(f).inserted {
                    xdg.append(f)
                }
            }
        }

        return (exact, nonGeneric, xdg, stripped)
    }

    private static func stripChannelOrVersionSuffix(from name: String) -> String? {
        let lower = name.lowercased()
        for suffix in channelSuffixes {
            let sl = suffix.lowercased()
            for sep in [" ", "-", "_"] {
                let tail = sep + sl
                if lower.hasSuffix(tail) {
                    let trimSet = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "-_"))
                    let base = String(name.dropLast(tail.count)).trimmingCharacters(in: trimSet)
                    if !base.isEmpty { return base }
                }
            }
        }
        // Strip trailing version number (e.g. "App v2.1", "App 3.0")
        if let range = name.range(of: #"[\s_-]+v?\d+(?:\.\d+)+$"#, options: [.regularExpression, .caseInsensitive]) {
            let base = String(name[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !base.isEmpty { return base }
        }
        return nil
    }

    private static func stripNumberedSuffix(from name: String) -> String? {
        guard let range = name.range(of: #"[\s_-]+\d+$"#, options: .regularExpression) else { return nil }
        let base = String(name[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        return base.isEmpty ? nil : base
    }

    private static func splitCamelCase(_ text: String) -> String {
        let step1 = text.replacingOccurrences(of: #"([A-Z]+)([A-Z][a-z])"#, with: "$1 $2", options: .regularExpression)
        return step1.replacingOccurrences(of: #"([a-z0-9])([A-Z])"#, with: "$1 $2", options: .regularExpression)
    }

    private static func readCodeSigningMetadata(appPath: String) -> CodeSigningMetadata {
        let url = URL(fileURLWithPath: appPath)
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, SecCSFlags(), &staticCode) == errSecSuccess,
              let code = staticCode else {
            return CodeSigningMetadata(teamIdentifier: nil, applicationGroups: [])
        }
        var infoCF: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation)
        guard SecCodeCopySigningInformation(code, flags, &infoCF) == errSecSuccess,
              let info = infoCF as? [String: Any] else {
            return CodeSigningMetadata(teamIdentifier: nil, applicationGroups: [])
        }

        let rawTeamID = (info[kSecCodeInfoTeamIdentifier as String] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let teamID: String? = {
            guard let id = rawTeamID,
                  !id.isEmpty,
                  isSafeSinglePathComponent(id),
                  id.unicodeScalars.allSatisfy({ s in
                      (s.value >= 48 && s.value <= 57)
                          || (s.value >= 65 && s.value <= 90)
                          || (s.value >= 97 && s.value <= 122)
                  }) else {
                return nil
            }
            return id
        }()

        var groups: [String] = []
        if let entitlements = info[kSecCodeInfoEntitlementsDict as String] as? [String: Any],
           let rawGroups = entitlements["com.apple.security.application-groups"] as? [String] {
            var seen = Set<String>()
            for g in rawGroups {
                let trimmed = g.trimmingCharacters(in: .whitespacesAndNewlines)
                guard isSafeSinglePathComponent(trimmed),
                      trimmed.count >= 4,
                      !trimmed.contains("*"), !trimmed.contains("?"),
                      seen.insert(trimmed.lowercased()).inserted else {
                    continue
                }
                groups.append(trimmed)
            }
        }
        return CodeSigningMetadata(teamIdentifier: teamID, applicationGroups: groups)
    }

    private static func collectEmbeddedBundleIDs(appPath: String, excluding mainBundleID: String) -> [String] {
        let fm = FileManager.default
        let excludeLower = mainBundleID.lowercased()
        var found: [String] = []
        var seen = Set<String>()

        let scanSpecs: [(dir: String, suffix: String)] = [
            ("\(appPath)/Contents/PlugIns", ".appex"),
            ("\(appPath)/Contents/Library/LoginItems", ".app"),
            ("\(appPath)/Contents/XPCServices", ".xpc"),
            ("\(appPath)/Contents/Frameworks", ".app")
        ]

        for spec in scanSpecs {
            guard let entries = try? fm.contentsOfDirectory(atPath: spec.dir) else { continue }
            for entry in entries where entry.hasSuffix(spec.suffix) {
                let plistPath = "\(spec.dir)/\(entry)/Contents/Info.plist"
                guard let dict = NSDictionary(contentsOfFile: plistPath),
                      let bid = dict["CFBundleIdentifier"] as? String,
                      isValidBundleID(bid) else { continue }
                let lower = bid.lowercased()
                if sharedFrameworkBundleIDPrefixes.contains(where: { prefix in
                    lower.hasPrefix(prefix) && !excludeLower.hasPrefix(prefix)
                }) {
                    continue
                }
                if lower != excludeLower, seen.insert(lower).inserted {
                    found.append(bid)
                }
            }
        }
        return found
    }

    private static func launchPlistReferencesAppPath(_ plistPath: String, normalizedAppPath: String) -> Bool {
        var st = stat()
        guard lstat(plistPath, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_size <= 256_000 else {
            return false
        }
        guard let dict = NSDictionary(contentsOfFile: plistPath) else { return false }
        let appPrefix = normalizedAppPath + "/"

        func matches(_ raw: String) -> Bool {
            guard raw.hasPrefix("/") else { return false }
            let norm = normalizedPath(raw)
            return norm == normalizedAppPath || norm.hasPrefix(appPrefix)
        }

        if let prog = dict["Program"] as? String, matches(prog) {
            return true
        }
        if let args = dict["ProgramArguments"] as? [String], args.contains(where: matches) {
            return true
        }
        return false
    }

    private static func nativeMessagingHostReferencesAppPath(_ jsonPath: String, normalizedAppPath: String) -> Bool {
        var st = stat()
        guard lstat(jsonPath, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_size <= 64_000 else {
            return false
        }
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: jsonPath)),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let targetPath = obj["path"] as? String,
              !targetPath.isEmpty else {
            return false
        }
        let norm = normalizedPath(targetPath)
        return norm == normalizedAppPath || norm.hasPrefix(normalizedAppPath + "/")
    }

    // MARK: - Validation & Matching Helpers

    private static func isValidBundleID(_ bid: String) -> Bool {
        guard !bid.isEmpty, bid.count >= 3,
              !bid.hasPrefix("."), !bid.hasSuffix("."),
              !bid.contains(".."), !bid.contains("/"), !bid.contains("\\"),
              !bid.contains("*"), !bid.contains("?"), !bid.contains("["), !bid.contains("]"),
              !bid.contains("\0") else {
            return false
        }
        let segments = bid.split(separator: ".", omittingEmptySubsequences: false)
        guard segments.count >= 2, segments.allSatisfy({ !$0.isEmpty }) else { return false }
        return bid.unicodeScalars.allSatisfy { s in
            (s.value >= 48 && s.value <= 57)   // 0-9
                || (s.value >= 65 && s.value <= 90)  // A-Z
                || (s.value >= 97 && s.value <= 122) // a-z
                || s == "." || s == "_" || s == "-" || s == "+"
        }
    }

    private static func isSafeName(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2,
              trimmed != ".", trimmed != "..",
              !trimmed.contains("/"), !trimmed.contains("\\"), !trimmed.contains(".."),
              !trimmed.contains("*"), !trimmed.contains("?"), !trimmed.contains("["), !trimmed.contains("]"),
              !trimmed.contains("\0") else {
            return false
        }
        return trimmed.rangeOfCharacter(from: .controlCharacters) == nil
    }

    private static func isSafeToken(_ token: String) -> Bool {
        guard !token.isEmpty, token != ".", token != "..",
              !token.contains("/"), !token.contains("\\"), !token.contains(".."), !token.contains("\0") else {
            return false
        }
        return token.rangeOfCharacter(from: .controlCharacters) == nil
    }

    private static func isSafeSinglePathComponent(_ token: String) -> Bool {
        guard !token.isEmpty, !token.hasPrefix("."), token != "..",
              !token.contains("/"), !token.contains("\\"), !token.contains("\0"),
              !token.contains("\n"), !token.contains("\r") else {
            return false
        }
        return true
    }

    private static func isUUIDString(_ value: String) -> Bool {
        value.count == 36 && UUID(uuidString: value) != nil
    }

    private static func hasDisallowedChannelSuffix(
        entryLower: String,
        after endIndex: String.Index,
        bundleIDLower: String
    ) -> Bool {
        guard endIndex < entryLower.endIndex else { return false }
        let sep = entryLower[endIndex]
        guard sep == "." || sep == "-" || sep == "_" else { return false }
        let afterSep = entryLower.index(after: endIndex)
        let remainder = entryLower[afterSep...]
        let nonTLDTokens = bundleIDLower.split(whereSeparator: { $0 == "." || $0 == "-" || $0 == "_" }).dropFirst()
        for token in channelBundleTokens {
            guard remainder.hasPrefix(token) else { continue }
            guard !nonTLDTokens.contains(Substring(token)) else { continue }
            let tokenEnd = remainder.index(remainder.startIndex, offsetBy: token.count)
            if tokenEnd == remainder.endIndex {
                return true
            }
            let nextChar = remainder[tokenEnd]
            if nextChar == "." || nextChar == "-" || nextChar == "_" || nextChar == " " {
                return true
            }
        }
        return false
    }

    private static func matchesBundleIDBoundary(entryLower: String, bundleIDLower: String) -> Bool {
        if entryLower == bundleIDLower { return true }
        let seps: [Character] = [".", "-", "_"]
        var searchStart = entryLower.startIndex
        while let range = entryLower.range(of: bundleIDLower, range: searchStart..<entryLower.endIndex) {
            defer { searchStart = range.upperBound }
            let validStart: Bool = {
                if range.lowerBound == entryLower.startIndex { return true }
                return seps.contains(entryLower[entryLower.index(before: range.lowerBound)])
            }()
            let validEnd: Bool = {
                if range.upperBound == entryLower.endIndex { return true }
                return seps.contains(entryLower[range.upperBound])
            }()
            guard validStart && validEnd else { continue }

            let isPrefix = range.lowerBound == entryLower.startIndex && range.upperBound < entryLower.endIndex
            let isSuffix = range.lowerBound > entryLower.startIndex && range.upperBound == entryLower.endIndex
            let isInfix: Bool = {
                guard range.lowerBound > entryLower.startIndex && range.upperBound < entryLower.endIndex else { return false }
                let prev = entryLower[entryLower.index(before: range.lowerBound)]
                let next = entryLower[range.upperBound]
                return (prev == "." && (next == "." || next == "-"))
                    || (prev == "-" && next == ".")
                    || (prev == "_" && next == ".")
            }()
            guard isPrefix || isSuffix || isInfix else { continue }
            if hasDisallowedChannelSuffix(entryLower: entryLower, after: range.upperBound, bundleIDLower: bundleIDLower) {
                return false
            }
            return true
        }
        return false
    }

    private static func matchesBundleIDPrefixBoundary(entryLower: String, bundleIDLower: String) -> Bool {
        if entryLower == bundleIDLower { return true }
        guard entryLower.hasPrefix(bundleIDLower) else { return false }
        let endIdx = entryLower.index(entryLower.startIndex, offsetBy: bundleIDLower.count)
        guard endIdx < entryLower.endIndex else { return false }
        let sep = entryLower[endIdx]
        guard sep == "." || sep == "-" || sep == "_" else { return false }
        return !hasDisallowedChannelSuffix(entryLower: entryLower, after: endIdx, bundleIDLower: bundleIDLower)
    }

    private static func matchesNamePrefixBoundary(entryLower: String, prefixLower: String) -> Bool {
        if entryLower == prefixLower { return true }
        guard entryLower.hasPrefix(prefixLower) else { return false }
        let nextIdx = entryLower.index(entryLower.startIndex, offsetBy: prefixLower.count)
        let nextChar = entryLower[nextIdx]
        return nextChar == "-" || nextChar == "_" || nextChar == "." || nextChar == " "
    }

    static func pathExists(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0
    }

    private static func isSymlink(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFLNK
    }

    private static func pathIsDirectory(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFDIR
    }

    private static func normalizedPath(_ path: String) -> String {
        var p = URL(fileURLWithPath: path).standardizedFileURL.path
        while p.count > 1 && p.hasSuffix("/") {
            p.removeLast()
        }
        return p
    }

    private static func shellSingleQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func appleScriptEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    private static func sectionSortRank(_ section: MoleUninstallSection) -> Int {
        switch section {
        case .autoRemove: return 0
        case .personalDefaultRemove: return 1
        case .systemAuto: return 2
        case .personalKept: return 3
        case .reviewOnly: return 4
        }
    }

    private static func classifyLeftoverKind(path: String, moleSection: MoleUninstallSection) -> LeftoverKind {
        if path.contains("/var/folders/") { return .tempCache }
        if path.contains("/Library/HTTPStorages/") { return .httpStorage }
        if path.contains("/Library/Cookies/") { return .cookies }
        if path.contains("com.apple.sharedfilelist") || path.hasSuffix(".LSSharedFileList.plist") {
            return .sharedFileList
        }
        if path.contains("/Library/Caches/") { return .cache }
        if path.contains("/Library/WebKit/") { return .webKit }
        if path.contains("/Library/Logs/DiagnosticReports/") || path.contains("/Library/Application Support/CrashReporter/") {
            return .diagnostics
        }
        if path.contains("/Library/Logs/") { return .logs }
        if path.contains("/Library/Saved Application State/") || path.contains("/Library/Autosave Information/") {
            return .savedState
        }
        if path.contains("/Library/LaunchAgents/") || path.contains("/Library/LaunchDaemons/") { return .launchAgent }
        if path.contains("/Library/Application Scripts/") { return .appScripts }
        if path.contains("/Library/Group Containers/") { return .groupContainer }
        if path.contains("/Library/Containers/") || path.contains("/Library/Daemon Containers/") { return .container }
        if path.contains("/Library/Preferences/") || path.contains("/Library/SyncedPreferences/") {
            return .preferences
        }
        if path.contains("/private/var/db/receipts/") || path.contains("/var/db/receipts/") { return .receipts }
        if path.contains("/Library/Application Support/") { return .appSupport }
        if moleSection == .reviewOnly { return .reviewOnly }
        if moleSection == .systemAuto || path.hasPrefix("/Library/") { return .systemData }
        return .appSupport
    }

    // MARK: - Concurrency Helpers

    private static func runOffCooperativePool<R: Sendable>(
        _ work: @escaping @Sendable () -> R
    ) async -> R {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: work())
            }
        }
    }

    private static func boundedMap<T: Sendable, R: Sendable>(
        _ items: [T],
        maxConcurrency: Int,
        operation: @escaping @Sendable (T) -> R
    ) async -> [R] {
        guard !items.isEmpty else { return [] }
        let limit = max(1, min(maxConcurrency, items.count))
        var iterator = items.enumerated().makeIterator()
        var results = Array<R?>(repeating: nil, count: items.count)

        await withTaskGroup(of: (Int, R).self) { group in
            for _ in 0..<limit {
                if let (idx, item) = iterator.next() {
                    group.addTask {
                        let value = await runOffCooperativePool { operation(item) }
                        return (idx, value)
                    }
                }
            }
            while let (idx, value) = await group.next() {
                results[idx] = value
                if let (nextIdx, nextItem) = iterator.next() {
                    group.addTask {
                        let nextValue = await runOffCooperativePool { operation(nextItem) }
                        return (nextIdx, nextValue)
                    }
                }
            }
        }

        return results.compactMap { $0 }
    }

    // MARK: - Homebrew Updates & Startup Items

    private static func extractJSONObject(from raw: String) -> Data? {
        guard let start = raw.firstIndex(of: "{"),
              let end = raw.lastIndex(of: "}"),
              start <= end else {
            return nil
        }
        return String(raw[start...end]).data(using: .utf8)
    }

    struct OutdatedCaskEntry: Sendable, Equatable {
        let token: String
        let currentVersion: String
        let latestVersion: String
    }

    static func parseHomebrewOutdatedJSON(_ raw: String) -> [OutdatedCaskEntry] {
        guard let data = extractJSONObject(from: raw) else { return [] }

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

        return casks.map {
            OutdatedCaskEntry(
                token: $0.name,
                currentVersion: $0.installed_versions.first ?? "installed",
                latestVersion: $0.current_version
            )
        }
    }

    struct CaskMetadataInfo: Sendable, Equatable {
        let displayName: String?
        let fullToken: String?
        let appPath: String?
    }

    static func parseCaskMetadataJSON(
        _ stdout: String,
        wantedTokens: Set<String>,
        pathExists: (String) -> Bool = AppsService.pathExists
    ) -> [String: CaskMetadataInfo] {
        guard let data = extractJSONObject(from: stdout),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let casks = root["casks"] as? [[String: Any]] else {
            return [:]
        }
        let wanted = Set(wantedTokens.map { $0.lowercased() })
        var map: [String: CaskMetadataInfo] = [:]
        for cask in casks {
            guard let token = cask["token"] as? String else { continue }
            let key = token.lowercased()
            let fullToken = cask["full_token"] as? String
            let fullKey = fullToken?.lowercased()
            guard wanted.contains(key) || (fullKey.map { wanted.contains($0) } ?? false) else { continue }
            let names = cask["name"] as? [String]
            let displayName = names?.first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty })
            var appPath: String?
            if let artifacts = cask["artifacts"] as? [[String: Any]] {
                for art in artifacts {
                    if let target = art["target"] as? String, target.hasSuffix(".app"), pathExists(target) {
                        appPath = target
                        break
                    }
                    if let apps = art["app"] as? [Any], let first = apps.first as? String, first.hasSuffix(".app") {
                        let candidate = "/Applications/\(first)"
                        if pathExists(candidate) {
                            appPath = candidate
                            break
                        }
                    }
                }
            }
            let info = CaskMetadataInfo(displayName: displayName, fullToken: fullToken, appPath: appPath)
            map[key] = info
            if let fullKey, fullKey != key {
                map[fullKey] = info
            }
        }
        return map
    }

    private static func fetchCaskMetadata(brew: String, tokens: [String]) async -> [String: CaskMetadataInfo] {
        let safeTokens = tokens.filter { !$0.isEmpty && !$0.hasPrefix("-") }
        guard !safeTokens.isEmpty else { return [:] }
        let res = await ShellRunner.run(
            executable: brew,
            arguments: ["info", "--cask", "--json=v2", "--installed"],
            environment: ["HOMEBREW_NO_AUTO_UPDATE": "1", "HOMEBREW_NO_ENV_HINTS": "1"],
            timeoutSeconds: 20
        )
        guard res.exitCode == 0 else { return [:] }
        return parseCaskMetadataJSON(res.stdout, wantedTokens: Set(safeTokens))
    }

    static func classifyCaskUpgradeOutcome(
        exitCode: Int32,
        stdout: String,
        stderr: String,
        cancelled: Bool
    ) -> CaskUpgradeResult {
        if cancelled {
            return .cancelled
        }
        let cleanOut = ShellRunner.stripANSI(stdout)
        let cleanErr = ShellRunner.stripANSI(stderr)
        let combined = [cleanErr, cleanOut].joined(separator: "\n")
        let lower = combined.lowercased()

        if exitCode == 0 {
            if lower.contains("not upgrading") {
                if lower.contains("already installed") || lower.contains("latest version") {
                    return .alreadyUpToDate
                }
                return .failed(summarizeBrewFailure(stdout: cleanOut, stderr: cleanErr, exitCode: exitCode))
            }
            return .updated
        }

        if lower.contains("incorrect password") || lower.contains("sorry, try again") || lower.contains("no password was provided") {
            return .failed("Administrator authentication failed.")
        }
        if lower.contains("a terminal is required to read the password") {
            return .failed("Administrator password prompt was unavailable.")
        }
        if lower.contains("it seems there is already an app at") {
            return .failed("An existing copy of the app is already in /Applications. Reinstall or update it from the app itself.")
        }
        if exitCode == -1 && cleanErr.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "timed out" {
            return .failed("Update timed out after 5 minutes.")
        }
        if lower.contains("operation not permitted") || lower.contains("permission denied") {
            return .failed("Permission denied while replacing the app. Close the app and try again.")
        }
        return .failed(summarizeBrewFailure(stdout: cleanOut, stderr: cleanErr, exitCode: exitCode))
    }

    private static func summarizeBrewFailure(stdout: String, stderr: String, exitCode: Int32) -> String {
        let lines = (stderr + "\n" + stdout)
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        if let errLine = lines.first(where: { $0.hasPrefix("Error:") }) {
            let trimmed = String(errLine.dropFirst("Error:".count)).trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty {
                return trimmed.count > 160 ? String(trimmed.prefix(157)) + "..." : trimmed
            }
        }
        if let warnLine = lines.first(where: { $0.hasPrefix("Warning: Not upgrading") }) {
            let trimmed = String(warnLine.dropFirst("Warning:".count)).trimmingCharacters(in: .whitespaces)
            return trimmed.count > 160 ? String(trimmed.prefix(157)) + "..." : trimmed
        }
        if let meaningful = lines.last(where: { !$0.hasPrefix("Warning:") && !$0.hasPrefix("Report this issue") && !$0.hasPrefix("http") && !$0.hasPrefix("/") }) {
            return meaningful.count > 160 ? String(meaningful.prefix(157)) + "..." : meaningful
        }
        return "Homebrew exited with status \(exitCode)."
    }

    func checkHomebrewUpdates() async -> [AppUpdateItem] {
        guard let brew = ShellRunner.brewPath else { return [] }
        let res = await ShellRunner.run(
            executable: brew,
            arguments: ["outdated", "--cask", "--json=v2"],
            environment: ["HOMEBREW_NO_ENV_HINTS": "1"],
            timeoutSeconds: 30
        )
        guard res.exitCode == 0 else { return [] }
        let entries = Self.parseHomebrewOutdatedJSON(res.stdout)
        guard !entries.isEmpty else { return [] }

        let caskMap = await Self.runOffCooperativePool { Self.buildHomebrewCaskMap() }
        var appPathByToken: [String: String] = [:]
        for (appPath, token) in caskMap.byAppPath {
            appPathByToken[token.lowercased()] = appPath
        }
        let metadata = await Self.fetchCaskMetadata(brew: brew, tokens: entries.map(\.token))

        return entries.map { entry in
            let meta = metadata[entry.token.lowercased()]
            let fallbackName = entry.token
                .replacingOccurrences(of: "-", with: " ")
                .capitalized
            let resolvedAppPath = appPathByToken[entry.token.lowercased()] ?? meta?.appPath
            return AppUpdateItem(
                id: entry.token,
                name: meta?.displayName ?? fallbackName,
                token: entry.token,
                upgradeToken: meta?.fullToken ?? entry.token,
                currentVersion: entry.currentVersion,
                latestVersion: entry.latestVersion,
                appPath: resolvedAppPath
            )
        }
    }

    static func writeAskpassHelper(
        in tempDir: URL,
        appLabel: String,
        osascriptPath: String = "/usr/bin/osascript"
    ) throws -> (askpassURL: URL, cancelFlagURL: URL) {
        let fm = FileManager.default
        let askpassURL = tempDir.appendingPathComponent("askpass.sh")
        let labelURL = tempDir.appendingPathComponent("label.txt")
        let cancelFlagURL = tempDir.appendingPathComponent("cancelled")
        let escapedOsascript = osascriptPath.replacingOccurrences(of: "'", with: "'\\''")
        let askpassScript = """
        #!/bin/sh
        dir=$(/usr/bin/dirname "$0")
        app=$(/bin/cat "$dir/label.txt" 2>/dev/null)
        errfile="$dir/osascript.err"
        pw=$('\(escapedOsascript)' -e 'on run argv' -e 'text returned of (display dialog ("Mirix Cleaner needs your administrator password to update " & item 1 of argv & " via Homebrew.") default answer "" with hidden answer with title "Administrator Password" buttons {"Cancel", "OK"} default button "OK")' -e 'end run' -- "$app" 2>"$errfile")
        rc=$?
        if [ $rc -ne 0 ]; then
            if /usr/bin/grep -qiE -- '(-128|user cancel)' "$errfile" 2>/dev/null; then
                : > "$dir/cancelled" 2>/dev/null
            else
                /bin/cat "$errfile" >&2 2>/dev/null
            fi
            exit 1
        fi
        printf '%s\\n' "$pw"
        """
        try appLabel.write(to: labelURL, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: labelURL.path)
        try askpassScript.write(to: askpassURL, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: askpassURL.path)
        return (askpassURL, cancelFlagURL)
    }

    func upgradeCask(token: String, displayName: String? = nil) async -> CaskUpgradeResult {
        guard let brew = ShellRunner.brewPath else {
            return .failed("Homebrew was not found on this Mac.")
        }
        guard !token.isEmpty && !token.hasPrefix("-") else {
            return .failed("Invalid Homebrew cask token.")
        }
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("mirix-askpass-\(UUID().uuidString)", isDirectory: true)
        do {
            try fm.createDirectory(at: tempDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch {
            return .failed("Could not prepare update helper.")
        }
        defer { try? fm.removeItem(at: tempDir) }

        let trimmedName = displayName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let appLabel = (trimmedName?.isEmpty == false ? trimmedName! : token)
        let helper: (askpassURL: URL, cancelFlagURL: URL)
        do {
            helper = try Self.writeAskpassHelper(in: tempDir, appLabel: appLabel)
        } catch {
            return .failed("Could not prepare administrator password helper.")
        }

        let res = await ShellRunner.run(
            executable: brew,
            arguments: ["upgrade", "--cask", "--", token],
            environment: [
                "HOMEBREW_NO_AUTO_UPDATE": "1",
                "HOMEBREW_NO_ENV_HINTS": "1",
                "SUDO_ASKPASS": helper.askpassURL.path
            ],
            timeoutSeconds: 300
        )

        let wasCancelled = fm.fileExists(atPath: helper.cancelFlagURL.path)
        return Self.classifyCaskUpgradeOutcome(
            exitCode: res.exitCode,
            stdout: res.stdout,
            stderr: res.stderr,
            cancelled: wasCancelled
        )
    }

    func scanStartupItems() async -> [StartupItem] {
        let uid = getuid()
        let launchctlRes = await ShellRunner.run(executable: "/bin/launchctl", arguments: ["list"], timeoutSeconds: 10)
        var loadedLabels = Set<String>()
        var runningLabels = Set<String>()
        for line in launchctlRes.stdout.components(separatedBy: .newlines) {
            let parts = line.split(whereSeparator: { $0 == "\t" || $0 == " " })
            if parts.count >= 3 {
                let pid = String(parts[0])
                let label = String(parts[2])
                guard label != "Label" else { continue }
                loadedLabels.insert(label)
                if pid != "-" && Int(pid) != nil {
                    runningLabels.insert(label)
                }
            }
        }

        let guiDisabledRes = await ShellRunner.run(
            executable: "/bin/launchctl",
            arguments: ["print-disabled", "gui/\(uid)"],
            timeoutSeconds: 10
        )
        let sysDisabledRes = await ShellRunner.run(
            executable: "/bin/launchctl",
            arguments: ["print-disabled", "system"],
            timeoutSeconds: 10
        )

        let guiOverrides = Self.parseLaunchctlDisabled(
            output: guiDisabledRes.exitCode == 0 ? guiDisabledRes.stdout : nil,
            fallbackPlistPath: "/var/db/com.apple.xpc.launchd/disabled.\(uid).plist"
        )
        let sysOverrides = Self.parseLaunchctlDisabled(
            output: sysDisabledRes.exitCode == 0 ? sysDisabledRes.stdout : nil,
            fallbackPlistPath: "/var/db/com.apple.xpc.launchd/disabled.plist"
        )

        let loadedCopy = loadedLabels
        let runningCopy = runningLabels
        let homePath = self.home
        return await Self.runOffCooperativePool {
            let fm = FileManager.default
            let locations: [(String, String)] = [
                ("User", "\(homePath)/Library/LaunchAgents"),
                ("System", "/Library/LaunchAgents"),
                ("Daemon", "/Library/LaunchDaemons")
            ]
            var results: [StartupItem] = []

            for (scope, dir) in locations {
                guard let entries = try? fm.contentsOfDirectory(atPath: dir) else { continue }
                let overrides = (scope == "Daemon") ? sysOverrides : guiOverrides
                for entry in entries where entry.hasSuffix(".plist") {
                    let full = "\(dir)/\(entry)"
                    guard let dict = NSDictionary(contentsOfFile: full) else { continue }
                    let label = (dict["Label"] as? String) ?? entry.replacingOccurrences(of: ".plist", with: "")
                    var program = (dict["Program"] as? String) ?? ""
                    if program.isEmpty, let args = dict["ProgramArguments"] as? [String], let first = args.first {
                        program = first
                    }
                    let plistDisabled = (dict["Disabled"] as? Bool) ?? false
                    let isLoaded = loadedCopy.contains(label)
                    let isEnabled = overrides[label].map { !$0 } ?? (!plistDisabled || isLoaded)
                    results.append(StartupItem(
                        id: full,
                        label: label,
                        program: ShellRunner.displayPath(program),
                        plistPath: full,
                        scope: scope,
                        isEnabled: isEnabled,
                        isRunning: runningCopy.contains(label)
                    ))
                }
            }
            return results.sorted { $0.label.lowercased() < $1.label.lowercased() }
        }
    }

    private static func parseLaunchctlDisabled(output: String?, fallbackPlistPath: String) -> [String: Bool] {
        if let output {
            var map: [String: Bool] = [:]
            for line in output.components(separatedBy: .newlines) {
                guard let arrowRange = line.range(of: "=>") else { continue }
                let rawKey = line[..<arrowRange.lowerBound]
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                let rawVal = line[arrowRange.upperBound...]
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .lowercased()
                guard !rawKey.isEmpty else { continue }
                if rawVal == "disabled" || rawVal == "true" {
                    map[rawKey] = true
                } else if rawVal == "enabled" || rawVal == "false" {
                    map[rawKey] = false
                }
            }
            return map
        }

        if let dict = NSDictionary(contentsOfFile: fallbackPlistPath) {
            var map: [String: Bool] = [:]
            for (k, v) in dict {
                guard let key = k as? String, let val = v as? Bool else { continue }
                map[key] = val
            }
            return map
        }
        return [:]
    }

    func toggleStartupItem(_ item: StartupItem, enable: Bool) async -> Bool {
        guard item.scope == "User" else { return false }
        let uid = getuid()
        let domain = "gui/\(uid)"
        let serviceTarget = "\(domain)/\(item.label)"

        if enable {
            let enableRes = await ShellRunner.run(
                executable: "/bin/launchctl",
                arguments: ["enable", serviceTarget],
                timeoutSeconds: 10
            )
            let bootstrapRes = await ShellRunner.run(
                executable: "/bin/launchctl",
                arguments: ["bootstrap", domain, item.plistPath],
                timeoutSeconds: 10
            )
            let alreadyLoaded = bootstrapRes.exitCode == 5
                || bootstrapRes.exitCode == 37
                || bootstrapRes.stderr.localizedCaseInsensitiveContains("already loaded")
                || bootstrapRes.stderr.localizedCaseInsensitiveContains("already bootstrapped")
            return enableRes.exitCode == 0 && (bootstrapRes.exitCode == 0 || alreadyLoaded)
        } else {
            func isNotLoaded(_ res: ShellResult) -> Bool {
                res.exitCode == 3
                    || res.exitCode == 113
                    || res.stderr.localizedCaseInsensitiveContains("no such process")
                    || res.stderr.localizedCaseInsensitiveContains("could not find")
            }

            let disableRes = await ShellRunner.run(
                executable: "/bin/launchctl",
                arguments: ["disable", serviceTarget],
                timeoutSeconds: 10
            )
            let bootoutRes = await ShellRunner.run(
                executable: "/bin/launchctl",
                arguments: ["bootout", domain, item.plistPath],
                timeoutSeconds: 10
            )
            var fallbackRes: ShellResult?
            if bootoutRes.exitCode != 0 && !isNotLoaded(bootoutRes) {
                fallbackRes = await ShellRunner.run(
                    executable: "/bin/launchctl",
                    arguments: ["bootout", serviceTarget],
                    timeoutSeconds: 10
                )
            }
            let bootoutOK = bootoutRes.exitCode == 0
                || isNotLoaded(bootoutRes)
                || (fallbackRes.map { $0.exitCode == 0 || isNotLoaded($0) } ?? false)
            return disableRes.exitCode == 0 && bootoutOK
        }
    }

    private static func spotlightLastUsedDate(for path: String) -> Date? {
        guard let item = MDItemCreate(kCFAllocatorDefault, path as CFString),
              let value = MDItemCopyAttribute(item, kMDItemLastUsedDate) else {
            return nil
        }
        return value as? Date
    }
}
