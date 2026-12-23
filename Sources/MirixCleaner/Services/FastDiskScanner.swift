import Foundation
import Darwin
import os

/// Thread-safe cooperative cancellation flag for long-running disk scans.
final class DiskScanCancellation: Sendable {
    private struct State {
        var cancelled = false
        var handlers: [@Sendable () -> Void] = []
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    var isCancelled: Bool {
        state.withLock { $0.cancelled }
    }

    func onCancel(_ handler: @escaping @Sendable () -> Void) {
        let runNow = state.withLock { s -> Bool in
            if s.cancelled { return true }
            s.handlers.append(handler)
            return false
        }
        if runNow {
            handler()
        }
    }

    func cancel() {
        let toRun = state.withLock { s -> [@Sendable () -> Void] in
            if s.cancelled { return [] }
            s.cancelled = true
            let handlers = s.handlers
            s.handlers.removeAll(keepingCapacity: false)
            return handlers
        }
        for handler in toRun {
            handler()
        }
    }
}

/// Snapshot of a single directory's immediate entries and top largest files, ready for AnalyzeView.
struct DiskFolderViewSnapshot: Sendable {
    let entries: [AnalyzeEntry]
    let largeFiles: [AnalyzeEntry]
    let totalSize: Int64
    let isLargeFilesComplete: Bool

    init(
        entries: [AnalyzeEntry],
        largeFiles: [AnalyzeEntry],
        totalSize: Int64,
        isLargeFilesComplete: Bool = true
    ) {
        self.entries = entries
        self.largeFiles = largeFiles
        self.totalSize = totalSize
        self.isLargeFilesComplete = isLargeFilesComplete
    }
}

/// Snapshot of Whole Disk overview (sidebar roots, expanded treemap, and global largest files).
struct DiskWholeOverviewSnapshot: Sendable {
    let sidebarEntries: [AnalyzeEntry]
    let treemapEntries: [AnalyzeEntry]
    let largeFiles: [AnalyzeEntry]
    let scannedFiles: Int64
    let scannedDirs: Int64
    let isComplete: Bool
}

/// In-memory hierarchical disk usage index populated by `FastDiskScanner`.
/// Supports O(1) instant folder drill-down (<1 ms) and live progressive snapshots during scanning.
final class DiskTreeIndex: @unchecked Sendable {
    struct FileRecord: Sendable {
        let name: String
        let path: String
        let size: Int64
    }

    private final class Node {
        let path: String
        let name: String
        let parentPath: String?
        let depth: Int
        var subtreeBytes: Int64 = 0
        var childDirs: [(name: String, path: String)] = []
        var childFiles: [FileRecord] = []

        init(path: String, name: String, parentPath: String?, depth: Int) {
            self.path = path
            self.name = name
            self.parentPath = parentPath
            self.depth = depth
        }
    }

    private static let maxStoredDirectFilesPerNode = 250
    private static let largeFilesTrimTriggerCount = 4000
    private static let maxRetainedLargeFiles = 2000

    private let lock = OSAllocatedUnfairLock()
    private var nodes: [String: Node] = [:]
    private var largeFiles: [FileRecord] = []
    private var largeFilePaths: Set<String> = []
    private var minRetainedLargeFileSize: Int64 = 0
    private var largeFilesWereTrimmed: Bool = false
    private var scannedRoots: Set<String> = []
    private var scannedFilesCount: Int64 = 0
    private var scannedDirsCount: Int64 = 0
    private let maxTreeDepth: Int
    private let largeFileThreshold: Int64

    init(maxTreeDepth: Int = 3, largeFileThreshold: Int64 = 20_000_000) {
        self.maxTreeDepth = maxTreeDepth
        self.largeFileThreshold = largeFileThreshold
    }

    func reset() {
        lock.withLock {
            nodes.removeAll(keepingCapacity: false)
            largeFiles.removeAll(keepingCapacity: false)
            largeFilePaths.removeAll(keepingCapacity: false)
            minRetainedLargeFileSize = 0
            largeFilesWereTrimmed = false
            scannedRoots.removeAll(keepingCapacity: false)
            scannedFilesCount = 0
            scannedDirsCount = 0
        }
    }

    func registerRoot(path: String) {
        let norm = Self.normalize(path)
        let name = (norm as NSString).lastPathComponent
        lock.withLock {
            scannedRoots.insert(norm)
            if nodes[norm] == nil {
                nodes[norm] = Node(path: norm, name: name.isEmpty ? norm : name, parentPath: nil, depth: 0)
            }
        }
    }

    func containsIndexedFolder(at path: String) -> Bool {
        let norm = Self.normalize(path)
        return lock.withLock {
            guard let node = nodes[norm] else { return false }
            return node.depth < maxTreeDepth
        }
    }

