import Darwin
import Foundation

/// Finds folders that a project rebuilds by itself, such as `node_modules`, `target` or `.venv`, in projects nobody
/// touched for a while or in all of them. A folder counts only next to the file it is rebuilt from or with a tag of the
/// program that made it.
struct StaleProjectScanner: Sendable {
    struct BuildFolder: Sendable {
        let path: String
        /// The repository around it, or the project itself when there is none. A build away from its project is on its own.
        let repository: String
        /// The last change of the project, or of the build itself when any age counts.
        let lastActivity: Date
        /// A program works with it. Only any age lists such a build.
        var isInUse = false
    }

    let index: InstalledSoftwareIndex
    let foldersInUse: FoldersInUse
    /// Zero is any age: a project may be in work, only its build matters.
    let staleDays: Int
    let now: Date
    /// The search does not go deeper after that many folders.
    var maxFolders = 200_000

    private struct Rule {
        let folder: String
        /// Any of these next to the folder proves that it can be rebuilt. `*.x` matches by extension.
        let sources: [String]
        /// An entry that has to be inside, for folders with a common name.
        var inside: String?
    }

    private static let gradle = ["build.gradle", "build.gradle.kts", "settings.gradle", "settings.gradle.kts"]
    private static let python = ["pyproject.toml", "requirements.txt", "setup.py", "setup.cfg", "Pipfile", "environment.yml"]
    private static let rules: [Rule] = [
        // JavaScript
        Rule(folder: "node_modules", sources: ["package.json"]),
        Rule(folder: ".next", sources: ["package.json"]),
        Rule(folder: ".nuxt", sources: ["package.json"]),
        Rule(folder: ".svelte-kit", sources: ["package.json"]),
        Rule(folder: ".angular", sources: ["package.json"]),
        Rule(folder: ".turbo", sources: ["package.json"]),
        Rule(folder: ".parcel-cache", sources: ["package.json"]),
        Rule(folder: ".nx", sources: ["nx.json"]),
        Rule(folder: "bower_components", sources: ["bower.json"]),
        Rule(folder: "elm-stuff", sources: ["elm.json"]),
        // Rust, Java, Kotlin, Scala, Clojure
        Rule(folder: "target", sources: ["Cargo.toml", "pom.xml", "build.sbt", "project.clj"]),
        Rule(folder: "build", sources: gradle),
        Rule(folder: ".gradle", sources: gradle),
        Rule(folder: ".cxx", sources: gradle),
        // Python
        Rule(folder: ".venv", sources: python, inside: "pyvenv.cfg"),
        Rule(folder: "venv", sources: python, inside: "pyvenv.cfg"),
        Rule(folder: "env", sources: python, inside: "pyvenv.cfg"),
        Rule(folder: ".tox", sources: python + ["tox.ini"]),
        // Apple platforms and Flutter
        Rule(folder: ".build", sources: ["Package.swift"]),
        Rule(folder: "DerivedData", sources: ["*.xcodeproj", "*.xcworkspace"]),
        Rule(folder: "Pods", sources: ["Podfile"]),
        Rule(folder: ".dart_tool", sources: ["pubspec.yaml"]),
        Rule(folder: "build", sources: ["pubspec.yaml"]),
        // C, C++, Zig, .NET, PHP
        Rule(folder: "build", sources: ["CMakeLists.txt"], inside: "CMakeCache.txt"),
        Rule(folder: "cmake-build-*", sources: ["CMakeLists.txt"], inside: "CMakeCache.txt"),
        Rule(folder: ".zig-cache", sources: ["build.zig"]),
        Rule(folder: "zig-cache", sources: ["build.zig"]),
        Rule(folder: "obj", sources: ["*.csproj", "*.fsproj", "*.vbproj"]),
        Rule(folder: "vendor", sources: ["composer.lock"], inside: "autoload.php"),
        // Elixir, Erlang, OCaml, Haskell
        Rule(folder: "_build", sources: ["mix.exs", "rebar.config", "dune-project"]),
        Rule(folder: "deps", sources: ["mix.exs"]),
        Rule(folder: ".stack-work", sources: ["stack.yaml"]),
        Rule(folder: "dist-newstyle", sources: ["cabal.project", "*.cabal"]),
        // Game engines
        Rule(folder: "Library", sources: ["ProjectSettings"], inside: "PackageCache"),
        Rule(folder: ".godot", sources: ["project.godot"]),
        Rule(folder: "Intermediate", sources: ["*.uproject"]),
        Rule(folder: "DerivedDataCache", sources: ["*.uproject"])
    ]

