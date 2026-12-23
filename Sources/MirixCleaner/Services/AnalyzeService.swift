import Foundation
import CoreGraphics
import os

final class AnalyzeService: @unchecked Sendable {
    private static let maxTreeDepth = 3
    private static let maxCachedFolderIndexes = 3
    private static let progressIntervalMs = 150

    private struct ScannerState {
        var treeIndex = DiskTreeIndex(maxTreeDepth: maxTreeDepth)
        var wholeDiskScanned = false
        var folderIndexes: [String: DiskTreeIndex] = [:]
        var folderIndexOrder: [String] = []
        var wholeDiskCancellation: DiskScanCancellation? = nil
        var wholeDiskScanID: UInt64 = 0
        var activeWholeDiskIndex: DiskTreeIndex? = nil
        var folderCancellation: DiskScanCancellation? = nil
        var folderScanID: UInt64 = 0
        var activeFolderIndex: DiskTreeIndex? = nil
    }

    private let stateLock = OSAllocatedUnfairLock(initialState: ScannerState())

    private func wholeDiskScanConfig() -> (home: String, roots: [String], extraRoots: [(label: String, path: String)]) {
        let fm = FileManager.default
        let home = DiskTreeIndex.normalize(fm.homeDirectoryForCurrentUser.path)

        // Push order is reversed in `FastDiskScanner.scanRoots`, so fast roots sit on top of the stack
        // and populate immediately while `home` expands in parallel across worker threads.
        var roots: [String] = ["/Applications", "/private/tmp"]
        var extraRoots: [(label: String, path: String)] = [
            ("Library", "/Library"),
            ("Applications", "/Applications"),
            ("tmp", "/private/tmp")
        ]
        if fm.fileExists(atPath: "/opt/homebrew") {
            roots.append("/opt/homebrew")
            extraRoots.append(("opt/homebrew", "/opt/homebrew"))
        }
        roots.append("/Library")
        roots.append(home)
        return (home, roots, extraRoots)
    }