    /// Records the results of scanning one directory (`dirPath`) and bubbles its bytes up to all kept ancestors.
    /// `trackedAncestorPath` is the deepest ancestor (at depth <= maxTreeDepth) that exists in `nodes`.
    func recordDirectoryBatch(
        dirPath: String,
        depth: Int,
        trackedAncestorPath: String,
        directBytes: Int64,
        fileCount: Int64,
        directSubdirs: [(name: String, path: String)],
        directFiles: [FileRecord],
        foundLargeFiles: [FileRecord]
    ) {
        let compactDirs: [(name: String, path: String)]?
        let compactFiles: [FileRecord]?
        if depth < maxTreeDepth {
            if !directSubdirs.isEmpty {
                // Copy into a fresh exact-sized array so nodes never retain oversized worker buffers via COW
                var dirs: [(name: String, path: String)] = []
                dirs.reserveCapacity(directSubdirs.count)
                dirs.append(contentsOf: directSubdirs)
                compactDirs = dirs
            } else {
                compactDirs = nil
            }
            if !directFiles.isEmpty {
                if directFiles.count > Self.maxStoredDirectFilesPerNode {
                    let topFiles = directFiles
                        .filter { $0.size > 0 }
                        .sorted { $0.size > $1.size }
                        .prefix(Self.maxStoredDirectFilesPerNode)
                    if !topFiles.isEmpty {
                        var files: [FileRecord] = []
                        files.reserveCapacity(topFiles.count)
                        files.append(contentsOf: topFiles)
                        compactFiles = files
                    } else {
                        compactFiles = nil
                    }
                } else {
                    var files: [FileRecord] = []
                    files.reserveCapacity(directFiles.count)
                    files.append(contentsOf: directFiles)
                    compactFiles = files
                }
            } else {
                compactFiles = nil
            }
        } else {
            compactDirs = nil
            compactFiles = nil
        }

        lock.withLock {
            scannedFilesCount += fileCount
            scannedDirsCount += 1

            if depth < maxTreeDepth, let node = nodes[dirPath] {
                if let compactDirs {
                    node.childDirs = compactDirs
                    for sub in compactDirs {
                        if nodes[sub.path] == nil {
                            nodes[sub.path] = Node(
                                path: sub.path,
                                name: sub.name,
                                parentPath: dirPath,
                                depth: depth + 1
                            )
                        }
                    }
                }
                if let compactFiles {
                    node.childFiles = compactFiles
                }
            }

            if directBytes > 0 {
                var cur: String? = nodes[dirPath] != nil ? dirPath : trackedAncestorPath
                var guardHops = 0
                while let p = cur, let n = nodes[p], guardHops < 32 {
                    n.subtreeBytes += directBytes
                    cur = n.parentPath
                    guardHops += 1
                }
            }

            if !foundLargeFiles.isEmpty {
                for lf in foundLargeFiles where largeFilePaths.insert(lf.path).inserted {
                    largeFiles.append(lf)
                }
                // Keep memory bounded while retaining the largest entries across all roots
                if largeFiles.count > Self.largeFilesTrimTriggerCount {
                    largeFiles.sort { $0.size > $1.size }
                    let maxRemovedSize = largeFiles[Self.maxRetainedLargeFiles].size
                    largeFiles.removeSubrange(Self.maxRetainedLargeFiles...)
                    largeFilePaths = Set(largeFiles.map(\.path))
                    largeFilesWereTrimmed = true
                    minRetainedLargeFileSize = max(minRetainedLargeFileSize, maxRemovedSize)
                }
            }
        }
    }

    /// Instant (<1 ms) lookup of a folder's entries and largest files from the in-memory tree.
    /// Returns `nil` if the folder was not indexed or sat at the depth boundary (triggering a fast targeted rescan).
    func folderSnapshot(for path: String, largeFilesLimit: Int = 35) -> DiskFolderViewSnapshot? {
        let norm = Self.normalize(path)
        return lock.withLock {
            guard let node = nodes[norm], node.depth < maxTreeDepth else { return nil }
            var entries: [AnalyzeEntry] = []
            entries.reserveCapacity(node.childDirs.count + node.childFiles.count)

            for sub in node.childDirs {
                let sz = nodes[sub.path]?.subtreeBytes ?? 0
                if sz > 0 {
                    entries.append(AnalyzeEntry(
                        scanStatus: "complete",
                        name: sub.name,
                        path: sub.path,
                        size: sz,
                        isDir: true
                    ))
                }
            }
            for file in node.childFiles where file.size > 0 {
                entries.append(AnalyzeEntry(
                    scanStatus: "complete",
                    name: file.name,
                    path: file.path,
                    size: file.size,
                    isDir: false
                ))
            }
            entries.sort { $0.size > $1.size }

            let prefix = norm == "/" ? "/" : norm + "/"
            var topCandidates: [FileRecord] = []
            var minTopSize: Int64 = 0
            var maxUntrackedSubdirBytes: Int64 = 0

            if largeFilesLimit > 0 {
                topCandidates.reserveCapacity(min(largeFilesLimit, 64))
                var seenPaths = Set<String>()

                func consider(_ rec: FileRecord) {
                    guard rec.size > 0 else { return }
                    if topCandidates.count >= largeFilesLimit && rec.size <= minTopSize {
                        return
                    }
                    guard seenPaths.insert(rec.path).inserted else { return }
                    let insertIdx = topCandidates.firstIndex(where: { rec.size > $0.size }) ?? topCandidates.endIndex
                    topCandidates.insert(rec, at: insertIdx)
                    if topCandidates.count > largeFilesLimit {
                        topCandidates.removeLast()
                    }
                    if topCandidates.count == largeFilesLimit {
                        minTopSize = topCandidates[largeFilesLimit - 1].size
                    }
                }

                for lf in largeFiles where lf.path.hasPrefix(prefix) {
                    consider(lf)
                }

                // Merge direct files from the target folder and cached descendants so evicted or sub-threshold entries still appear
                var stack: [Node] = [node]
                var visitedNodes = Set<String>()
                visitedNodes.insert(node.path)

                while let current = stack.popLast() {
                    for file in current.childFiles {
                        consider(file)
                    }
                    if current.depth >= maxTreeDepth {
                        if current.subtreeBytes > maxUntrackedSubdirBytes {
                            maxUntrackedSubdirBytes = current.subtreeBytes
                        }
                        continue
                    }
                    for sub in current.childDirs {
                        if let childNode = nodes[sub.path] {
                            if childNode.depth >= maxTreeDepth {
                                if childNode.subtreeBytes > maxUntrackedSubdirBytes {
                                    maxUntrackedSubdirBytes = childNode.subtreeBytes
                                }
                            } else if visitedNodes.insert(childNode.path).inserted {
                                stack.append(childNode)
                            }
                        }
                    }
                }
            }

            let matchingLarge = topCandidates.map {
                AnalyzeEntry(scanStatus: "complete", name: $0.name, path: $0.path, size: $0.size, isDir: false)
            }
            let hasUntrackedLargeSubdirs = maxUntrackedSubdirBytes >= largeFileThreshold
            let isLargeFilesComplete: Bool
            if largeFilesLimit <= 0 || !largeFilesWereTrimmed || !hasUntrackedLargeSubdirs {
                isLargeFilesComplete = true
            } else if topCandidates.count >= largeFilesLimit
                && (minTopSize >= minRetainedLargeFileSize || maxUntrackedSubdirBytes <= minTopSize) {
                isLargeFilesComplete = true
            } else {
                isLargeFilesComplete = false
            }

            let total = node.subtreeBytes > 0 ? node.subtreeBytes : entries.reduce(0) { $0 + $1.size }
            return DiskFolderViewSnapshot(
                entries: entries,
                largeFiles: matchingLarge,
                totalSize: total,
                isLargeFilesComplete: isLargeFilesComplete
            )
        }
    }