    /// Folders in home that hold no projects, and documents that look like folders.
    private static let skippedInHome: Set<String> = ["Library", "Applications", "Movies", "Music", "Pictures", "Public", "Downloads"]
    private static let packages: Set<String> = [
        "app", "framework", "bundle", "photoslibrary", "xcodeproj", "xcworkspace", "playground", "docset", "sparsebundle",
        "vmwarevm", "pvm", "utm", "imovielibrary", "fcpbundle", "logicx", "band", "rtfd", "pages", "key", "numbers"
    ]

    /// Where editors, shells and other programs keep their plug-ins.
    private static let plugIns: Set<String> = ["plugins", "plugged", "lazy", "pack", "bundle", "straight", "elpaca", "extensions"]

    // MARK: - Search

    private struct Folder {
        let path: String
        /// The repository or the project around this folder.
        let repository: String?
        /// The nearest folder with `.git`. For a submodule it is not the repository around it.
        let checkout: String?
        /// Hidden folders belong to programs. Inside of them only a build that says what it is counts, like one in a worktree
        /// of an agent.
        var isHidden = false
    }

    func buildFolders(in home: String) -> [BuildFolder] {
        guard let homeDisk = Self.info(home)?.st_dev else { return [] }
        let inHome = Self.list(home).folders
        // Builds of all projects may share one folder right in home, like ~/.cargo-target.
        let shared = Set(inHome.filter { Self.isTaggedByCargo("\(home)/\($0)") })
        var builds = shared.map { Folder(path: "\(home)/\($0)", repository: "\(home)/\($0)", checkout: nil) }
        var waiting = inHome
            .filter { $0 != ".Trash" && $0 != "node_modules" && !Self.skippedInHome.contains($0) && !shared.contains($0) }
            .map { Folder(path: "\(home)/\($0)", repository: nil, checkout: nil, isHidden: $0.hasPrefix(".")) }
        // Hidden folders wait until the projects are searched: a cache there can have more folders than all of them.
        for isHidden in [false, true] {
            var level = waiting.filter { $0.isHidden == isHidden }
            var depth = 1, visited = 0
            while !level.isEmpty, visited < maxFolders {
                visited += level.count
                let found = level.concurrentMap { Self.look(into: $0, disk: homeDisk) }
                builds += found.flatMap(\.builds)
                let next = depth < 8 ? found.flatMap(\.folders) : []
                level = next.filter { $0.isHidden == isHidden }
                if !isHidden { waiting += next.filter(\.isHidden) }
                depth += 1
            }
        }

        // A repository is quiet as a whole: one package can wait for a month while its neighbour is being changed.
        let limit = now.addingTimeInterval(-TimeInterval(staleDays) * 86_400)
        return Array(Dictionary(grouping: builds, by: \.repository)).concurrentMap { repository, folders -> [BuildFolder] in
            guard let repository, !index.isReferenced(repository) else { return [] }
            let canGo = { (build: Folder) in
                !Self.isCommitted(build.path, in: build.checkout) && !Self.holdsRepository(build.path)
                    && !Self.holdsSecrets(build.path) && !Self.holdsProject(build.path)
            }
            guard staleDays > 0 else {
                return folders.filter(canGo).map {
                    let changed = Date(timeIntervalSince1970: Self.lastBuild(in: $0.path))
                    return BuildFolder(path: $0.path, repository: repository, lastActivity: changed, isInUse: foldersInUse.contains($0.path))
                }
            }
            guard !foldersInUse.contains(repository),
                  let last = Self.lastActivity(in: repository, builds: folders.map(\.path), stopAfter: limit), last <= limit else { return [] }
            // The developer may use the app right from its build folder.
            return folders.filter { canGo($0) && index.lastLaunch(in: $0.path) ?? last <= limit }.map {
                BuildFolder(path: $0.path, repository: repository, lastActivity: last)
            }
        }.flatMap { $0 }
    }

