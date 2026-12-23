import Foundation

/// A made-up Mac in a temporary folder.
///
/// The date when an inode changed cannot be set, so files are not made older. Instead `now` is 400 days ahead: a file is
/// 400 days old unless `daysAgo` says otherwise.
final class FixtureMac {
    let root: String
    let home: String
    let now = Date().addingTimeInterval(400 * 86_400)
    var schedule = ""
    var spotlight = true
    /// A folder that is excluded in the settings of Spotlight.
    var hiddenFromSpotlight = "none"
    private let files = FileManager.default

    init() {
        let folder = files.temporaryDirectory.appendingPathComponent("mirix-fixture-\(UUID().uuidString)")
        try! files.createDirectory(at: folder, withIntermediateDirectories: true)
        root = String(cString: realpath(folder.path, nil))
        home = "\(root)/Users/anna"
        try! files.createDirectory(atPath: "\(home)/Library/Application Support", withIntermediateDirectories: true)
    }

    /// Only a home folder, for checks that run the whole service.
    init(home: String) {
        root = home
        self.home = home
        try! files.createDirectory(atPath: "\(home)/Library/Application Support", withIntermediateDirectories: true)
    }

    deinit { try? files.removeItem(atPath: root) }

    /// `~` is the home folder, other paths start at the root of the made-up Mac.
    func path(_ path: String) -> String {
        path.hasPrefix("~") ? home + path.dropFirst() : root + path
    }