    /// Builds a Whole Disk overview snapshot (can be called live every ~150 ms while scanning or at completion).
    func wholeDiskSnapshot(
        homePath: String,
        extraRoots: [(label: String, path: String)],
        isComplete: Bool,
        largeFilesLimit: Int = 35
    ) -> DiskWholeOverviewSnapshot {
        let normHome = Self.normalize(homePath)
        let userName = (normHome as NSString).lastPathComponent
        let shortHomeName = userName.count > 9
            ? "Users/...\(userName.suffix(6))"
            : "Users/\(userName)"

        return lock.withLock {
            var sidebar: [AnalyzeEntry] = []
            var treemap: [AnalyzeEntry] = []

            if let homeNode = nodes[normHome] {
                if homeNode.subtreeBytes > 0 {
                    sidebar.append(AnalyzeEntry(
                        scanStatus: isComplete ? "complete" : "scanning",
                        name: shortHomeName,
                        path: normHome,
                        size: homeNode.subtreeBytes,
                        isDir: true
                    ))
                }
                for sub in homeNode.childDirs {
                    let sz = nodes[sub.path]?.subtreeBytes ?? 0
                    if sz > 0 {
                        treemap.append(AnalyzeEntry(
                            scanStatus: isComplete ? "complete" : "scanning",
                            name: "~/\(sub.name)",
                            path: sub.path,
                            size: sz,
                            isDir: true
                        ))
                    }
                }
                for file in homeNode.childFiles where file.size > 0 {
                    treemap.append(AnalyzeEntry(
                        scanStatus: isComplete ? "complete" : "scanning",
                        name: "~/\(file.name)",
                        path: file.path,
                        size: file.size,
                        isDir: false
                    ))
                }
            }

            for root in extraRoots {
                let normRoot = Self.normalize(root.path)
                let sz = nodes[normRoot]?.subtreeBytes ?? 0
                let sidebarThreshold: Int64 = normRoot == "/private/tmp" ? 0 : 50_000_000
                if sz > sidebarThreshold {
                    sidebar.append(AnalyzeEntry(
                        scanStatus: isComplete ? "complete" : "scanning",
                        name: root.label,
                        path: normRoot,
                        size: sz,
                        isDir: true
                    ))
                }
                if sz > 1_000_000_000 {
                    treemap.append(AnalyzeEntry(
                        scanStatus: isComplete ? "complete" : "scanning",
                        name: root.label,
                        path: normRoot,
                        size: sz,
                        isDir: true
                    ))
                }
            }

            sidebar.sort { $0.size > $1.size }
            treemap.sort { $0.size > $1.size }

            let homePrefix = normHome + "/"
            let topLarge: [AnalyzeEntry] = largeFiles
                .filter { $0.path.hasPrefix(homePrefix) || $0.size >= 100_000_000 }
                .sorted { $0.size > $1.size }
                .prefix(largeFilesLimit)
                .map { AnalyzeEntry(scanStatus: "complete", name: $0.name, path: $0.path, size: $0.size, isDir: false) }

            return DiskWholeOverviewSnapshot(
                sidebarEntries: sidebar,
                treemapEntries: treemap,
                largeFiles: topLarge,
                scannedFiles: scannedFilesCount,
                scannedDirs: scannedDirsCount,
                isComplete: isComplete
            )
        }
    }