    /// Build folders right inside this one and the folders to look into next.
    private static func look(into folder: Folder, disk: dev_t) -> (builds: [Folder], folders: [Folder]) {
        // Another disk holds a copy or somebody else's projects, and listing a folder from the cloud downloads it.
        // Nobody builds in a read-only folder: Go keeps downloaded packages like this, and some of them come with a build.
        guard let info = info(folder.path), info.st_dev == disk, info.st_flags & UInt32(SF_DATALESS) == 0,
              access(folder.path, W_OK) == 0 else { return ([], []) }
        let content = list(folder.path)
        // A conda environment is installed software, although it looks like a project.
        guard !content.folders.contains("conda-meta") else { return ([], []) }

        // Submodules and worktrees have a file instead of a folder. A submodule belongs to the repository around it.
        let isCheckout = content.folders.contains(".git") || content.files.contains(".git")
        let checkout = isCheckout ? folder.path : folder.checkout
        let repository = content.folders.contains(".git") ? folder.path : folder.repository ?? checkout
        var builds: [Folder] = [], folders: [Folder] = []
        for name in content.folders {
            let path = "\(folder.path)/\(name)"
            if !folder.isHidden, isRebuildable(name, at: path, next: content) {
                builds.append(Folder(path: path, repository: repository ?? folder.path, checkout: checkout))
            } else if isTaggedByCargo(path) {
                let project = content.files.contains("Cargo.toml") ? folder.path : path
                builds.append(Folder(path: path, repository: repository ?? project, checkout: checkout))
            } else if name != ".git", name != "node_modules", !packages.contains((name as NSString).pathExtension.lowercased()),
                      !folder.isHidden || !plugIns.contains(name) || isWorktree(checkout) {
                folders.append(Folder(path: path, repository: repository, checkout: checkout, isHidden: folder.isHidden || name.hasPrefix(".")))
            }
        }
        return (builds, folders)
    }

    /// A plug-in is cloned and built right where it is used, so in a hidden folder it is installed software. Nobody installs
    /// anything with a worktree, there a folder with such a name is a part of the project.
    private static func isWorktree(_ checkout: String?) -> Bool {
        checkout.flatMap { info("\($0)/.git") }.map { $0.st_mode & S_IFMT == S_IFREG } ?? false
    }

    private static func isRebuildable(_ folder: String, at path: String, next content: (folders: [String], files: [String])) -> Bool {
        let name = folder.hasPrefix("cmake-build-") ? "cmake-build-*" : folder
        return rules.contains { rule in
            guard rule.folder == name else { return false }
            if let inside = rule.inside, access("\(path)/\(inside)", F_OK) != 0 { return false }
            return rule.sources.contains { source in
                (content.files + content.folders).contains { source.hasPrefix("*.") ? $0.hasSuffix(source.dropFirst()) : $0 == source }
            }
        }
    }

