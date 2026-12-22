import Darwin
import Foundation

/// Finds data that apps left behind after they were removed, whatever the folder is called.
struct LeftoverScanner: Sendable {
    struct Leftover: Sendable {
        let name: String
        let path: String
        let reason: Reason
        let lastChange: Date
    }

    enum Reason: String, Sendable {
        case notInstalled = "app not installed"
        case oldVersion = "older version"
        case unknownOwner = "owner unknown"
    }

    let index: InstalledSoftwareIndex
    let foldersInUse: FoldersInUse
    let staleDays: Int
    let now: Date
    /// Vendors of removed apps, `com.example`.
    private let removedVendors: Set<String>
    /// Meaningful parts of their identifiers, the product is last. Only of those that nothing installed may know.
    private let removedNames: [[String]]

    /// `removedIdentifiers` are those that apps left in preferences, caches and containers and that nothing installed uses
    /// anymore.
    init(index: InstalledSoftwareIndex, foldersInUse: FoldersInUse, removedIdentifiers: Set<String>, staleDays: Int, now: Date) {
        self.index = index
        self.foldersInUse = foldersInUse
        self.staleDays = staleDays
        self.now = now
        removedVendors = Set(removedIdentifiers.compactMap(InstalledSoftwareIndex.vendor))
        removedNames = removedIdentifiers.filter { !index.mayOwn(identifier: $0) }.map(InstalledSoftwareIndex.identifierParts).filter { !$0.isEmpty }
    }

    /// Without any trace of the app the folder has to be quiet for much longer.
    private var unknownOwnerDays: Int { max(staleDays, 90) }

    // MARK: - Folders named after an app

    /// Plain-named folders such as `~/Library/Application Support/Postman`. Folders named after a bundle identifier are
    /// checked by that identifier elsewhere.
    ///
    /// A folder shared by all users may belong to an app of another user or to a driver, so `isShared` asks for a trace of
    /// the removed app and for no programs inside.
    func supportFolders(in root: String, isShared: Bool = false) -> [Leftover] {
        Self.folders(in: root).concurrentMap { name -> Leftover? in
            let path = "\(root)/\(name)"
            guard !Self.isIdentifier(name), !index.isSystem(folder: name), !index.owns(identifier: name) else { return nil }
            let isRemovedApp = hasTraceOfRemovedApp(folder: name)
            guard !index.owns(folder: name), !isShared || (isRemovedApp && !holdsPrograms(path)), !holdsInstalledApp(path) else { return nil }

            let isApp = isRemovedApp || looksLikeWebAppProfile(path)
            guard let change = quietSince(path, days: isApp ? staleDays : unknownOwnerDays) else { return nil }
            return Leftover(name: name, path: path, reason: isApp ? .notInstalled : .unknownOwner, lastChange: change)
        }.compactMap { $0 }
    }

    // MARK: - Data named after an identifier

    /// Nothing installed uses this identifier. While another app of the vendor is here, it can be a former name of that app
    /// or one of its helpers, so the owner is not certain and the data has to be quiet for longer.
    func leftover(_ name: String, at path: String, identifier: String, unsureDays: Int? = nil) -> Leftover? {
        let isCertain = !index.mayOwn(identifier: identifier)
        guard !holdsInstalledApp(path),
              let change = quietSince(path, days: isCertain ? staleDays : unsureDays ?? unknownOwnerDays) else { return nil }
        return Leftover(name: name, path: path, reason: isCertain ? .notInstalled : .unknownOwner, lastChange: change)
    }

