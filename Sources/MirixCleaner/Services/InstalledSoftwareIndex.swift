import CoreServices
import Darwin
import Foundation

/// Everything that can own a data folder on this Mac, collected from the Mac itself.
///
/// A folder counts as a leftover only when nothing here can own it, so every source errs on the side of "installed":
/// apps on any disk, plug-ins, package managers, command line tools and components of macOS.
struct InstalledSoftwareIndex: Sendable {
    /// Where to look. `Layout.mac` describes a real Mac.
    struct Layout: Sendable {
        /// Folders with apps and how deep to look for them.
        var appRoots: [(path: String, depth: Int)] = []
        /// Apps found by Spotlight, including other disks and unusual places.
        var knownApps: [String] = []
        /// Folders with plug-ins, preference panes, screen savers and other bundles that keep their own data.
        var pluginRoots: [String] = []
        /// Folders whose entries are named after installed packages.
        var packageRoots: [String] = []
        /// Folders whose entries are named after installed games.
        var gameRoots: [String] = []
        /// Folders with command line tools.
        var toolRoots: [String] = []
        /// Folders with components of macOS. Its own data folders are named after them.
        var systemRoots: [String] = []
        /// Folders with background jobs.
        var jobRoots: [String] = []
        /// Shell profiles. Together with the files they load, jobs, `schedule` and commands on PATH they can run something
        /// from any folder.
        var shellProfiles: [String] = []
        /// Text of the user's crontab.
        var schedule = ""
        var home = ""
    }

    private var apps = Set<String>()
    let home: String
    private(set) var bundleIDs = Set<String>()
    /// `com.jetbrains` from `com.jetbrains.WebStorm`.
    private(set) var vendors = Set<String>()
    /// Data folder names of installed JetBrains IDEs, such as `WebStorm2024.3`.
    private(set) var ideDataFolders = Set<String>()
    private var names = Set<String>()
    /// Names of apps and vendors that may also match a longer or a slightly different folder name.
    private var looseNames = Set<String>()
    private var appNames = Set<String>()
    /// Packages and command line tools.
    private var toolNames = Set<String>()
    /// `HP` from "HP Smart": such a vendor is too short to be compared in any other way.
    private var firstWords = Set<String>()
    private var systemNames = Set<String>()
    /// Vendors of parts of macOS outside `com.apple`: open source such as `org.cups`, and Shortcuts, which Apple bought.
    private var systemVendors: Set<String> = ["is.workflow"]
    /// Lowercased lines of jobs, shell profiles and commands on PATH that mention a path in home or in `/Library`. Bytes,
    /// because hundreds of folders are looked up here.
    private var references = Data()

    init(layout: Layout) {
        home = layout.home
        for root in layout.appRoots {
            Self.collectApps(in: root.path, depth: root.depth, into: &apps)
        }
        apps.formUnion(layout.knownApps.filter { !Self.isDiscarded($0) }.compactMap(Self.realPath))
        for app in apps {
            record(app: app)
        }
        // Plug-ins keep libraries in a folder of their vendor: 60 GB of samples belong to a plug-in, not to an app.
        for root in layout.pluginRoots {
            for entry in Self.entries(of: root) {
                record(bundle: "\(root)/\(entry)", loose: true)
            }
        }
        for root in layout.gameRoots {
            let games = Self.entries(of: root).map(Self.key)
            names.formUnion(games)
            appNames.formUnion(games)
        }
        var profiles = layout.shellProfiles.compactMap { Self.script($0, home: home) }
        profiles += Set(profiles.flatMap(Self.paths).flatMap(Self.loadedFiles)).compactMap { Self.script($0, home: home) }
        var mentioned = profiles + [layout.schedule]
        // A job or a command is often a small script, and only the script names the folder it works with.
        var scripts = Set(Self.paths(in: Self.expandingHome(layout.schedule, home: home)))
        // Whatever the package manager is called, its tools are in a folder that a profile adds to PATH.
        let ownRoots = Set(profiles.flatMap(Self.paths)).filter { !Self.isPartOfSystem($0) }
        for (root, isOwn) in (layout.packageRoots + layout.toolRoots).map({ ($0, false) }) + ownRoots.map({ ($0, true) }) {
            for entry in Self.entries(of: root) {
                let path = "\(root)/\(entry)"
                // A broken link is what a removed app leaves behind.
                guard let target = Self.realPath(path), !Self.isRemovedCask(target), !isOwn || Self.isProgram(target) else { continue }
                toolNames.formUnion([Self.key(entry), Self.unversioned(entry)])
                if target != path, target.hasPrefix(home + "/") || target.contains("/Library/Application Support/") { mentioned.append(target) }
                if Self.isScript(target) { scripts.insert(target) }
            }
        }
        for root in layout.jobRoots {
            for entry in Self.entries(of: root) where entry.hasSuffix(".plist") {
                let job = Self.plist("\(root)/\(entry)") ?? [:]
                let command = job["ProgramArguments"] as? [String] ?? []
                let texts = Self.texts(in: job)
                mentioned += texts
                scripts.formUnion(texts.filter { !$0.hasPrefix("/Volumes/") } + texts.flatMap { Self.paths(in: Self.expandingHome($0, home: home)) })
                // Some services have no app. The job of a removed app stays behind too, but its program is gone.
                if let program = job["Program"] as? String ?? command.first, Self.realPath(program) != nil {
                    record(identifier: job["Label"] as? String, loose: false)
                    let path = program as NSString
                    if !Self.isPartOfSystem(path.deletingLastPathComponent) { toolNames.insert(Self.key(path.lastPathComponent)) }
                }
            }
        }
        // Larger ones are whole programs in one file, npm has hundreds of them.
        mentioned += scripts.compactMap { path in autoreleasepool { Self.script(path, home: home, limit: 65_536, onlyPaths: true) } }
        names.formUnion(toolNames)
        references = Data(Self.expandingHome(mentioned.joined(separator: "\n").replacingOccurrences(of: "\\ ", with: " "), home: home)
            .lowercased().split(separator: "\n").filter { $0.contains("\(home.lowercased())/") || $0.contains("/library/") }.joined(separator: "\n").utf8)
        vendors = Set(bundleIDs.compactMap(Self.vendor))
        for root in layout.systemRoots {
            for entry in Self.entries(of: root) {
                recordSystemComponent(entry)
            }
        }
        systemNames.formUnion(Self.appleDataFolders.map(Self.key))
        for set in [\InstalledSoftwareIndex.names, \.looseNames, \.appNames, \.systemNames] {
            self[keyPath: set].remove("")
        }
    }