    /// Updates cached tree sizes immediately after moving an item to Trash, without rescanning.
    func removeEntry(atPath path: String, fallbackSize: Int64) {
        let norm = Self.normalize(path)
        let prefix = norm + "/"
        lock.withLock {
            var delta: Int64 = 0
            if let dirNode = nodes[norm] {
                delta = dirNode.subtreeBytes
                let parentPath = dirNode.parentPath
                nodes.removeValue(forKey: norm)
                // Remove descendant nodes under this directory
                let childKeys = nodes.keys.filter { $0.hasPrefix(prefix) }
                for k in childKeys {
                    nodes.removeValue(forKey: k)
                }
                if let pp = parentPath, let parent = nodes[pp] {
                    parent.childDirs.removeAll { $0.path == norm }
                    subtract(bytes: delta, startingAt: pp)
                }
            } else {
                let parentPath = Self.normalize((norm as NSString).deletingLastPathComponent)
                if let parent = nodes[parentPath] {
                    if let idx = parent.childFiles.firstIndex(where: { $0.path == norm }) {
                        delta = parent.childFiles[idx].size
                        parent.childFiles.remove(at: idx)
                    } else {
                        delta = fallbackSize
                    }
                    subtract(bytes: delta, startingAt: parentPath)
                } else {
                    var cur = parentPath
                    var hops = 0
                    while hops < 64 {
                        if nodes[cur] != nil {
                            subtract(bytes: fallbackSize, startingAt: cur)
                            break
                        }
                        if cur == "/" { break }
                        let next = Self.normalize((cur as NSString).deletingLastPathComponent)
                        if next == cur { break }
                        cur = next
                        hops += 1
                    }
                }
            }

            largeFiles.removeAll { $0.path == norm || $0.path.hasPrefix(prefix) }
            largeFilePaths = Set(largeFiles.map(\.path))
        }
    }

    private func subtract(bytes: Int64, startingAt path: String) {
        guard bytes > 0 else { return }
        var cur: String? = path
        var guardHops = 0
        while let p = cur, let n = nodes[p], guardHops < 32 {
            n.subtreeBytes = max(0, n.subtreeBytes - bytes)
            cur = n.parentPath
            guardHops += 1
        }
    }

    static func normalize(_ path: String) -> String {
        if path == "/" { return "/" }
        var s = URL(fileURLWithPath: path).standardizedFileURL.path
        while s.count > 1 && s.hasSuffix("/") {
            s.removeLast()
        }
        // Foundation collapses `/private/tmp`, `/private/var`, and `/private/etc` to their
        // top-level symlinks, which breaks `lstat == S_IFDIR` and `/private/.../` prefix matching.
        for link in ["/tmp", "/var", "/etc"] {
            if s == link {
                return "/private" + link
            }
            if s.hasPrefix(link + "/") {
                return "/private" + s
            }
        }
        return s
    }
}

/// High-speed native macOS APFS/Darwin filesystem scanner powered directly by `getattrlistbulk(2)`.
///
/// Key properties:
/// - Zero per-file `lstat()` calls: reads batches of 100+ directory entries per kernel syscall.
/// - Safe on macOS: never follows symlinks (`FSOPT_NOFOLLOW` + `O_NOFOLLOW`), never triggers iCloud
///   downloads (`SF_DATALESS`), stays on the root volume (`ATTR_CMN_DEVID`), and deduplicates
///   multi-link hardlinks (`ATTR_FILE_LINKCOUNT > 1`) with zero lock overhead for normal files.
enum FastDiskScanner {
    private static let sfDataless: UInt32 = 0x40000000
    private static let sfFirmlink = UInt32(SF_FIRMLINK)
    private static let cmnReturned = UInt32(ATTR_CMN_RETURNED_ATTRS)
    private static let cmnName = UInt32(ATTR_CMN_NAME)
    private static let cmnDev = UInt32(ATTR_CMN_DEVID)
    private static let cmnObjType = UInt32(ATTR_CMN_OBJTYPE)
    private static let cmnFlags = UInt32(ATTR_CMN_FLAGS)
    private static let cmnFileID = UInt32(ATTR_CMN_FILEID)
    private static let dirMountStatus = UInt32(ATTR_DIR_MOUNTSTATUS)
    private static let dirMntPoint = UInt32(DIR_MNTSTATUS_MNTPOINT)
    private static let dirMntTrigger = UInt32(DIR_MNTSTATUS_TRIGGER)
    private static let fileLinkCount = UInt32(ATTR_FILE_LINKCOUNT)
    private static let fileTotalSize = UInt32(ATTR_FILE_TOTALSIZE)
    private static let fileAllocSize = UInt32(ATTR_FILE_ALLOCSIZE)
    private static let maxWalkDepth = 64

    private struct InodeKey: Hashable {
        let dev: dev_t
        let fileID: UInt64
    }

    /// 16-shard hardlink deduplication table — only touched when `linkCount > 1` (<0.1% of files).
    private final class HardlinkRegistry: @unchecked Sendable {
        private let shards: [OSAllocatedUnfairLock<Set<InodeKey>>]

        init() {
            self.shards = (0..<16).map { _ in OSAllocatedUnfairLock(initialState: Set<InodeKey>()) }
        }

        /// Returns `true` if this inode has NOT been seen before (should be counted).
        func claimIfFirst(dev: dev_t, fileID: UInt64) -> Bool {
            let shardIndex = Int(fileID & 0x0F)
            return shards[shardIndex].withLock { set in
                set.insert(InodeKey(dev: dev, fileID: fileID)).inserted
            }
        }
    }

    private struct TreeWorkItem {
        let path: String
        let depth: Int
        let trackedAncestorPath: String
        let rootDev: dev_t
    }

    private final class TreeWorkQueue: @unchecked Sendable {
        private let condition = NSCondition()
        private var stack: [TreeWorkItem] = []
        private var active: Int = 0
        private var done: Bool = false