    /// `com.example.App`, but not `Example 1.2.3`.
    private static func isIdentifier(_ name: String) -> Bool {
        name.range(of: #"^[A-Za-z]{2,}(\.[0-9A-Za-z_-]+){2,}$"#, options: .regularExpression) != nil
    }

    /// An app that is gone often leaves its identifier in preferences: `company.thebrowser.dia` explains the folder `Dia`.
    /// An installed app can leave its old identifier too, so a trace never outvotes `owns(folder:)`.
    private func hasTraceOfRemovedApp(folder: String) -> Bool {
        let key = InstalledSoftwareIndex.key(folder)
        guard key.count >= 3 else { return false }
        return removedNames.contains { parts in
            key == parts.last || key == parts.suffix(2).joined() || (key.count >= 5 && parts.contains { $0.hasPrefix(key) })
        }
    }

    /// Every app built on Chromium or Electron creates the same folders in its profile.
    private func looksLikeWebAppProfile(_ path: String) -> Bool {
        let marks: Set<String> = [
            "Local Storage", "Session Storage", "IndexedDB", "GPUCache", "Code Cache", "Cookies", "Local State", "blob_storage",
            "Crashpad", "Network", "Partitions", "Service Worker", "WebStorage", "DawnCache", "DawnGraphiteCache", "DawnWebGPUCache"
        ]
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []
        return entries.filter(marks.contains).count >= 3
    }

    /// A vendor, a game engine or a crash reporter with a folder per app: `Epic/Fortnite`, `Godot/app_userdata/Brotato`,
    /// `com.crashlytics/com.example.App`.
    private func holdsInstalledApp(_ path: String) -> Bool {
        let isInstalled = { (name: String) in index.isApp(name) || (Self.isIdentifier(name) && index.owns(identifier: name)) }
        let folders = Self.folders(in: path)
        return folders.contains(where: isInstalled) || folders.contains { Self.folders(in: "\(path)/\($0)").contains(where: isInstalled) }
    }

    private func holdsPrograms(_ path: String) -> Bool {
        let kinds: Set<String> = ["app", "prefpane", "bundle", "plugin", "component", "kext", "framework", "systemextension", "driver", "dext"]
        var level = [path]
        for _ in 0..<3 {
            var next: [String] = []
            for folder in level {
                for entry in Self.folders(in: folder) {
                    if kinds.contains((entry as NSString).pathExtension.lowercased()) { return true }
                    next.append("\(folder)/\(entry)")
                }
            }
            level = next
        }
        return false
    }

    // MARK: - Versions of IDEs

    /// JetBrains IDEs and Android Studio keep a folder per version, such as `WebStorm2024.3`, and leave the old ones behind.
    func oldIDEFolders(in root: String) -> [Leftover] {
        Self.folders(in: root).compactMap { name in
            guard Self.isVersionedIDEFolder(name) else { return nil }
            let product = String(name.prefix(while: \.isLetter))
            let versions = index.ideDataFolders.filter { $0.prefix(while: \.isLetter) == product.lowercased() }
            // A new version takes the settings over when it is first opened, until then the old folder is the only copy.
            let isMoved = Self.folders(in: root).contains { versions.contains($0.lowercased()) }
            // The IDE is here but its version could not be read, so any of the folders may be the current one.
            guard !versions.contains(name.lowercased()), versions.isEmpty ? !index.owns(folder: product) : isMoved,
                  let change = quietSince("\(root)/\(name)", days: staleDays) else { return nil }
            return Leftover(name: name, path: "\(root)/\(name)", reason: versions.isEmpty ? .notInstalled : .oldVersion, lastChange: change)
        }
    }

    static func isVersionedIDEFolder(_ name: String) -> Bool {
        name.range(of: #"^[A-Za-z]+20\d\d\.\d{1,2}$"#, options: .regularExpression) != nil
    }

    // MARK: - Data shared by apps or users

    /// Folders and helper tools in `/Library` that are named after an identifier. They need the same proof as other folders
    /// there: a trace of the removed app and no programs inside.
    func isLeftForAllUsers(identifier: String, at path: String) -> Bool {
        isOfRemovedVendor(identifier) && !holdsPrograms(path)
    }

    /// `~/Library/Group Containers` holds data shared by several apps of a vendor. Its name alone proves little, so a
    /// trace of a removed app of the same vendor is required.
    func groupContainers(in root: String) -> [Leftover] {
        Self.folders(in: root).compactMap { name in
            let id = Self.groupBase(name)
            guard !name.lowercased().contains("com.apple."), !index.owns(identifier: id), isOfRemovedVendor(id),
                  let change = quietSince("\(root)/\(name)", days: staleDays) else { return nil }
            return Leftover(name: id, path: "\(root)/\(name)", reason: .notInstalled, lastChange: change)
        }
    }

    /// Something of this vendor was here and nothing is left of it.
    private func isOfRemovedVendor(_ identifier: String) -> Bool {
        guard let vendor = InstalledSoftwareIndex.vendor(of: identifier), removedVendors.contains(vendor) else { return false }
        return !index.vendors.contains(vendor)
    }

    /// `8DKG4XB37M.group.com.example.App` and `group.com.example.App` give `com.example.App`.
    private static func groupBase(_ name: String) -> String {
        name.replacingOccurrences(of: #"^[A-Z0-9]{10}\."#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"^groups?\."#, with: "", options: [.regularExpression, .caseInsensitive])
    }

    // MARK: - Age and content

    /// The date of the last activity inside, or nil when the data must not be offered: something uses it, the activity was
    /// within `days` (`staleDays` by default), or it cannot be restored.
    func quietSince(_ path: String, days: Int? = nil) -> Date? {
        let limit = now.addingTimeInterval(-TimeInterval(days ?? staleDays) * 86_400)
        guard !isUsed(path), let last = Self.lastActivity(in: path, home: index.home, stopAfter: limit), last <= limit,
              !Self.isIrreplaceable(path) else { return nil }
        return last
    }

    /// The newest change or the last launch of an app inside. The search and the check right before the cleanup ask the same
    /// question. Returns nil when the folder cannot be read completely.
    static func lastActivity(in path: String, home: String, stopAfter limit: Date, maxEntries: Int = 300_000) -> Date? {
        guard let change = DataAge.newestChange(atPath: path, stopAfter: limit, maxEntries: maxEntries) else { return nil }
        guard change <= limit, let launch = InstalledSoftwareIndex.lastLaunch(anywhereIn: path, home: home) else { return change }
        return max(change, launch)
    }

    /// A job, a shell, a command or a running program needs this data, whatever its age.
    func isUsed(_ path: String) -> Bool {
        index.isReferenced(path) || foldersInUse.contains(path)
    }

    /// Profiles of browsers. They are offered, but the person has to know what is inside.
    static func mayHoldPasswords(_ path: String) -> Bool {
        guard let files = FileManager.default.enumerator(atPath: path) else { return false }
        while let file = files.nextObject() as? String {
            if passwordFiles.contains((file as NSString).lastPathComponent.lowercased()) { return true }
        }
        return false
    }

    /// Wallets, key stores, password databases and source code outlive their app and cannot be restored, so they are never
    /// offered, even when the app is gone for years.
    static func isIrreplaceable(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent
        let folder = InstalledSoftwareIndex.key(name)
        if isIrreplaceable(file: name) || holdsPrivateKey(path) || secretFolders.contains(where: folder.contains) { return true }
        guard let files = FileManager.default.enumerator(atPath: path) else { return true }
        while let file = files.nextObject() as? String {
            if isIrreplaceable(file: (file as NSString).lastPathComponent) || holdsPrivateKey("\(path)/\(file)") { return true }
        }
        return false
    }

    /// A private key can be in a text file with any name: `client.ovpn`, `wg0.conf`, `server.pem`, `age/keys.txt`. Manuals
    /// mention keys too, but no key follows there.
    private static func holdsPrivateKey(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent.lowercased()
        var info = stat()
        guard name.contains("key") || ["pem", "ovpn", "conf", "asc"].contains((name as NSString).pathExtension),
              lstat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, let file = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? file.close() }
        let text = String(decoding: (try? file.read(upToCount: 16_384)) ?? Data(), as: UTF8.self)
        let key = #"PRIVATE KEY( BLOCK)?-----(\\n|\s)+[A-Za-z0-9+/]{4}|(^|\n)PrivateKey *= *[A-Za-z0-9+/]{4}|AGE-SECRET-KEY-(PQ-)?1"#
        return text.range(of: key, options: .regularExpression) != nil
    }

    private static func isIrreplaceable(file: String) -> Bool {
        let name = file.lowercased()
        return name.hasSuffix(".git") || secretFiles.contains(name) || secretExtensions.contains((name as NSString).pathExtension)
            || name.hasPrefix("utc--20") || name.contains("mnemonic") || name.contains("wallet") || walletExtensions.contains(name)
    }

    private static let secretFolders = [
        "wallet", "coin", "ethereum", "monero", "zcash", "electrum", "exodus", "ledger", "trezor", "daedalus", "wasabi", "sparrow",
        "specter", "atomic", "jaxx", "guarda", "mycrypto", "rabby", "onekey", "metamask", "tonkeeper",
        "lastpass", "dashlane", "enpass", "nordpass", "keepass", "keeper", "keeweb", "macpass", "buttercup", "passbolt", "padloc",
        "safeincloud", "msecure", "roboform", "strongbox", "protonpass", "1password", "bitwarden", "elpass", "authpass", "codebook",
        "password", "secret", "vault", "pwsafe", "sops", "authy", "authenticator", "enteauth", "2fas", "raivo"
    ]
    private static let secretFiles: Set<String> = ["seed.seco", "keystore", "id_rsa", "id_ed25519", "id_ecdsa", "secring.gpg"]
    private static let secretExtensions: Set<String> = [
        "kdbx", "kdb", "psafe3", "keychain", "keychain-db", "keystore", "jks", "p8", "p12", "pfx", "ppk", "agekey"
    ]
    /// Chromium keeps the data of an extension in a folder named after its identifier. MetaMask in two stores, Phantom,
    /// Coinbase, Trust, Ronin, OKX, Rabby, Keplr, Solflare, TronLink, Yoroi, Tonkeeper.
    private static let walletExtensions: Set<String> = [
        "nkbihfbeogaeaoehlefnkodbefgpgknn", "ejbalbakoplchlghecdalmeeeajnimhm", "bfnaelmomeimhlpmgjnjophhpkkoljpa",
        "hnfanknocfeofbddgcijnmhnfnkdnaad", "egjidjbpglichdcondbcbdnbeeppgdph", "fnjhmkhhmkbjkkabndcnnogagogbneec",
        "mcohilncbfahbmgdjkbpemcciiolgcge", "acmacodkjbdgmoleebolmdjonilkdbch", "dmkamcknogkgcdfhhbddcghachkejeap",
        "bhhhlbepdkbapadjdnnojkbgioiodbic", "ibnejdfjmmkpcnlpebklmnkoeoihofec", "ffnbelfdoeiohenkjibnmadjiehjhajb",
        "omaabbefbmiijedngplfjmnooppbclkk"
    ]
    /// Saved logins of Chromium and Firefox.
    private static let passwordFiles: Set<String> = ["login data", "login data for account", "logins.json", "key3.db", "key4.db"]

    private static func folders(in root: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: root)) ?? []).filter { name in
            var st = stat()
            return !name.hasPrefix(".") && lstat("\(root)/\(name)", &st) == 0 && (st.st_mode & S_IFMT) == S_IFDIR
        }
    }
}