    // MARK: - Questions

    /// True when macOS or something installed can own a folder with this plain name.
    func owns(folder name: String) -> Bool {
        let key = Self.key(name)
        // A name without letters says nothing about the owner.
        guard key.count >= 2, !key.allSatisfy(\.isNumber) else { return true }
        if isSystem(folder: name) || names.contains(key) || firstWords.contains(key) || Self.sharedFolders.contains(key) { return true }

        // "Blender 4.2" belongs to Blender, "DxO Labs" to DxO PhotoLab, "pypoetry" to poetry, "example-desktop" to Example.
        for short in [Self.unversioned(name), Self.firstWord(name)] where short.count >= 3 && names.contains(short) {
            return true
        }
        for prefix in ["py", "node", "go", "lib"] where key.hasPrefix(prefix) {
            let rest = String(key.dropFirst(prefix.count))
            if rest.count >= 4, names.contains(rest) { return true }
        }
        for suffix in ["desktop", "app", "cli", "browser", "client", "mac"] where key.hasSuffix(suffix) {
            let rest = String(key.dropLast(suffix.count))
            if rest.count >= 3, names.contains(rest) { return true }
        }
        return looseNames.contains { Self.looksRelated(key, $0) }
    }

    func isSystem(folder name: String) -> Bool {
        name.lowercased().hasPrefix("com.apple.") || systemNames.contains(Self.key(name))
    }

    /// True when a background job, a shell profile or a command on PATH points to this path or into it.
    func isReferenced(_ path: String) -> Bool {
        let wanted = Data(path.lowercased().utf8), partsOfName = "abcdefghijklmnopqrstuvwxyz0123456789_.-".utf8
        var rest = references.startIndex..<references.endIndex
        while let match = references.range(of: wanted, in: rest) {
            // `Example` is not mentioned by `Example-2`.
            guard match.upperBound < references.endIndex, partsOfName.contains(references[match.upperBound]) else { return true }
            rest = match.upperBound..<references.endIndex
        }
        return false
    }

    /// When an app inside this folder was last launched. Builds have too many files to look at each of them, so only known apps
    /// and those near the top count.
    func lastLaunch(in folder: String) -> Date? {
        let inside = folder + "/"
        var found = apps.filter { $0.hasPrefix(inside) }
        Self.collectApps(in: folder, depth: 1, into: &found)
        return Self.lastLaunch(of: found, home: home)
    }

    /// The same for an app at any depth.
    static func lastLaunch(anywhereIn folder: String, home: String) -> Date? {
        guard let files = FileManager.default.enumerator(atPath: folder) else { return nil }
        var found = Set<String>()
        while let file = files.nextObject() as? String {
            // After a file or a link `skipDescendants` leaves out the rest of the folder around it.
            guard file.lowercased().hasSuffix(".app"), files.fileAttributes?[.type] as? FileAttributeType == .typeDirectory else { continue }
            found.insert("\(folder)/\(file)")
            files.skipDescendants()
        }
        return lastLaunch(of: found, home: home)
    }