    func file(_ path: String, _ content: Data = Data("x".utf8), daysAgo: Double = 400) {
        let full = self.path(path)
        try! files.createDirectory(atPath: (full as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try! content.write(to: URL(fileURLWithPath: full))
        change(path, daysAgo: daysAgo)
    }

    /// Sets when a file or a folder was last changed.
    func change(_ path: String, daysAgo: Double) {
        try! files.setAttributes([.modificationDate: now.addingTimeInterval(-daysAgo * 86_400)], ofItemAtPath: self.path(path))
    }

    func file(_ path: String, text: String, daysAgo: Double = 400) {
        file(path, Data(text.utf8), daysAgo: daysAgo)
    }

    func program(_ path: String, _ content: Data = Data("x".utf8)) {
        file(path, content)
        chmod(self.path(path), 0o755)
    }

    func link(_ path: String, to target: String) {
        let full = self.path(path)
        try! files.createDirectory(atPath: (full as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try! files.createSymbolicLink(atPath: full, withDestinationPath: self.path(target))
    }

    /// Data of an app: one file inside its folder in Application Support.
    func data(_ folder: String, daysAgo: Double = 400) {
        file("~/Library/Application Support/\(folder)/data.db", daysAgo: daysAgo)
    }

    /// Data of an app built on Chromium or Electron.
    func webData(_ folder: String, daysAgo: Double = 400) {
        for name in ["Local Storage/leveldb/LOG", "GPUCache/index", "Cookies"] {
            file("~/Library/Application Support/\(folder)/\(name)", daysAgo: daysAgo)
        }
    }

    /// A browser built on Chromium, `files` is the number of files in its cache.
    func browser(_ folder: String, files: Int = 1) {
        for name in ["Local State", "Default/Preferences", "Default/GPUCache/index"] {
            file("~/Library/Application Support/\(folder)/\(name)", daysAgo: 0)
        }
        for number in 0..<files {
            file("~/Library/Caches/\(folder)/Default/Cache/Cache_Data/f_\(number)", Data(count: 400_000 / files), daysAgo: 0)
        }
    }

    /// An archive with empty files in this order.
    func zip(_ path: String, _ names: [String]) {
        func bytes(_ value: Int, _ count: Int) -> Data { Data((0..<count).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) }) }
        var body = Data(), list = Data()
        for name in names {
            let start = body.count, length = bytes(name.utf8.count, 2)
            body += bytes(0x0403_4B50, 4) + Data(count: 22) + length + Data(count: 2) + Data(name.utf8)
            list += bytes(0x0201_4B50, 4) + Data(count: 24) + length + Data(count: 12) + bytes(start, 4) + Data(name.utf8)
        }
        let count = bytes(names.count, 2)
        file(path, body + list + bytes(0x0605_4B50, 4) + Data(count: 4) + count + count + bytes(list.count, 4) + bytes(body.count, 4) + Data(count: 2))
    }

    /// Breaks the last record in the list of an archive.
    func damageList(_ path: String) {
        var data = try! Data(contentsOf: URL(fileURLWithPath: self.path(path)))
        data[data.range(of: Data([0x50, 0x4B, 0x01, 0x02]), options: .backwards)!.lowerBound] = 0
        file(path, data)
    }

    func bundle(_ path: String, id: String?, info: [String: Any] = [:], resources: [String: Data] = [:]) {
        var info = info
        info["CFBundleIdentifier"] = id
        file("\(path)/Contents/Info.plist", try! PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0))
        for (name, content) in resources {
            file("\(path)/Contents/Resources/\(name)", content)
        }
    }

    func job(_ path: String, _ job: [String: Any]) {
        file(path, try! PropertyListSerialization.data(fromPropertyList: job, format: .xml, options: 0))
    }

    /// The archive that Electron apps are packed into.
    static func asar(_ packed: [String: String]) -> Data {
        var body = Data(), entries: [String: Any] = [:]
        for (name, text) in packed.sorted(by: { $0.key < $1.key }) {
            entries[name] = ["size": text.utf8.count, "offset": String(body.count), "integrity": ["blocks": ["0"]]] as [String: Any]
            body += Data(text.utf8)
        }
        let index = try! JSONSerialization.data(withJSONObject: ["files": entries])
        let padding = (4 - index.count % 4) % 4
        let sizes = [4, 8 + index.count + padding, 4 + index.count + padding, index.count]
        let head = sizes.reduce(into: Data()) { data, size in withUnsafeBytes(of: UInt32(size).littleEndian) { data += Data($0) } }
        return head + index + Data(count: padding) + body
    }

    // MARK: - Scanners

    var index: InstalledSoftwareIndex {
        // Spotlight does not look inside apps and does not return links.
        var known: [String] = []
        let all = files.enumerator(atPath: root)
        while let path = all?.nextObject() as? String {
            guard path.hasSuffix(".app"), all?.fileAttributes?[.type] as? FileAttributeType == .typeDirectory,
                  !"\(root)/\(path)".hasPrefix(self.path(hiddenFromSpotlight)) else { continue }
            known.append("\(root)/\(path)")
            all?.skipDescendants()
        }
        return InstalledSoftwareIndex(layout: .mac(root: root, home: home, knownApps: spotlight ? known : [], schedule: schedule))
    }

    func leftovers(inUse: [String] = [], traces: [String] = [], staleDays: Int = 30) -> LeftoverScanner {
        LeftoverScanner(
            index: index, foldersInUse: FoldersInUse(paths: Set(inUse.map(path))), removedIdentifiers: Set(traces),
            staleDays: staleDays, now: now
        )
    }

    /// Names of folders in Application Support that are offered, with the reason.
    func offered(inUse: [String] = [], traces: [String] = []) -> [String: LeftoverScanner.Reason] {
        let found = leftovers(inUse: inUse, traces: traces).supportFolders(in: path("~/Library/Application Support"))
        return Dictionary(uniqueKeysWithValues: found.map { ($0.name, $0.reason) })
    }

    /// Build folders that are offered, relative to home.
    func builds(inUse: [String] = [], staleDays: Int = 30, maxFolders: Int = 200_000) -> [String] {
        StaleProjectScanner(index: index, foldersInUse: FoldersInUse(paths: Set(inUse.map(path))), staleDays: staleDays, now: now, maxFolders: maxFolders)
            .buildFolders(in: home).map { $0.path.dropFirst(home.count + 1) + ($0.isInUse ? " in use" : "") }.sorted()
    }
}