        func push(_ items: [TreeWorkItem]) {
            guard !items.isEmpty else { return }
            condition.lock()
            stack.append(contentsOf: items)
            if items.count > 1 {
                condition.broadcast()
            } else {
                condition.signal()
            }
            condition.unlock()
        }

        func pop(cancellation: DiskScanCancellation?) -> TreeWorkItem? {
            condition.lock()
            defer { condition.unlock() }
            while true {
                if cancellation?.isCancelled == true {
                    done = true
                    condition.broadcast()
                    return nil
                }
                if let item = stack.popLast() {
                    active += 1
                    return item
                }
                if active == 0 {
                    done = true
                    condition.broadcast()
                    return nil
                }
                if done {
                    return nil
                }
                condition.wait()
            }
        }

        func finishOne() {
            condition.lock()
            active -= 1
            if active == 0 && stack.isEmpty {
                done = true
                condition.broadcast()
            }
            condition.unlock()
        }

        func wakeAll() {
            condition.lock()
            done = true
            condition.broadcast()
            condition.unlock()
        }
    }

    /// Builds the `attrlist` matching exact `<sys/attr.h>` bit order.
    private static func makeAttrList() -> attrlist {
        var al = attrlist()
        al.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        al.commonattr = cmnReturned | cmnName | cmnDev | cmnObjType | cmnFlags | cmnFileID
        al.dirattr = dirMountStatus
        al.fileattr = fileLinkCount | fileTotalSize | fileAllocSize
        return al
    }

    @inline(__always)
    private static func allocatedFileSize(allocSize: off_t, totalSize: off_t, flags: UInt32) -> Int64 {
        guard (flags & sfDataless) == 0 else { return 0 }
        if allocSize > 0 { return Int64(allocSize) }
        // Tiny inline APFS files (<= 4 KB) may report 0 blocks while sparse/cloud files have totalSize >> 4 KB.
        if totalSize > 0 && totalSize <= 4096 { return Int64(totalSize) }
        return 0
    }