/// Folders that running programs work with: they were started from there, have it as the working folder or in their
/// arguments, or keep a file open in it.
struct FoldersInUse: Sendable {
    private var folders = Set<String>()

    init(paths: some Sequence<String>) {
        for path in paths {
            var path = path.lowercased()
            // Every folder around a used file is in use too.
            while folders.insert(path).inserted, let slash = path.lastIndex(of: "/"), slash != path.startIndex {
                path = String(path[..<slash])
            }
        }
    }

    func contains(_ folder: String) -> Bool {
        folders.contains(folder.lowercased())
    }

    /// `containers` are answers of Docker to `GET /containers/json`. A container opens files inside its virtual machine, so
    /// they are not among the open files of programs.
    static func current(containers: [String] = []) -> FoldersInUse {
        let mounts = containers.flatMap { (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [[String: Any]] ?? [] }
            .flatMap { $0["Mounts"] as? [[String: Any]] ?? [] }.compactMap { $0["Source"] as? String }
            .map { $0.hasPrefix("/host_mnt/") ? String($0.dropFirst("/host_mnt".count)) : $0 }
        var pids = [pid_t](repeating: 0, count: 8192)
        let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        return FoldersInUse(paths: mounts + pids.prefix(Int(max(0, count))).filter { $0 > 0 }.flatMap { pid -> [String] in
            var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
            let program = proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 ? String(cString: buffer) : ""
            // Spotlight opens files only to index them.
            guard !program.contains("/Metadata.framework/") else { return [] }
            var info = proc_vnodepathinfo()
            let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
            let hasFolder = proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size
            return [program] + (hasFolder ? [path(info.pvi_cdir.vip_path)] : []) + arguments(of: pid) + openFiles(of: pid)
        })
    }

    /// Paths in the command line, for scripts that an interpreter runs from another folder.
    private static func arguments(of pid: pid_t) -> [String] {
        var name = [CTL_KERN, KERN_PROCARGS2, pid], size = 0
        guard sysctl(&name, 3, nil, &size, nil, 0) == 0, size > 4 else { return [] }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&name, 3, &buffer, &size, nil, 0) == 0, size > 4 else { return [] }
        // The number of arguments, the path of the program, the arguments. The environment after them is left alone.
        let count = buffer.withUnsafeBytes { Int($0.loadUnaligned(as: Int32.self)) }
        return buffer[4..<size].split(separator: 0).prefix(max(0, count) + 1).compactMap { bytes in
            let word = String(decoding: bytes, as: UTF8.self)
            if word.hasPrefix("/") { return word }
            return word.range(of: "=/").map { String(word[word.index(before: $0.upperBound)...]) }
        }
    }