    /// Whole Disk view powered natively by `FastDiskScanner` (`getattrlistbulk(2)`) and an in-memory
    /// `DiskTreeIndex`, streaming live snapshots every 150 ms while scanning and returning in <1 ms once cached.
    func analyzeWholeDisk(
        forceRefresh: Bool = false,
        onProgress: @escaping @Sendable (DiskWholeOverviewSnapshot) -> Void = { _ in }
    ) async -> DiskWholeOverviewSnapshot {
        let (home, roots, extraRoots) = wholeDiskScanConfig()

        if !forceRefresh {
            let cachedIndex: DiskTreeIndex? = stateLock.withLock {
                $0.wholeDiskScanned ? $0.treeIndex : nil
            }
            if let cachedIndex {
                return cachedIndex.wholeDiskSnapshot(
                    homePath: home,
                    extraRoots: extraRoots,
                    isComplete: true
                )
            }
        }

        let (scanID, cancellation, targetIndex) = stateLock.withLock { state -> (UInt64, DiskScanCancellation, DiskTreeIndex) in
            state.wholeDiskCancellation?.cancel()
            state.wholeDiskScanID &+= 1
            let id = state.wholeDiskScanID
            let cancel = DiskScanCancellation()
            let freshIndex = DiskTreeIndex(maxTreeDepth: Self.maxTreeDepth)
            state.wholeDiskCancellation = cancel
            state.activeWholeDiskIndex = freshIndex
            state.treeIndex = freshIndex
            state.wholeDiskScanned = false
            if forceRefresh {
                state.folderIndexes.removeAll(keepingCapacity: false)
                state.folderIndexOrder.removeAll(keepingCapacity: false)
            }
            return (id, cancel, freshIndex)
        }

        let emitLock = OSAllocatedUnfairLock(initialState: false)
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                DispatchQueue.global(qos: .userInitiated).async {
                    FastDiskScanner.scanRoots(
                        roots,
                        into: targetIndex,
                        maxTreeDepth: Self.maxTreeDepth,
                        cancellation: cancellation,
                        progressIntervalMs: Self.progressIntervalMs
                    ) {
                        emitLock.withLock { finished in
                            guard !finished, !cancellation.isCancelled else { return }
                            let snap = targetIndex.wholeDiskSnapshot(
                                homePath: home,
                                extraRoots: extraRoots,
                                isComplete: false
                            )
                            if !snap.sidebarEntries.isEmpty || !snap.treemapEntries.isEmpty {
                                onProgress(snap)
                            }
                        }
                    }
                    emitLock.withLock { $0 = true }
                    continuation.resume()
                }
            }
        } onCancel: {
            cancellation.cancel()
        }

        let wasCancelled = cancellation.isCancelled || Task.isCancelled
        stateLock.withLock { state in
            if state.wholeDiskScanID == scanID {
                state.wholeDiskCancellation = nil
                state.activeWholeDiskIndex = nil
                if !wasCancelled {
                    state.wholeDiskScanned = true
                    state.folderIndexes.removeAll(keepingCapacity: false)
                    state.folderIndexOrder.removeAll(keepingCapacity: false)
                }
            }
        }

        return targetIndex.wholeDiskSnapshot(
            homePath: home,
            extraRoots: extraRoots,
            isComplete: !wasCancelled
        )
    }

    /// Instant (<1 ms) lookup from the in-memory `DiskTreeIndex` (or a previously scanned folder index),
    /// falling back to a targeted parallel `FastDiskScanner` pass for deep, external, or force-refreshed folders.
    func analyzeFolder(
        path: String,
        forceRefresh: Bool = false,
        onProgress: @escaping @Sendable (DiskFolderViewSnapshot) -> Void = { _ in }
    ) async -> DiskFolderViewSnapshot {
        let normPath = DiskTreeIndex.normalize(path)
        var partialFromWholeDisk: DiskFolderViewSnapshot? = nil

        if !forceRefresh {
            if let cached = cachedFolderSnapshot(for: normPath) {
                return cached
            }
            if let partial = partialFolderSnapshotFromWholeDisk(for: normPath),
               !partial.entries.isEmpty || !partial.largeFiles.isEmpty {
                partialFromWholeDisk = partial
                onProgress(partial)
            }
        }

        let (scanID, cancellation, targetIndex) = stateLock.withLock { state -> (UInt64, DiskScanCancellation, DiskTreeIndex) in
            state.folderCancellation?.cancel()
            state.folderScanID &+= 1
            let id = state.folderScanID
            let cancel = DiskScanCancellation()
            let freshIndex = DiskTreeIndex(maxTreeDepth: Self.maxTreeDepth)
            state.folderCancellation = cancel
            state.activeFolderIndex = freshIndex
            if forceRefresh {
                let prefix = normPath == "/" ? "/" : normPath + "/"
                state.folderIndexes = state.folderIndexes.filter { key, _ in
                    key != normPath && !key.hasPrefix(prefix)
                }
                state.folderIndexOrder.removeAll { key in
                    key == normPath || key.hasPrefix(prefix)
                }
            }
            return (id, cancel, freshIndex)
        }

        let emitLock = OSAllocatedUnfairLock(initialState: false)
        let progressHandler: (@Sendable () -> Void)?
        if partialFromWholeDisk == nil {
            progressHandler = {
                emitLock.withLock { finished in
                    guard !finished, !cancellation.isCancelled else { return }
                    if let snap = targetIndex.folderSnapshot(for: normPath),
                       !snap.entries.isEmpty || !snap.largeFiles.isEmpty {
                        onProgress(snap)
                    }
                }
            }
        } else {
            progressHandler = nil
        }
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                DispatchQueue.global(qos: .userInitiated).async {
                    FastDiskScanner.scanRoots(
                        [normPath],
                        into: targetIndex,
                        maxTreeDepth: Self.maxTreeDepth,
                        cancellation: cancellation,
                        progressIntervalMs: Self.progressIntervalMs,
                        onProgress: progressHandler
                    )
                    emitLock.withLock { $0 = true }
                    continuation.resume()
                }
            }
        } onCancel: {
            cancellation.cancel()
        }

        let wasCancelled = cancellation.isCancelled || Task.isCancelled
        stateLock.withLock { state in
            if state.folderScanID == scanID {
                state.folderCancellation = nil
                state.activeFolderIndex = nil
                if !wasCancelled {
                    state.folderIndexes[normPath] = targetIndex
                    state.folderIndexOrder.removeAll { $0 == normPath }
                    state.folderIndexOrder.append(normPath)
                    while state.folderIndexOrder.count > Self.maxCachedFolderIndexes {
                        let oldest = state.folderIndexOrder.removeFirst()
                        state.folderIndexes.removeValue(forKey: oldest)
                    }
                }
            }
        }

        return targetIndex.folderSnapshot(for: normPath)
            ?? partialFromWholeDisk
            ?? DiskFolderViewSnapshot(entries: [], largeFiles: [], totalSize: 0)
    }

    func cancelActiveScan() {
        stateLock.withLock { state in
            state.wholeDiskCancellation?.cancel()
            state.wholeDiskCancellation = nil
            state.activeWholeDiskIndex = nil
            state.folderCancellation?.cancel()
            state.folderCancellation = nil
            state.activeFolderIndex = nil
        }
    }

    func cancelFolderScan() {
        stateLock.withLock { state in
            state.folderCancellation?.cancel()
            state.folderCancellation = nil
            state.activeFolderIndex = nil
        }
    }

    /// Releases heavy in-memory DiskTreeIndex graphs while keeping lightweight UI arrays intact.
    func releaseCachedTrees() {
        stateLock.withLock { state in
            guard state.wholeDiskCancellation == nil && state.folderCancellation == nil else { return }
            state.treeIndex = DiskTreeIndex(maxTreeDepth: Self.maxTreeDepth)
            state.folderIndexes.removeAll(keepingCapacity: false)
            state.folderIndexOrder.removeAll(keepingCapacity: false)
            state.wholeDiskScanned = false
        }
    }

    /// Updates cached in-memory tree sizes immediately after moving an item to Trash.
    func notifyEntryTrashed(path: String, size: Int64) {
        let indexes: [DiskTreeIndex] = stateLock.withLock { state in
            var list: [DiskTreeIndex] = [state.treeIndex]
            list.append(contentsOf: state.folderIndexes.values)
            if let activeWhole = state.activeWholeDiskIndex {
                list.append(activeWhole)
            }
            if let activeFolder = state.activeFolderIndex {
                list.append(activeFolder)
            }
            return list
        }

        var seen = Set<ObjectIdentifier>()
        for index in indexes where seen.insert(ObjectIdentifier(index)).inserted {
            index.removeEntry(atPath: path, fallbackSize: size)
        }
    }

    /// Instant (<1 ms) synchronous lookup for Whole Disk when a full scan already completed.
    func cachedWholeDiskSnapshot() -> DiskWholeOverviewSnapshot? {
        let (home, _, extraRoots) = wholeDiskScanConfig()
        let cachedIndex: DiskTreeIndex? = stateLock.withLock {
            $0.wholeDiskScanned ? $0.treeIndex : nil
        }
        return cachedIndex?.wholeDiskSnapshot(
            homePath: home,
            extraRoots: extraRoots,
            isComplete: true
        )
    }

    private func partialFolderSnapshotFromWholeDisk(for normPath: String) -> DiskFolderViewSnapshot? {
        let mainTree: DiskTreeIndex? = stateLock.withLock { state in
            state.wholeDiskScanned && state.activeWholeDiskIndex == nil ? state.treeIndex : nil
        }
        return mainTree?.folderSnapshot(for: normPath)
    }

    func cachedFolderSnapshot(for path: String) -> DiskFolderViewSnapshot? {
        let normPath = DiskTreeIndex.normalize(path)
        let (exactKey, exactFolder, enclosingFolders, mainTree) = stateLock.withLock { state -> (String?, DiskTreeIndex?, [(String, DiskTreeIndex)], DiskTreeIndex?) in
            let exact = state.folderIndexes[normPath]
            let enclosing = state.folderIndexes
                .filter { $0.key != normPath && normPath.hasPrefix($0.key == "/" ? "/" : $0.key + "/") }
                .sorted { $0.key.count > $1.key.count }
                .map { ($0.key, $0.value) }
            let main = (state.wholeDiskScanned && state.activeWholeDiskIndex == nil) ? state.treeIndex : nil
            return (exact != nil ? normPath : nil, exact, enclosing, main)
        }

        if let exactFolder, let snap = exactFolder.folderSnapshot(for: normPath) {
            if let exactKey {
                stateLock.withLock { state in
                    if state.folderIndexes[exactKey] != nil {
                        state.folderIndexOrder.removeAll { $0 == exactKey }
                        state.folderIndexOrder.append(exactKey)
                    }
                }
            }
            return snap
        }
        for (key, index) in enclosingFolders {
            if let snap = index.folderSnapshot(for: normPath), snap.isLargeFilesComplete {
                stateLock.withLock { state in
                    if state.folderIndexes[key] != nil {
                        state.folderIndexOrder.removeAll { $0 == key }
                        state.folderIndexOrder.append(key)
                    }
                }
                return snap
            }
        }
        if let mainTree, let snap = mainTree.folderSnapshot(for: normPath), snap.isLargeFilesComplete {
            return snap
        }
        return nil
    }

    func diskCapacity() -> (used: Int64, total: Int64) {
        let url = URL(fileURLWithPath: "/")
        if let values = try? url.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]),
           let total = values.volumeTotalCapacity {
            let avail = values.volumeAvailableCapacityForImportantUsage ?? 0
            return (max(0, Int64(total) - avail), Int64(total))
        }
        return (0, 0)
    }
}