    /// Fast single-thread allocated disk size for a file or directory using `getattrlistbulk(2)`.
    /// Ideal for calling concurrently across many items (e.g., 32 `.app` bundles in parallel) without oversubscribing threads.
    static func directorySizeSingleThread(atPath path: String) -> Int64 {
        var st = stat()
        guard lstat(path, &st) == 0 else { return 0 }
        let mode = st.st_mode & S_IFMT
        if mode == S_IFLNK { return 0 }
        if (st.st_flags & sfDataless) != 0 { return 0 }
        if mode != S_IFDIR {
            let alloc = Int64(st.st_blocks) * 512
            if alloc > 0 { return alloc }
            return st.st_size <= 4096 ? Int64(st.st_size) : 0
        }

        let rootDev = st.st_dev
        var al = makeAttrList()
        let bufSize = 64 * 1024
        let buf = UnsafeMutableRawPointer.allocate(byteCount: bufSize, alignment: 8)
        defer { buf.deallocate() }
        let bufEnd = UnsafeRawPointer(buf).advanced(by: bufSize)
        let entryHeaderSize = MemoryLayout<UInt32>.size + MemoryLayout<attribute_set_t>.size

        var totalBytes: Int64 = 0
        var seenHardlinks = Set<InodeKey>()
        var stack: [(path: String, depth: Int)] = [(path, 0)]
        stack.reserveCapacity(128)

        while let current = stack.popLast() {
            let fd = open(current.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_NONBLOCK)
            guard fd >= 0 else { continue }
            defer { close(fd) }
            var fdSt = stat()
            guard fstat(fd, &fdSt) == 0, fdSt.st_dev == rootDev else { continue }

            let hasSlash = current.path.hasSuffix("/")

            while true {
                let count = getattrlistbulk(fd, &al, buf, bufSize, UInt64(FSOPT_NOFOLLOW))
                if count <= 0 { break }

                var ptr = UnsafeRawPointer(buf)
                for _ in 0..<count {
                    guard MemoryLayout<UInt32>.size <= ptr.distance(to: bufEnd) else { break }
                    let entryLen = ptr.loadUnaligned(as: UInt32.self)
                    let entryLenInt = Int(entryLen)
                    guard entryLenInt >= entryHeaderSize, entryLenInt <= ptr.distance(to: bufEnd) else { break }
                    let entryEnd = ptr.advanced(by: entryLenInt)

                    var field = ptr.advanced(by: MemoryLayout<UInt32>.size)
                    let ret = field.loadUnaligned(as: attribute_set_t.self)
                    field = field.advanced(by: MemoryLayout<attribute_set_t>.size)

                    var namePtr: UnsafePointer<CChar>? = nil
                    var dev: dev_t = rootDev
                    var objType: fsobj_type_t = 0
                    var flags: UInt32 = 0
                    var fileID: UInt64 = 0
                    var mountStatus: UInt32 = 0
                    var linkCount: UInt32 = 1
                    var totalSz: off_t = 0
                    var allocSz: off_t = 0
                    var entryValid = true

                    if (ret.commonattr & cmnName) != 0 {
                        guard MemoryLayout<attrreference_t>.size <= field.distance(to: entryEnd) else { break }
                        let nr = field.loadUnaligned(as: attrreference_t.self)
                        let offset = Int(nr.attr_dataoffset)
                        let length = Int(nr.attr_length)
                        if offset >= 0,
                           length > 0,
                           offset <= field.distance(to: entryEnd) {
                            let nameStart = field.advanced(by: offset)
                            if length <= nameStart.distance(to: entryEnd),
                               memchr(nameStart, 0, length) != nil {
                                namePtr = nameStart.assumingMemoryBound(to: CChar.self)
                            } else {
                                entryValid = false
                            }
                        } else {
                            entryValid = false
                        }
                        field = field.advanced(by: MemoryLayout<attrreference_t>.size)
                    }
                    if entryValid, (ret.commonattr & cmnDev) != 0 {
                        guard MemoryLayout<dev_t>.size <= field.distance(to: entryEnd) else { break }
                        dev = field.loadUnaligned(as: dev_t.self)
                        field = field.advanced(by: MemoryLayout<dev_t>.size)
                    }
                    if entryValid, (ret.commonattr & cmnObjType) != 0 {
                        guard MemoryLayout<fsobj_type_t>.size <= field.distance(to: entryEnd) else { break }
                        objType = field.loadUnaligned(as: fsobj_type_t.self)
                        field = field.advanced(by: MemoryLayout<fsobj_type_t>.size)
                    }
                    if entryValid, (ret.commonattr & cmnFlags) != 0 {
                        guard MemoryLayout<UInt32>.size <= field.distance(to: entryEnd) else { break }
                        flags = field.loadUnaligned(as: UInt32.self)
                        field = field.advanced(by: MemoryLayout<UInt32>.size)
                    }
                    if entryValid, (ret.commonattr & cmnFileID) != 0 {
                        guard MemoryLayout<UInt64>.size <= field.distance(to: entryEnd) else { break }
                        fileID = field.loadUnaligned(as: UInt64.self)
                        field = field.advanced(by: MemoryLayout<UInt64>.size)
                    }
                    if entryValid, (ret.dirattr & dirMountStatus) != 0 {
                        guard MemoryLayout<UInt32>.size <= field.distance(to: entryEnd) else { break }
                        mountStatus = field.loadUnaligned(as: UInt32.self)
                        field = field.advanced(by: MemoryLayout<UInt32>.size)
                    }
                    if entryValid, (ret.fileattr & fileLinkCount) != 0 {
                        guard MemoryLayout<UInt32>.size <= field.distance(to: entryEnd) else { break }
                        linkCount = field.loadUnaligned(as: UInt32.self)
                        field = field.advanced(by: MemoryLayout<UInt32>.size)
                    }
                    if entryValid, (ret.fileattr & fileTotalSize) != 0 {
                        guard MemoryLayout<off_t>.size <= field.distance(to: entryEnd) else { break }
                        totalSz = field.loadUnaligned(as: off_t.self)
                        field = field.advanced(by: MemoryLayout<off_t>.size)
                    }
                    if entryValid, (ret.fileattr & fileAllocSize) != 0 {
                        guard MemoryLayout<off_t>.size <= field.distance(to: entryEnd) else { break }
                        allocSz = field.loadUnaligned(as: off_t.self)
                        field = field.advanced(by: MemoryLayout<off_t>.size)
                    }

                    if entryValid, let np = namePtr {
                        let c0 = np[0]
                        let isEmptyOrDot = (c0 == 0) || ((c0 == 46) && (np[1] == 0 || (np[1] == 46 && np[2] == 0)))
                        if !isEmptyOrDot {
                            if objType == VREG.rawValue {
                                if dev == rootDev {
                                    let sz = allocatedFileSize(allocSize: allocSz, totalSize: totalSz, flags: flags)
                                    if sz > 0 {
                                        if linkCount <= 1 || fileID == 0 || seenHardlinks.insert(InodeKey(dev: dev, fileID: fileID)).inserted {
                                            totalBytes += sz
                                        }
                                    }
                                }
                            } else if objType == VDIR.rawValue {
                                if dev == rootDev
                                    && (flags & (sfDataless | sfFirmlink)) == 0
                                    && (mountStatus & (dirMntPoint | dirMntTrigger)) == 0
                                    && current.depth < maxWalkDepth {
                                    let name = String(cString: np)
                                    let child = hasSlash ? "\(current.path)\(name)" : "\(current.path)/\(name)"
                                    stack.append((child, current.depth + 1))
                                }
                            }
                        }
                    }

                    ptr = entryEnd
                }
            }
        }
        return totalBytes
    }