    /// A virtual machine keeps thousands of files open after it has seen a shared folder once. That says nothing about
    /// their use, so such programs are left out.
    private static func openFiles(of pid: pid_t) -> [String] {
        let size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        let entry = MemoryLayout<proc_fdinfo>.stride
        guard size > 0, Int(size) / entry < 5_000 else { return [] }
        var files = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(size) / entry)
        let filled = Int(max(0, proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &files, size))) / entry
        return files.prefix(filled).filter { $0.proc_fdtype == UInt32(PROX_FDTYPE_VNODE) }.compactMap { file in
            var info = vnode_fdinfowithpath()
            let size = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
            return proc_pidfdinfo(pid, file.proc_fd, PROC_PIDFDVNODEPATHINFO, &info, size) == size ? path(info.pvip.vip_path) : nil
        }
    }

    /// The system returns a path as a fixed array of characters.
    private static func path<Characters>(_ characters: Characters) -> String {
        withUnsafeBytes(of: characters) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
    }
}

/// The newest change inside a folder. One fresh file is enough to call the folder used, so every file counts.
enum DataAge {
    /// Dates of folders are ignored: clearing a cache inside updates them, although nobody used the app. For files both
    /// the content and the inode count, so data copied here yesterday with its old dates is not old.
    ///
    /// Returns nil when the folder cannot be read completely or a part of it is only in the cloud, callers must treat it as
    /// being in use. With `stopAfter` the walk ends at the first change newer than that date.
    static func newestChange(
        atPath path: String, stopAfter limit: Date = .distantFuture, countsFolders: Bool = false, maxEntries: Int = 300_000
    ) -> Date? {
        guard let root = strdup(path) else { return nil }
        defer { free(root) }
        var arguments: [UnsafeMutablePointer<CChar>?] = [root, nil]
        guard let tree = fts_open(&arguments, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else { return nil }
        defer { fts_close(tree) }

        let stopAt = limit.timeIntervalSince1970
        var newest: TimeInterval = 0
        var emptyFolderDate: TimeInterval = 0
        var seen = 0
        while let entry = fts_read(tree) {
            seen += 1
            guard seen <= maxEntries, let info = entry.pointee.fts_statp?.pointee,
                  info.st_flags & UInt32(SF_DATALESS) == 0 else { return nil }
            let modified = TimeInterval(info.st_mtimespec.tv_sec)
            let kind = Int32(entry.pointee.fts_info)
            switch kind {
            case FTS_DNR, FTS_ERR, FTS_NS:
                return nil
            case FTS_D where !countsFolders:
                emptyFolderDate = max(emptyFolderDate, modified)
            case FTS_D, FTS_F, FTS_DEFAULT:
                if kind != FTS_D, entry.name == ".DS_Store" { continue }
                newest = max(newest, modified, TimeInterval(info.st_ctimespec.tv_sec))
                if newest > stopAt { return Date(timeIntervalSince1970: newest) }
            default:
                continue
            }
        }
        let result = newest > 0 ? newest : emptyFolderDate
        return result > 0 ? Date(timeIntervalSince1970: result) : nil
    }

    static func days(since date: Date, now: Date) -> Int {
        max(0, Int(now.timeIntervalSince(date) / 86_400))
    }
}

extension Array {
    /// Works on several elements at once and keeps their order.
    func concurrentMap<Result>(_ transform: (Element) -> Result) -> [Result] {
        [Result](unsafeUninitializedCapacity: count) { buffer, initialized in
            DispatchQueue.concurrentPerform(iterations: count) { index in
                (buffer.baseAddress! + index).initialize(to: transform(self[index]))
            }
            initialized = count
        }
    }
}

extension UnsafeMutablePointer where Pointee == FTSENT {
    var name: String {
        withUnsafePointer(to: &pointee.fts_name) { String(cString: UnsafeRawPointer($0).assumingMemoryBound(to: CChar.self)) }
    }
}