    /// Cargo marks its build folder, so it is found under any name. People mark folders too, to keep them out of backups, and
    /// such a tag does not name the program. The downloads of Cargo have its tag too, but no build inside.
    private static func isTaggedByCargo(_ folder: String) -> Bool {
        guard let file = fopen("\(folder)/CACHEDIR.TAG", "r") else { return false }
        defer { fclose(file) }
        var bytes = [UInt8](repeating: 0, count: 512)
        let count = fread(&bytes, 1, bytes.count, file)
        let text = String(decoding: bytes.prefix(count), as: UTF8.self)
        return text.hasPrefix("Signature: 8a477f597d28d172789f06886806bc55") && text.contains("created by cargo")
            && [".rustc_info.json", "debug", "release"].contains { access("\(folder)/\($0)", F_OK) == 0 }
    }

    /// Where git keeps its data: `.git` itself or the folder that this file of a worktree or a submodule points to.
    private static func gitFolder(of checkout: String) -> String {
        let git = "\(checkout)/.git"
        guard let text = try? String(contentsOfFile: git, encoding: .utf8), text.hasPrefix("gitdir:") else { return git }
        let target = text.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespacesAndNewlines)
        return target.hasPrefix("/") ? target : "\(checkout)/\(target)"
    }

    /// `pip install -e git+...`, `composer install --prefer-source` and mix clone a dependency right here, and people change
    /// its code in place. SwiftPM and CMake keep clones only for themselves, nobody works in those.
    private static func holdsRepository(_ build: String) -> Bool {
        guard ["node_modules", ".venv", "venv", "env", "vendor", "deps"].contains((build as NSString).lastPathComponent) else { return false }
        let isRepository = { (folder: String) in access("\(folder)/.git", F_OK) == 0 }
        return list(build).folders.map { "\(build)/\($0)" }.contains { folder in
            isRepository(folder) || list(folder).folders.contains { isRepository("\(folder)/\($0)") }
        }
    }

    /// No build creates these again. Godot keeps passwords of key stores next to its cache. A Solana program has its key pair
    /// next to the binary, `anchor clean` leaves it there too. People add variables with tokens to `activate` of a Python
    /// environment, which is written once, a few seconds after `pyvenv.cfg`.
    private static func holdsSecrets(_ build: String) -> Bool {
        access("\(build)/export_credentials.cfg", F_OK) == 0
            || list("\(build)/deploy").files.contains { $0.hasSuffix("-keypair.json") }
            || ["activate", "activate.fish", "activate.csh"].contains { modified("\(build)/bin/\($0)") > modified("\(build)/pyvenv.cfg") + 120 }
    }

    /// Some people keep a project inside its Python environment.
    private static func holdsProject(_ build: String) -> Bool {
        let own: Set<String> = [
            "bin", "sbin", "include", "lib", "lib64", "libexec", "share", "etc", "var", "man", "doc",
            "pyvenv.cfg", "pip-selfcheck.json", "CACHEDIR.TAG"
        ]
        let content = list(build)
        return content.files.contains("pyvenv.cfg") && (content.folders + content.files).contains { !$0.hasPrefix(".") && !own.contains($0) }
    }

    /// Some teams commit such folders, `Pods` for example. Removing one would show up in git as a change.
    private static func isCommitted(_ path: String, in checkout: String?) -> Bool {
        guard let checkout else { return false }
        let git = gitFolder(of: checkout), file = "\(git)/index"
        guard access(file, F_OK) == 0 else { return false }
        // Up to version 3 the index holds full paths, newer ones are shortened and cannot be searched. A split one is in two files.
        guard !list(git).files.contains(where: { $0.hasPrefix("sharedindex.") }), let index = try? Data(contentsOf: URL(fileURLWithPath: file), options: .mappedIfSafe), index.count > 12, index[7] < 4 else {
            return true
        }
        // The disk may keep "ü" as two characters, git always writes one.
        let folder = Data("\(path.dropFirst(checkout.count + 1))/".precomposedStringWithCanonicalMapping.utf8)
        var rest = index.startIndex..<index.endIndex
        while let match = index.range(of: folder, in: rest) {
            // After a slash it is a folder with the same name somewhere deeper.
            if index[match.lowerBound - 1] != UInt8(ascii: "/") { return true }
            rest = match.upperBound..<index.endIndex
        }
        return false
    }

    // MARK: - Activity

    /// The same question again right before the cleanup. Without a limit, because other builds of the project are walked too.
    static func isQuiet(_ repository: String, build: String, since date: Date) -> Bool {
        lastActivity(in: repository, builds: [build], stopAfter: date, maxEntries: .max).map { $0 <= date } ?? false
    }

    /// The newest change of the sources or the newest build. From `.git` only commits and checkouts count: editors refresh
    /// the rest of it all the time. Returns nil when a part of the project cannot be read.
    private static func lastActivity(in repository: String, builds: [String], stopAfter limit: Date, maxEntries: Int = 300_000) -> Date? {
        let stopAt = limit.timeIntervalSince1970
        let git = gitFolder(of: repository)
        var newest = ["HEAD", "logs/HEAD"].map { modified("\(git)/\($0)") }.max() ?? 0

        guard let root = strdup(repository) else { return nil }
        defer { free(root) }
        var arguments: [UnsafeMutablePointer<CChar>?] = [root, nil]
        guard let tree = fts_open(&arguments, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else { return nil }
        defer { fts_close(tree) }

        let skipped = Set(builds)
        var seen = 0
        while newest <= stopAt, let entry = fts_read(tree) {
            seen += 1
            // Too large to check to the end, so it is not offered.
            guard seen <= maxEntries, let info = entry.pointee.fts_statp?.pointee, info.st_flags & UInt32(SF_DATALESS) == 0 else { return nil }
            switch Int32(entry.pointee.fts_info) {
            case FTS_D:
                let path = String(cString: entry.pointee.fts_path)
                if skipped.contains(path) || path.hasSuffix("/.git") { fts_set(tree, entry, FTS_SKIP) }
            case FTS_F:
                // The inode tells about a project that was copied here with its old dates.
                if entry.name != ".DS_Store" { newest = max(newest, TimeInterval(max(info.st_mtimespec.tv_sec, info.st_ctimespec.tv_sec))) }
            case FTS_DNR, FTS_ERR, FTS_NS:
                return nil
            default:
                continue
            }
        }
        // Builds hold most of the files, so they are looked into only when the sources are old.
        for build in builds where newest <= stopAt { newest = max(newest, lastBuild(in: build)) }
        return newest > 0 ? Date(timeIntervalSince1970: newest) : nil
    }

    /// Installs and builds change something near the top of their folder, so its first entries are enough.
    private static func lastBuild(in folder: String) -> TimeInterval {
        var newest = modified(folder)
        var queue = [folder]
        var next = 0, seen = 0
        while next < queue.count, seen < 5_000 {
            let parent = queue[next]
            let content = list(parent)
            for name in content.folders + content.files {
                newest = max(newest, modified("\(parent)/\(name)"))
            }
            seen += content.folders.count + content.files.count
            queue += content.folders.map { "\(parent)/\($0)" }
            next += 1
        }
        return newest
    }

    // MARK: - Files

    private static func info(_ path: String) -> stat? {
        var info = stat()
        return lstat(path, &info) == 0 ? info : nil
    }

    private static func modified(_ path: String) -> TimeInterval {
        info(path).map { TimeInterval($0.st_mtimespec.tv_sec) } ?? 0
    }

    private static func list(_ path: String) -> (folders: [String], files: [String]) {
        guard let dir = opendir(path) else { return ([], []) }
        defer { closedir(dir) }
        var folders: [String] = [], files: [String] = []
        while let entry = readdir(dir) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                String(cString: UnsafeRawPointer($0).assumingMemoryBound(to: CChar.self))
            }
            switch Int32(entry.pointee.d_type) {
            case Int32(DT_DIR) where name != "." && name != "..": folders.append(name)
            case Int32(DT_REG): files.append(name)
            default: break
            }
        }
        return (folders, files)
    }
}