/// Squarified Treemap layout algorithm matching the warm rounded-block Jupiter design.
enum SquarifiedTreemap {
    struct InputItem {
        let id: String
        let name: String
        let path: String?
        let size: Int64
        let isDir: Bool
        let isGroup: Bool
        let groupCount: Int
    }

    static func layout(entries: [AnalyzeEntry], in bounds: CGRect, gap: CGFloat = 6, maxTopTiles: Int = 11) -> [TreemapTile] {
        guard bounds.width > 10, bounds.height > 10, !entries.isEmpty else { return [] }
        let sorted = entries.filter { $0.size > 0 }.sorted { $0.size > $1.size }
        guard !sorted.isEmpty else { return [] }

        var items: [InputItem] = []
        if sorted.count > maxTopTiles {
            let top = sorted.prefix(maxTopTiles)
            let tail = sorted.dropFirst(maxTopTiles)
            for e in top {
                items.append(InputItem(id: e.path, name: e.name, path: e.path, size: e.size, isDir: e.isDir, isGroup: false, groupCount: 1))
            }
            let tailSize = tail.reduce(0) { $0 + $1.size }
            if tailSize > 0 {
                items.append(InputItem(
                    id: "__group_tail__",
                    name: "\(tail.count) items",
                    path: nil,
                    size: tailSize,
                    isDir: false,
                    isGroup: true,
                    groupCount: tail.count
                ))
            }
        } else {
            for e in sorted {
                items.append(InputItem(id: e.path, name: e.name, path: e.path, size: e.size, isDir: e.isDir, isGroup: false, groupCount: 1))
            }
        }

        let totalValue = Double(items.reduce(0) { $0 + $1.size })
        guard totalValue > 0 else { return [] }

        var tiles: [TreemapTile] = []
        var colorIdx = 0

        func slice(subset: [InputItem], rect: CGRect) {
            guard !subset.isEmpty, rect.width > 2, rect.height > 2 else { return }
            if subset.count == 1 {
                let it = subset[0]
                let insetRect = rect.insetBy(dx: gap / 2, dy: gap / 2)
                if insetRect.width > 2 && insetRect.height > 2 {
                    tiles.append(TreemapTile(
                        id: it.id,
                        name: it.name,
                        path: it.path,
                        size: it.size,
                        isDir: it.isDir,
                        isGroup: it.isGroup,
                        groupCount: it.groupCount,
                        rect: insetRect,
                        colorIndex: colorIdx
                    ))
                    colorIdx += 1
                }
                return
            }

            let sum = Double(subset.reduce(0) { $0 + $1.size })
            let horizontalSplit = rect.width >= rect.height
            let sideLength = Double(horizontalSplit ? rect.height : rect.width)
            let totalArea = Double(rect.width * rect.height)

            // Greedily build a row/column that minimizes worst aspect ratio
            var row: [InputItem] = []
            var rowSum: Double = 0
            var bestWorst = Double.greatestFiniteMagnitude
            var splitIdx = 1

            for (i, item) in subset.enumerated() {
                let candidateRow = row + [item]
                let candidateSum = rowSum + Double(item.size)
                let worst = worstAspectRatio(
                    row: candidateRow,
                    rowArea: totalArea * (candidateSum / sum),
                    side: sideLength
                )
                if i == 0 || worst <= bestWorst {
                    row = candidateRow
                    rowSum = candidateSum
                    bestWorst = worst
                    splitIdx = i + 1
                } else {
                    break
                }
            }

            let rowFraction = CGFloat(rowSum / sum)
            let rowRect: CGRect
            let remRect: CGRect

            if horizontalSplit {
                let rw = rect.width * rowFraction
                rowRect = CGRect(x: rect.minX, y: rect.minY, width: rw, height: rect.height)
                remRect = CGRect(x: rect.minX + rw, y: rect.minY, width: rect.width - rw, height: rect.height)
            } else {
                let rh = rect.height * rowFraction
                rowRect = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: rh)
                remRect = CGRect(x: rect.minX, y: rect.minY + rh, width: rect.width, height: rect.height - rh)
            }

            // Lay out items inside rowRect
            var cursor = horizontalSplit ? rowRect.minY : rowRect.minX
            for it in row {
                let frac = CGFloat(Double(it.size) / max(rowSum, 1))
                let raw: CGRect
                if horizontalSplit {
                    let h = rowRect.height * frac
                    raw = CGRect(x: rowRect.minX, y: cursor, width: rowRect.width, height: h)
                    cursor += h
                } else {
                    let w = rowRect.width * frac
                    raw = CGRect(x: cursor, y: rowRect.minY, width: w, height: rowRect.height)
                    cursor += w
                }
                let insetRect = raw.insetBy(dx: gap / 2, dy: gap / 2)
                if insetRect.width > 2 && insetRect.height > 2 {
                    tiles.append(TreemapTile(
                        id: it.id,
                        name: it.name,
                        path: it.path,
                        size: it.size,
                        isDir: it.isDir,
                        isGroup: it.isGroup,
                        groupCount: it.groupCount,
                        rect: insetRect,
                        colorIndex: colorIdx
                    ))
                    colorIdx += 1
                }
            }

            if splitIdx < subset.count {
                slice(subset: Array(subset[splitIdx...]), rect: remRect)
            }
        }

        slice(subset: items, rect: bounds)
        return tiles
    }

    private static func worstAspectRatio(row: [InputItem], rowArea: Double, side: Double) -> Double {
        guard side > 0, rowArea > 0, !row.isEmpty else { return .greatestFiniteMagnitude }
        let rowSum = Double(row.reduce(0) { $0 + $1.size })
        guard rowSum > 0 else { return .greatestFiniteMagnitude }
        let stripThickness = rowArea / side
        var worst: Double = 0
        for it in row {
            let itemArea = rowArea * (Double(it.size) / rowSum)
            let itemLength = itemArea / max(stripThickness, 0.001)
            let ratio = max(stripThickness / max(itemLength, 0.001), itemLength / max(stripThickness, 0.001))
            if ratio > worst { worst = ratio }
        }
        return worst
    }
}