    /// A launch does not change the app itself, so the date comes from Spotlight and from what the app keeps at home.
    private static func lastLaunch(of apps: Set<String>, home: String) -> Date? {
        apps.flatMap { app -> [Date] in
            let opened = MDItemCreate(kCFAllocatorDefault, app as CFString).flatMap { MDItemCopyAttribute($0, kMDItemLastUsedDate) as? Date }
            let id = plist("\(app)/Contents/Info.plist")?["CFBundleIdentifier"] as? String ?? ""
            let traces = ["Preferences/\(id).plist", "Caches/\(id)", "HTTPStorages/\(id)", "Saved Application State/\(id).savedState"]
            return [opened].compactMap { $0 } + (id.isEmpty ? [] : traces).compactMap { trace in
                var info = stat()
                guard lstat("\(home)/Library/\(trace)", &info) == 0 else { return nil }
                return Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec))
            }
        }.max()
    }

    /// True when an installed app, plug-in or helper uses this identifier, its parent or its extension.
    func owns(identifier: String) -> Bool {
        let lower = identifier.lowercased()
        if Self.vendor(of: lower).map(systemVendors.contains) == true { return true }
        var parent = lower
        while !bundleIDs.contains(parent), let dot = parent.lastIndex(of: ".") {
            parent = String(parent[..<dot])
        }
        let children = lower + "."
        if bundleIDs.contains(parent) || bundleIDs.contains(where: { $0.hasPrefix(children) }) { return true }
        let parts = Self.identifierParts(lower)
        // Java apps keep settings under a name without a domain: `jetbrains.db.253`.
        if let first = parts.first, lower.hasPrefix(first + "."), vendors.contains(where: { $0.hasSuffix("." + first) }) { return true }
        // Tools have no identifier and an app may have changed its own, so the last part is compared with their names.
        // `com.vercel.cli` belongs to vercel, general words are not among the parts.
        return parts.last.map { toolNames.contains($0) || appNames.contains($0) } ?? false
    }

    /// True when something installed may know data under this identifier, although nothing uses it now: another app of the
    /// vendor is here or an app with a similar name.
    func mayOwn(identifier: String) -> Bool {
        if let vendor = Self.vendor(of: identifier), vendors.contains(vendor),
           let name = vendor.split(separator: ".").last, !Self.genericParts.contains(String(name)) { return true }
        return Self.identifierParts(identifier).contains { part in
            appNames.contains(part) || looseNames.contains { Self.looksRelated(part, $0) }
        }
    }

    /// True for the exact name of an installed app. A general one proves nothing: there is an app called Documents, and every
    /// container has such a folder.
    func isApp(_ name: String) -> Bool {
        let key = Self.key(name)
        return appNames.contains(key) && !Self.sharedFolders.contains(key)
    }

    // MARK: - Names

    /// Lowercased letters and digits of any alphabet, so "T3 Code", "t3-code" and "T3Code" are the same.
    static func key(_ name: String) -> String {
        let folded = name.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        return String(String.UnicodeScalarView(folded.unicodeScalars.filter(CharacterSet.alphanumerics.contains)))
    }

    /// `Blender 4.2`, `python@3.12` and `pip3` without the version.
    private static func unversioned(_ name: String) -> String {
        key(name.replacingOccurrences(of: #"[ _@-]?v?\d[\d._-]*$"#, with: "", options: .regularExpression))
    }

    private static func firstWord(_ name: String) -> String {
        name.split { !$0.isLetter && !$0.isNumber }.first.map { key(String($0)) } ?? ""
    }

    /// Same vendor or product under slightly different names: `Valve Corporation` and `valvesoftware`, `Epic` and `epicgames`,
    /// or an addition to an app: `BetterDiscord`.
    private static func looksRelated(_ folder: String, _ name: String) -> Bool {
        let common = zip(folder, name).prefix { $0 == $1 }.count
        return common >= 5 || (common >= 4 && common == min(folder.count, name.count)) || (name.count >= 6 && folder.contains(name))
    }

    /// `com.example.App` gives `com.example`.
    static func vendor(of identifier: String) -> String? {
        let parts = identifier.lowercased().split(separator: ".")
        return parts.count >= 2 ? parts.prefix(2).joined(separator: ".") : nil
    }

    /// Meaningful parts of a bundle identifier: `com.github.example.Tool` gives `example` and `tool`.
    static func identifierParts(_ id: String) -> [String] {
        id.split(separator: ".").map { key(String($0)) }.filter { $0.count >= 3 && !genericParts.contains($0) }
    }

    private static let genericParts: Set<String> = [
        "com", "org", "net", "app", "dev", "www", "mac", "macos", "osx", "ios", "xyz", "pro", "tech", "software", "company",
        "group", "cleaner", "desktop", "client", "helper", "agent", "service", "launcher", "installer", "updater", "shipit", "beta",
        "nightly", "stable", "electron", "browser", "cli", "github", "gitlab", "sourceforge", "googlecode", "todesktop", "example"
    ]

    /// Names too general to belong to one app.
    private static let sharedFolders: Set<String> = [
        "caches", "logs", "data", "temp", "tmp", "backup", "backups", "shared", "common", "plugins", "extensions",
        "fonts", "scripts", "templates", "resources", "default", "preferences", "settings", "user", "users", "documents", "library"
    ]

    /// Data folders of macOS and Apple apps that are not named after a system component.
    private static let appleDataFolders: [String] = [
        "Animoji", "Apple", "AppleMobileSync", "Assistant", "Automator", "Baseband", "CallHistoryDB",
        "CallHistoryTransactions", "Compressor", "CrashReporter", "Developer", "DiagnosticReports",
        "DiagnosticReportsForNewHardware", "Final Cut Pro", "GameKit", "GarageBand", "iBooks", "iDVD",
        "iLifeAssetManagement", "iLifeMediaBrowser", "iMovie", "iPhoto", "iPod", "iTunes", "iWork", "Instruments",
        "iCloud", "Knowledge", "Logic", "MainStage", "MobileDevice", "MobileSync", "Motion", "ProApps",
        "PrivacyPreservingMeasurement", "Quarantine", "SESStorage", "Script Editor", "Simulator", "Syncing",
        "System Preferences", "TCC", "TrustedPeersHelper", "Ubiquity", "Xcode"
    ]

    // MARK: - Collecting

    private mutating func record(app path: String) {
        // iPhone and iPad apps keep their bundle in a wrapper.
        let info = Self.plist("\(path)/Contents/Info.plist") ?? Self.plist("\(path)/WrappedBundle/Info.plist") ?? [:]
        let id = info["CFBundleIdentifier"] as? String
        // Apple's own apps are matched by exact name, "Photos" must not cover "Photoshop".
        let isApple = id?.lowercased().hasPrefix("com.apple.") ?? path.hasPrefix("/System/")
        let appNames = [((path as NSString).lastPathComponent as NSString).deletingPathExtension]
            + ["CFBundleName", "CFBundleDisplayName", "CFBundleExecutable"].compactMap { info[$0] as? String }
        record(names: appNames, loose: !isApple)
        record(identifier: id, loose: !isApple)
        guard !isApple else { return }
        // "Avogadro 2" knows the data of "Avogadro".
        self.appNames.formUnion(appNames.flatMap { [Self.key($0), Self.unversioned($0)] })
        firstWords.formUnion(appNames.map(Self.firstWord))

        record(names: declaredDataNames(app: path, info: info), loose: true)
        recordHelpers(in: path)
    }

    /// Extensions, login items and helper apps have their own identifiers and containers.
    private mutating func recordHelpers(in bundle: String) {
        for folder in ["PlugIns", "XPCServices", "Helpers", "Frameworks", "Library/LoginItems", "Library/SystemExtensions", "Library/LaunchServices"] {
            let dir = "\(bundle)/Contents/\(folder)"
            for entry in Self.entries(of: dir) where !entry.hasSuffix(".framework") && !entry.hasSuffix(".dylib") {
                record(bundle: "\(dir)/\(entry)", loose: false)
                if entry.hasSuffix(".app") { recordHelpers(in: "\(dir)/\(entry)") }
            }
        }
    }

    private mutating func record(bundle path: String, loose: Bool) {
        let name = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        names.insert(Self.key(name))
        // Privileged helpers are plain files named after their identifier.
        if name.split(separator: ".").count >= 3 {
            bundleIDs.insert(name.lowercased())
        }
        let info = Self.plist("\(path)/Contents/Info.plist") ?? Self.plist("\(path)/Resources/Info.plist")
        record(identifier: info?["CFBundleIdentifier"] as? String, loose: loose)
    }

    private mutating func record(identifier: String?, loose: Bool) {
        guard let identifier, !identifier.isEmpty else { return }
        bundleIDs.insert(identifier.lowercased())
        for part in Self.identifierParts(identifier) where loose && !identifier.lowercased().hasPrefix("com.apple.") {
            if part.count >= 4 { looseNames.insert(part) } else { names.insert(part) }
        }
    }

    private mutating func record(names found: [String], loose: Bool) {
        for name in found {
            let key = Self.key(name)
            names.insert(key)
            if loose, key.count >= 4 { looseNames.insert(key) }
        }
    }

    private mutating func recordSystemComponent(_ entry: String) {
        var name = entry
        if let dot = name.lastIndex(of: "."), Self.systemExtensions.contains(String(name[dot...]).lowercased()) {
            name = String(name[..<dot])
        }
        guard name.lowercased().hasPrefix("com.apple.") else {
            systemNames.insert(Self.key(name))
            if name.split(separator: ".").count >= 3, let vendor = Self.vendor(of: name) { systemVendors.insert(vendor) }
            return
        }
        for part in name.dropFirst("com.apple.".count).split(separator: ".") {
            systemNames.insert(Self.key(String(part)))
        }
    }

    private static let systemExtensions: Set<String> = [
        ".framework", ".app", ".plist", ".appex", ".xpc", ".bundle", ".prefpane", ".service", ".plugin", ".kext"
    ]

    /// Names an app declares for its own data folder. They often differ from the name of the app:
    /// Visual Studio Code keeps data in `Code`, Electron apps use the name from the packed package.json.
    private mutating func declaredDataNames(app path: String, info: [String: Any]) -> [String] {
        let resources = "\(path)/Contents/Resources"
        var found: [String] = []

        // Chromium family, for example "Google/Chrome".
        if let dir = info["CrProductDirName"] as? String {
            found += dir.split(separator: "/").map(String.init) + [dir]
        }
        // Electron, Visual Studio Code family and NW.js.
        for file in ["app/package.json", "app/product.json", "app.nw/package.json"].map({ "\(resources)/\($0)" }) {
            if let json = Self.json(contents: Self.contents(file)) {
                found += ["name", "productName", "nameShort", "nameLong", "applicationName", "dataFolderName"].compactMap { json[$0] as? String }
            }
        }
        if let json = Self.json(contents: ElectronArchive.file("package.json", in: "\(resources)/app.asar")) {
            found += ["name", "productName"].compactMap { json[$0] as? String }
        }
        // JetBrains IDEs.
        if let json = Self.json(contents: Self.contents("\(resources)/product-info.json")) {
            found += ["name", "productVendor", "dataDirectoryName"].compactMap { json[$0] as? String }
            if let dir = json["dataDirectoryName"] as? String { ideDataFolders.insert(dir.lowercased()) }
        }
        // Unity games: company on the first line, product on the second.
        if let text = Self.contents("\(resources)/Data/app.info").flatMap({ String(data: $0, encoding: .utf8) }) {
            found += text.split(whereSeparator: \.isNewline).prefix(2).map(String.init)
        }
        // Firefox family.
        if let text = Self.contents("\(resources)/application.ini").flatMap({ String(data: $0, encoding: .utf8) }) {
            for line in text.split(whereSeparator: \.isNewline) {
                let pair = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                if pair.count == 2, ["Vendor", "Name", "RemotingName", "Profile"].contains(pair[0]) {
                    found += pair[1].split(separator: "/").map(String.init)
                }
            }
        }
        return found
    }

    private static func collectApps(in dir: String, depth: Int, into apps: inout Set<String>) {
        for entry in entries(of: dir) {
            let full = "\(dir)/\(entry)"
            if entry.lowercased().hasSuffix(".app") {
                if let app = realPath(full) {
                    apps.insert(app)
                } else if (try? FileManager.default.destinationOfSymbolicLink(atPath: full))?.contains("/Volumes/") == true {
                    // The app was moved to a disk that is not connected now. Its name is still known.
                    apps.insert(full)
                }
            } else if depth > 0, isFolder(full), !entry.contains(".") || depth > 1 {
                collectApps(in: full, depth: depth - 1, into: &apps)
            }
        }
    }

    /// Copies in Trash and backups do not make an app installed.
    private static func isDiscarded(_ path: String) -> Bool {
        ["/.Trash/", "/.Trashes/", "/Backups.backupdb/", "/.MobileBackups/", "/.timemachine/", ".backupbundle/"].contains(where: path.contains)
    }

    /// Homebrew keeps an app in its list after the app was dragged to Trash, only the link to the app breaks.
    private static func isRemovedCask(_ path: String) -> Bool {
        guard ((path as NSString).deletingLastPathComponent as NSString).lastPathComponent == "Caskroom" else { return false }
        let apps = entries(of: path).flatMap { version in entries(of: "\(path)/\(version)").map { "\(path)/\(version)/\($0)" } }
            .filter { $0.hasSuffix(".app") }
        return !apps.isEmpty && apps.allSatisfy { realPath($0) == nil }
    }

    /// Tools of macOS own no apps: `com.example.mail` does not belong to `/usr/bin/mail`.
    static func isPartOfSystem(_ folder: String) -> Bool {
        ["/bin", "/sbin", "/usr/bin", "/usr/sbin"].contains(folder)
            || ["/System/", "/Library/Apple/", "/var/run/com.apple."].contains(where: folder.hasPrefix)
    }

    // MARK: - Files

    private static func entries(of dir: String) -> [String] {
        let all = (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []
        return all.filter { !$0.hasPrefix(".") }
    }

    private static func isFolder(_ path: String) -> Bool {
        var st = stat()
        // Listing a folder that is only in the cloud downloads it.
        return stat(path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFDIR && st.st_flags & UInt32(SF_DATALESS) == 0
    }

    private static func isProgram(_ path: String) -> Bool {
        var st = stat()
        return stat(path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFREG && access(path, X_OK) == 0
    }

    /// Starts with `#!`. Most tools are large binaries, so only two bytes are read.
    private static func isScript(_ path: String) -> Bool {
        guard isProgram(path), let file = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? file.close() }
        return (try? file.read(upToCount: 2)) == Data("#!".utf8)
    }

    private static func realPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    private static func contents(_ path: String, limit: Int = 4_000_000) -> Data? {
        var st = stat()
        // `attributesOfItem` tells the size of a link, not of the file behind it.
        guard stat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_size > 0, st.st_size <= limit else { return nil }
        return FileManager.default.contents(atPath: path)
    }

    /// Text of a shell script with the home folder written in full, nil for anything that is not text. With `onlyPaths` a
    /// line that cannot name a folder in home or in `/Library` is left out.
    private static func script(_ path: String, home: String, limit: Int = 1_000_000, onlyPaths: Bool = false) -> String? {
        guard var data = contents(path, limit: limit), !data.contains(0) else { return nil }
        if onlyPaths {
            let marks = ["~/", "HOME", "\(home)/", "\(home.lowercased())/", "/Library/", "/library/"].map { Data($0.utf8) }
            let newLine = UInt8(ascii: "\n")
            data = Data(data.split(separator: newLine).filter { line in marks.contains { line.range(of: $0) != nil } }.joined(separator: [newLine]))
        }
        return expandingHome(String(decoding: data, as: UTF8.self), home: home)
    }

    private static func expandingHome(_ text: String, home: String) -> String {
        text.replacingOccurrences(
            of: #"(~|"?\$HOME"?|"?\$\{HOME\}"?)/"#, with: NSRegularExpression.escapedTemplate(for: home + "/"), options: .regularExpression
        )
    }

    /// Full paths without spaces in a script. Other disks are left out, a network one can hang for minutes.
    private static func paths(in script: String) -> [String] {
        let text = script as NSString
        let paths = try? NSRegularExpression(pattern: #"/(?!Volumes/)(?:[^\s:;,"'`$()<>|&\\{]+|\{[^{}\s]*\}|\{)+"#)
        return paths?.matches(in: script, range: NSRange(location: 0, length: text.length)).map { text.substring(with: $0.range) } ?? []
    }

    /// The file itself, the files behind `~/.zsh/*.zsh` or `~/.{path,aliases}`, and those that a shell or Oh My Zsh loads from a
    /// folder named in a profile.
    private static func loadedFiles(_ path: String) -> [String] {
        var found = glob_t()
        defer { globfree(&found) }
        glob(path, GLOB_BRACE, nil, &found)
        glob("\(path)/{.zshrc,.zprofile,.zshenv,*.zsh,custom/*.zsh}", GLOB_BRACE | GLOB_APPEND, nil, &found)
        return (0..<Int(found.gl_pathc)).compactMap { found.gl_pathv[$0].map { String(cString: $0) } }
    }

    /// Every text of a job. A folder can also be in its environment, among the paths it watches or in the path of its log.
    private static func texts(in value: Any) -> [String] {
        if let text = value as? String { return [text] }
        if let list = value as? [Any] { return list.flatMap(texts) }
        // `KeepAlive` has paths among its keys.
        return (value as? [String: Any])?.flatMap { [$0.key] + texts(in: $0.value) } ?? []
    }

    private static func plist(_ path: String) -> [String: Any]? {
        contents(path).flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) } as? [String: Any]
    }

    private static func json(contents: Data?) -> [String: Any]? {
        contents.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
    }
}

// MARK: - A real Mac

extension InstalledSoftwareIndex.Layout {
    /// `root` is empty for the Mac itself, checks pass a folder with a made-up one.
    static func mac(root: String = "", home: String, knownApps: [String], schedule: String) -> Self {
        let disks = ((try? FileManager.default.contentsOfDirectory(atPath: "\(root)/Volumes")) ?? [])
            .map { "\(root)/Volumes/\($0)" }
            .filter(isLocalDisk)
        let packagePrefixes = ["/opt/homebrew", "/usr/local", "/opt/local"].map { root + $0 }
        let pluginFolders = [
            "Audio/Plug-Ins/Components", "Audio/Plug-Ins/VST", "Audio/Plug-Ins/VST3", "Audio/Plug-Ins/HAL", "Audio/Plug-Ins/CLAP",
            "Audio/MIDI Drivers", "CoreMediaIO/Plug-Ins/DAL", "Extensions", "Frameworks", "Image Capture/Devices", "Input Methods",
            "Internet Plug-Ins", "PreferencePanes", "Printers", "QuickLook", "Screen Savers", "Services", "Spotlight",
            // Disk formats, video codecs, Java, Pro Tools, OpenFX hosts such as DaVinci Resolve, Final Cut Pro, Adobe apps.
            "Filesystems", "Video/Plug-Ins", "Java/JavaVirtualMachines", "Application Support/Avid/Audio/Plug-Ins", "OFX/Plugins",
            "Plug-Ins/FxPlug", "Application Support/Adobe/Common/Plug-ins/7.0/MediaCore", "Application Support/Adobe/Plug-Ins/CC",
            "Application Support/Adobe/CEP/extensions"
        ]
        // Spotlight can skip a folder or be off, so apps in home folders are looked up directly.
        let homeFolders = (try? FileManager.default.contentsOfDirectory(atPath: home)) ?? []
        let fish = "\(home)/.config/fish"
        var appRoots: [(path: String, depth: Int)] = [
            ("\(root)/Applications", 4), ("\(home)/Applications", 4), ("\(root)/Users/Shared", 4),
            ("\(root)/System/Applications", 2), ("\(root)/System/Library/CoreServices", 2),
            ("\(home)/Library/Application Support/Steam/steamapps/common", 2),
            ("\(home)/Library/Application Support/itch/apps", 2),
            ("\(home)/Library/Application Support/JetBrains/Toolbox/apps", 5)
        ]
        appRoots += packagePrefixes.map { ("\($0)/Caskroom", 3) }
        appRoots += disks.flatMap { [($0, 1), ("\($0)/Applications", 3)] }
        appRoots += homeFolders.filter { $0 != "Library" && !$0.hasPrefix(".") }.map { ("\(home)/\($0)", knownApps.isEmpty ? 2 : 1) }
        return Self(
            appRoots: appRoots,
            knownApps: knownApps,
            pluginRoots: ["\(root)/Library", "\(home)/Library"].flatMap { root in pluginFolders.map { "\(root)/\($0)" } },
            packageRoots: packagePrefixes.flatMap { ["\($0)/Caskroom", "\($0)/Cellar", "\($0)/lib/node_modules"] }
                + ["\(root)/opt/local/var/macports/software"],
            gameRoots: ["\(home)/Library/Application Support/Steam/steamapps/common"] + disks.map { "\($0)/SteamLibrary/steamapps/common" },
            toolRoots: toolRoots(root: root, home: home, packagePrefixes: packagePrefixes),
            systemRoots: [
                "/System/Library/Frameworks", "/System/Library/PrivateFrameworks", "/System/Library/CoreServices",
                "/System/Library/LaunchAgents", "/System/Library/LaunchDaemons", "/System/Library/ExtensionKit/Extensions",
                "/System/Library/PreferencePanes", "/System/iOSSupport/System/Library/Frameworks",
                "/System/iOSSupport/System/Library/PrivateFrameworks", "/System/Applications", "/System/Applications/Utilities",
                "/usr/libexec", "/usr/bin", "/usr/sbin", "/bin", "/sbin"
            ].map { root + $0 },
            jobRoots: ["\(root)/Library/LaunchAgents", "\(root)/Library/LaunchDaemons", "\(home)/Library/LaunchAgents"],
            shellProfiles: [
                ".zshrc", ".zprofile", ".zshenv", ".zlogin", ".bashrc", ".bash_profile", ".bash_login", ".profile", ".aliases",
                ".config/zsh/.zshrc", ".config/zsh/.zprofile", ".config/fish/config.fish", ".config/fish/fish_variables"
            ].map { "\(home)/\($0)" }
                + ((try? FileManager.default.contentsOfDirectory(atPath: "\(fish)/conf.d")) ?? []).map { "\(fish)/conf.d/\($0)" },
            schedule: schedule,
            home: home
        )
    }

    /// The app is started by Finder and does not see the shell's PATH, so the usual places are listed here.
    private static func toolRoots(root: String, home: String, packagePrefixes: [String]) -> [String] {
        var roots = packagePrefixes.flatMap { ["\($0)/bin", "\($0)/sbin"] }
        roots += [
            ".local/bin", "bin", "go/bin", ".cargo/bin", ".bun/bin", ".deno/bin", ".npm-global/bin", ".yarn/bin", ".volta/bin",
            ".asdf/shims", ".pyenv/shims", ".rbenv/shims", ".local/share/mise/shims", ".dotnet/tools", ".nix-profile/bin",
            ".composer/vendor/bin"
        ].map { "\(home)/\($0)" }
        roots += [
            "/usr/local/go/bin", "/nix/var/nix/profiles/default/bin", "/run/current-system/sw/bin",
            "/etc/profiles/per-user/\((home as NSString).lastPathComponent)/bin"
        ].map { root + $0 }
        for version in (try? FileManager.default.contentsOfDirectory(atPath: "\(home)/.nvm/versions/node")) ?? [] {
            roots.append("\(home)/.nvm/versions/node/\(version)/bin")
        }
        let extraPaths = (try? FileManager.default.contentsOfDirectory(atPath: "\(root)/etc/paths.d")) ?? []
        for file in ["\(root)/etc/paths"] + extraPaths.map({ "\(root)/etc/paths.d/\($0)" }) {
            let lines = (try? String(contentsOfFile: file, encoding: .utf8))?.split(whereSeparator: \.isNewline) ?? []
            roots += lines.map(String.init).filter { $0.hasPrefix("/") && !InstalledSoftwareIndex.isPartOfSystem($0) }.map { root + $0 }
        }
        return Array(Set(roots))
    }

    private static func isLocalDisk(_ path: String) -> Bool {
        var fs = statfs()
        return statfs(path, &fs) == 0 && fs.f_flags & UInt32(MNT_LOCAL) != 0 && fs.f_flags & UInt32(MNT_ROOTFS) == 0
    }

    /// Every app that Spotlight knows, empty when it is turned off.
    static func spotlightApps() -> [String] {
        guard let query = MDQueryCreate(kCFAllocatorDefault, "kMDItemContentType == 'com.apple.application-bundle'" as CFString, nil, nil),
              MDQueryExecute(query, CFOptionFlags(kMDQuerySynchronous.rawValue)) else { return [] }
        return (0..<MDQueryGetResultCount(query)).compactMap { index in
            guard let raw = MDQueryGetResultAtIndex(query, index) else { return nil }
            let item = Unmanaged<MDItem>.fromOpaque(raw).takeUnretainedValue()
            return MDItemCopyAttribute(item, kMDItemPath) as? String
        }
    }
}

/// Reads one file from the root of an Electron `app.asar` without unpacking it.
enum ElectronArchive {
    static func file(_ name: String, in archive: String) -> Data? {
        guard let handle = FileHandle(forReadingAtPath: archive) else { return nil }
        defer { try? handle.close() }
        // Four little-endian sizes, then a JSON index, then the files one after another.
        guard let head = try? handle.read(upToCount: 16), head.count == 16 else { return nil }
        let sizes = stride(from: 0, to: 16, by: 4).map { at in (0..<4).reduce(0) { $0 | Int(head[head.startIndex + at + $1]) << ($1 * 8) } }
        guard sizes[0] == 4, sizes[3] > 0, sizes[3] <= 64_000_000,
              let index = try? handle.read(upToCount: sizes[3]), index.count == sizes[3],
              let entry = rootEntry(name, in: index),
              let size = entry["size"] as? Int, size > 0, size <= 1_000_000,
              let offset = (entry["offset"] as? String).flatMap(UInt64.init),
              (try? handle.seek(toOffset: UInt64(8 + sizes[1]) + offset)) != nil else { return nil }
        return try? handle.read(upToCount: size)
    }

    /// Finds `"<name>":{...}` directly under the root "files" object. The index of a large app takes many megabytes,
    /// so it is scanned once instead of being decoded.
    private static func rootEntry(_ name: String, in index: Data) -> [String: Any]? {
        let wanted = Array(name.utf8)
        return index.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> [String: Any]? in
            var depth = 0, i = 0, start = 0
            var lastString = 0..<0
            while i < bytes.count {
                switch bytes[i] {
                case UInt8(ascii: "\""):
                    start = i + 1
                    i += 1
                    while i < bytes.count, bytes[i] != UInt8(ascii: "\"") { i += bytes[i] == UInt8(ascii: "\\") ? 2 : 1 }
                    guard i < bytes.count else { return nil }
                    lastString = start..<i
                case UInt8(ascii: "{"):
                    depth += 1
                    if depth == 3, bytes[lastString].elementsEqual(wanted) {
                        // The entry can hold a nested "integrity" object.
                        var open = 0
                        let end = bytes[i...].firstIndex { byte in
                            open += byte == UInt8(ascii: "{") ? 1 : byte == UInt8(ascii: "}") ? -1 : 0
                            return open == 0
                        }
                        return end.flatMap { try? JSONSerialization.jsonObject(with: Data(bytes[i...$0])) } as? [String: Any]
                    }
                case UInt8(ascii: "}"):
                    depth -= 1
                default:
                    break
                }
                i += 1
            }
            return nil
        }
    }
}