    /// Parallel multi-root tree scan populating `index` with live progress notifications.
    /// Order `roots` from largest-to-smallest or priority-last because the work queue pops from the end
    /// (putting fast roots like `/Applications`, `/opt/homebrew`, `/Library` at the top of the stack
    /// ensures they populate the UI within the first 100-300 ms).
    static func scanRoots(
        _ roots: [String],
        into index: DiskTreeIndex,
        maxTreeDepth: Int = 3,
        largeFileThreshold: Int64 = 20_000_000,
        workerCount: Int? = nil,
        cancellation: DiskScanCancellation? = nil,
        progressIntervalMs: Int = 150,
        onProgress: (@Sendable () -> Void)? = nil
    ) {
        let cpuCount = max(2, ProcessInfo.processInfo.activeProcessorCount)
        let workers = workerCount ?? min(12, max(6, cpuCount - 2))
        let queue = TreeWorkQueue()
        let hardlinks = HardlinkRegistry()

        var initialItems: [TreeWorkItem] = []
        for rawRoot in roots {
            let norm = DiskTreeIndex.normalize(rawRoot)
            var st = stat()
            guard lstat(norm, &st) == 0,
                  (st.st_mode & S_IFMT) == S_IFDIR,
                  (st.st_flags & sfDataless) == 0 else { continue }
            index.registerRoot(path: norm)
            initialItems.append(TreeWorkItem(
                path: norm,
                depth: 0,
                trackedAncestorPath: norm,
                rootDev: st.st_dev
            ))
        }
        guard !initialItems.isEmpty else { return }

        // Push in reverse so `roots[0]` pops first for fast initial paint
        queue.push(initialItems.reversed())
        cancellation?.onCancel { [weak queue] in
            queue?.wakeAll()
        }

        var progressTimer: DispatchSourceTimer? = nil
        if let onProgress {
            let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
            timer.schedule(
                deadline: .now() + .milliseconds(progressIntervalMs),
                repeating: .milliseconds(progressIntervalMs)
            )
            timer.setEventHandler {
                if cancellation?.isCancelled == true {
                    queue.wakeAll()
                    return
                }
                onProgress()
            }
            timer.resume()
            progressTimer = timer
        }

        let group = DispatchGroup()
        for _ in 0..<workers {
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                defer { group.leave() }

                var al = makeAttrList()
                let bufSize = 128 * 1024
                let buf = UnsafeMutableRawPointer.allocate(byteCount: bufSize, alignment: 8)
                defer { buf.deallocate() }
                let bufEnd = UnsafeRawPointer(buf).advanced(by: bufSize)
                let entryHeaderSize = MemoryLayout<UInt32>.size + MemoryLayout<attribute_set_t>.size

                var nextWork: [TreeWorkItem] = []
                nextWork.reserveCapacity(64)
                var directSubdirs: [(name: String, path: String)] = []
                directSubdirs.reserveCapacity(64)
                var directFiles: [DiskTreeIndex.FileRecord] = []
                directFiles.reserveCapacity(64)
                var foundLarge: [DiskTreeIndex.FileRecord] = []
                foundLarge.reserveCapacity(16)

                while let item = queue.pop(cancellation: cancellation) {
                    if cancellation?.isCancelled == true {
                        queue.wakeAll()
                        queue.finishOne()
                        break
                    }

                    let fd = open(item.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_NONBLOCK)
                    if fd >= 0 {
                        var fdSt = stat()
                        guard fstat(fd, &fdSt) == 0, fdSt.st_dev == item.rootDev else {
                            close(fd)
                            queue.finishOne()
                            continue
                        }

                        let hasSlash = item.path.hasSuffix("/")
                        let keepDetails = item.depth < maxTreeDepth
                        let nextTracked = item.depth <= maxTreeDepth ? item.path : item.trackedAncestorPath

                        var directBytes: Int64 = 0
                        var fileCount: Int64 = 0
                        var cancelledDuringDir = false

                        while true {
                            if cancellation?.isCancelled == true {
                                cancelledDuringDir = true
                                queue.wakeAll()
                                break
                            }
                            let count = getattrlistbulk(fd, &al, buf, bufSize, UInt64(FSOPT_NOFOLLOW))
                            if count <= 0 { break }

                            var ptr = UnsafeRawPointer(buf)
                            for _ in 0..<count {
                                guard MemoryLayout<UInt32>.size <= ptr.distance(to: bufEnd) else { break }
                                let entryLen = ptr.loadUnaligned(as: UInt32.self)
                                let entryLenInt = Int(entryLen)
                                guard entryLenInt >= entryHeaderSize, entryLenInt <= ptr.distance(to: bufEnd) else { break }
                                let entryEnd = ptr.advanced(by: entryLenInt)

                                var field = ptr.advanced(by: MemoryLayout<UInt32>.size)
                                let ret = field.loadUnaligned(as: attribute_set_t.self)
                                field = field.advanced(by: MemoryLayout<attribute_set_t>.size)

                                var namePtr: UnsafePointer<CChar>? = nil
                                var dev: dev_t = item.rootDev
                                var objType: fsobj_type_t = 0
                                var flags: UInt32 = 0
                                var fileID: UInt64 = 0
                                var mountStatus: UInt32 = 0
                                var linkCount: UInt32 = 1
                                var totalSz: off_t = 0
                                var allocSz: off_t = 0
                                var entryValid = true

                                if (ret.commonattr & cmnName) != 0 {
                                    guard MemoryLayout<attrreference_t>.size <= field.distance(to: entryEnd) else { break }
                                    let nr = field.loadUnaligned(as: attrreference_t.self)
                                    let offset = Int(nr.attr_dataoffset)
                                    let length = Int(nr.attr_length)
                                    if offset >= 0,
                                       length > 0,
                                       offset <= field.distance(to: entryEnd) {
                                        let nameStart = field.advanced(by: offset)
                                        if length <= nameStart.distance(to: entryEnd),
                                           memchr(nameStart, 0, length) != nil {
                                            namePtr = nameStart.assumingMemoryBound(to: CChar.self)
                                        } else {
                                            entryValid = false
                                        }
                                    } else {
                                        entryValid = false
                                    }
                                    field = field.advanced(by: MemoryLayout<attrreference_t>.size)
                                }
                                if entryValid, (ret.commonattr & cmnDev) != 0 {
                                    guard MemoryLayout<dev_t>.size <= field.distance(to: entryEnd) else { break }
                                    dev = field.loadUnaligned(as: dev_t.self)
                                    field = field.advanced(by: MemoryLayout<dev_t>.size)
                                }
                                if entryValid, (ret.commonattr & cmnObjType) != 0 {
                                    guard MemoryLayout<fsobj_type_t>.size <= field.distance(to: entryEnd) else { break }
                                    objType = field.loadUnaligned(as: fsobj_type_t.self)
                                    field = field.advanced(by: MemoryLayout<fsobj_type_t>.size)
                                }
                                if entryValid, (ret.commonattr & cmnFlags) != 0 {
                                    guard MemoryLayout<UInt32>.size <= field.distance(to: entryEnd) else { break }
                                    flags = field.loadUnaligned(as: UInt32.self)
                                    field = field.advanced(by: MemoryLayout<UInt32>.size)
                                }
                                if entryValid, (ret.commonattr & cmnFileID) != 0 {
                                    guard MemoryLayout<UInt64>.size <= field.distance(to: entryEnd) else { break }
                                    fileID = field.loadUnaligned(as: UInt64.self)
                                    field = field.advanced(by: MemoryLayout<UInt64>.size)
                                }
                                if entryValid, (ret.dirattr & dirMountStatus) != 0 {
                                    guard MemoryLayout<UInt32>.size <= field.distance(to: entryEnd) else { break }
                                    mountStatus = field.loadUnaligned(as: UInt32.self)
                                    field = field.advanced(by: MemoryLayout<UInt32>.size)
                                }
                                if entryValid, (ret.fileattr & fileLinkCount) != 0 {
                                    guard MemoryLayout<UInt32>.size <= field.distance(to: entryEnd) else { break }
                                    linkCount = field.loadUnaligned(as: UInt32.self)
                                    field = field.advanced(by: MemoryLayout<UInt32>.size)
                                }
                                if entryValid, (ret.fileattr & fileTotalSize) != 0 {
                                    guard MemoryLayout<off_t>.size <= field.distance(to: entryEnd) else { break }
                                    totalSz = field.loadUnaligned(as: off_t.self)
                                    field = field.advanced(by: MemoryLayout<off_t>.size)
                                }
                                if entryValid, (ret.fileattr & fileAllocSize) != 0 {
                                    guard MemoryLayout<off_t>.size <= field.distance(to: entryEnd) else { break }
                                    allocSz = field.loadUnaligned(as: off_t.self)
                                    field = field.advanced(by: MemoryLayout<off_t>.size)
                                }

                                if entryValid, let np = namePtr {
                                    let c0 = np[0]
                                    let isEmptyOrDot = (c0 == 0) || ((c0 == 46) && (np[1] == 0 || (np[1] == 46 && np[2] == 0)))
                                    if !isEmptyOrDot {
                                        if objType == VREG.rawValue {
                                            if dev == item.rootDev {
                                                fileCount += 1
                                                let sz = allocatedFileSize(allocSize: allocSz, totalSize: totalSz, flags: flags)
                                                if sz > 0 {
                                                    let shouldCount = linkCount <= 1 || fileID == 0 || hardlinks.claimIfFirst(dev: dev, fileID: fileID)
                                                    if shouldCount {
                                                        directBytes += sz
                                                        if keepDetails || sz >= largeFileThreshold {
                                                            let name = String(cString: np)
                                                            let full = hasSlash ? "\(item.path)\(name)" : "\(item.path)/\(name)"
                                                            let rec = DiskTreeIndex.FileRecord(name: name, path: full, size: sz)
                                                            if keepDetails {
                                                                directFiles.append(rec)
                                                            }
                                                            if sz >= largeFileThreshold {
                                                                foundLarge.append(rec)
                                                            }
                                                        }
                                                    }
                                                }
                                            }
                                        } else if objType == VDIR.rawValue {
                                            if dev == item.rootDev
                                                && (flags & (sfDataless | sfFirmlink)) == 0
                                                && (mountStatus & (dirMntPoint | dirMntTrigger)) == 0
                                                && item.depth < maxWalkDepth {
                                                let name = String(cString: np)
                                                let full = hasSlash ? "\(item.path)\(name)" : "\(item.path)/\(name)"
                                                if keepDetails {
                                                    directSubdirs.append((name: name, path: full))
                                                }
                                                nextWork.append(TreeWorkItem(
                                                    path: full,
                                                    depth: item.depth + 1,
                                                    trackedAncestorPath: keepDetails ? full : nextTracked,
                                                    rootDev: item.rootDev
                                                ))
                                            }
                                        }
                                    }
                                }

                                ptr = entryEnd
                            }
                        }
                        close(fd)

                        if cancelledDuringDir || cancellation?.isCancelled == true {
                            queue.wakeAll()
                        } else {
                            index.recordDirectoryBatch(
                                dirPath: item.path,
                                depth: item.depth,
                                trackedAncestorPath: item.trackedAncestorPath,
                                directBytes: directBytes,
                                fileCount: fileCount,
                                directSubdirs: directSubdirs,
                                directFiles: directFiles,
                                foundLargeFiles: foundLarge
                            )

                            if !nextWork.isEmpty {
                                queue.push(nextWork)
                            }
                        }

                        // Release worker scratch buffers that grew past normal size on a large directory
                        nextWork.removeAll(keepingCapacity: nextWork.capacity <= 512)
                        directSubdirs.removeAll(keepingCapacity: directSubdirs.capacity <= 512)
                        directFiles.removeAll(keepingCapacity: directFiles.capacity <= 512)
                        foundLarge.removeAll(keepingCapacity: foundLarge.capacity <= 512)
                    }

                    queue.finishOne()
                }
            }
        }

        group.wait()
        progressTimer?.cancel()
    }
}
