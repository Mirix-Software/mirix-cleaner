import Foundation
import CoreGraphics

struct AnalyzeFolderResult: Sendable {
    let entries: [AnalyzeEntry]
    let largeFiles: [AnalyzeEntry]
    let totalSize: Int64
}

final class AnalyzeService: @unchecked Sendable {
    /// Whole Disk view powered by `mo analyze --json` (overview + Home Go scan + `/opt/homebrew`),
    /// returning root sidebar items, expanded treemap entries, and Mole's top largest files in one pass.
    func analyzeWholeDisk() async -> (sidebarEntries: [AnalyzeEntry], treemapEntries: [AnalyzeEntry], largeFiles: [AnalyzeEntry]) {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let fm = FileManager.default

        async let overviewTask = runMoAnalyzePayload(path: nil)
        async let homeResultTask = analyzeFolder(path: home)
        async let brewResultTask: AnalyzePayload? = fm.fileExists(atPath: "/opt/homebrew")
            ? runMoAnalyzePayload(path: "/opt/homebrew")
            : nil

        let overview = await overviewTask
        let homeResult = await homeResultTask
        let brewPayload = await brewResultTask

        let homeTotal = homeResult.totalSize > 0
            ? homeResult.totalSize
            : homeResult.entries.reduce(0) { $0 + $1.size }
        let userName = (home as NSString).lastPathComponent
        let shortHomeName = userName.count > 9
            ? "Users/...\(userName.suffix(6))"
            : "Users/\(userName)"

        var sidebar: [AnalyzeEntry] = []
        if homeTotal > 0 {
            sidebar.append(AnalyzeEntry(scanStatus: "complete", name: shortHomeName, path: home, size: homeTotal, isDir: true))
        }

        // Pull /Library and /Applications from `mo analyze --json` overview (never duplicating Home or User Library).
        var extraRoots: [(String, String, Int64)] = []
        if let overviewEntries = overview?.entries {
            for entry in overviewEntries where entry.insight != true {
                if entry.path == "/Library" {
                    extraRoots.append(("Library", "/Library", entry.size))
                } else if entry.path == "/Applications" {
                    extraRoots.append(("Applications", "/Applications", entry.size))
                }
            }
        } else {
            // Native fallback only when `mo` is unavailable
            async let appsSizeTask = Task.detached(priority: .utility) { ShellRunner.deepSize(atPath: "/Applications") }.value
            async let libSizeTask = Task.detached(priority: .utility) { ShellRunner.deepSize(atPath: "/Library") }.value
            extraRoots.append(("Library", "/Library", await libSizeTask))
            extraRoots.append(("Applications", "/Applications", await appsSizeTask))
        }

        if let brewSize = brewPayload?.totalSize ?? brewPayload?.entries?.reduce(0, { $0 + $1.size }), brewSize > 0 {
            extraRoots.append(("opt/homebrew", "/opt/homebrew", brewSize))
        } else if fm.fileExists(atPath: "/opt/homebrew") {
            let brewSize = await Task.detached(priority: .utility) { ShellRunner.deepSize(atPath: "/opt/homebrew") }.value
            extraRoots.append(("opt/homebrew", "/opt/homebrew", brewSize))
        }

        for (label, path, sz) in extraRoots where sz > 50_000_000 {
            sidebar.append(AnalyzeEntry(scanStatus: "complete", name: label, path: path, size: sz, isDir: true))
        }
        sidebar.sort { $0.size > $1.size }

        // Expanded treemap: prefix Home children with `~/` + include major non-Home roots
        var treemap: [AnalyzeEntry] = homeResult.entries.map {
            AnalyzeEntry(scanStatus: $0.scanStatus, name: "~/\($0.name)", path: $0.path, size: $0.size, isDir: $0.isDir)
        }
        for (label, path, sz) in extraRoots where sz > 1_000_000_000 {
            treemap.append(AnalyzeEntry(scanStatus: "complete", name: label, path: path, size: sz, isDir: true))
        }
        treemap.sort { $0.size > $1.size }

        return (sidebar, treemap, homeResult.largeFiles)
    }

    private static func collectLargestFilesSync(in path: String, limit: Int) -> [AnalyzeEntry] {
        let fm = FileManager.default
        let target = path == "/" ? fm.homeDirectoryForCurrentUser.path : path
        let url = URL(fileURLWithPath: target)
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .totalFileAllocatedSizeKey, .fileSizeKey]
        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: keys,
            options: [.skipsPackageDescendants],
            errorHandler: { _, _ in true }
        ) else { return [] }

        var top: [AnalyzeEntry] = []
        var visited = 0
        let minBytes: Int64 = 20_000_000 // >= 20 MB

        for case let fileURL as URL in enumerator {
            visited += 1
            if visited > 120_000 { break }
            guard let rv = try? fileURL.resourceValues(forKeys: Set(keys)) else { continue }
            if rv.isSymbolicLink == true || rv.isRegularFile != true { continue }
            let size = Int64(rv.totalFileAllocatedSize ?? rv.fileSize ?? 0)
            if size >= minBytes {
                top.append(AnalyzeEntry(
                    scanStatus: "complete",
                    name: fileURL.lastPathComponent,
                    path: fileURL.path,
                    size: size,
                    isDir: false
                ))
            }
        }
        return Array(top.sorted { $0.size > $1.size }.prefix(limit))
    }

    /// Scans a directory via bundled `mo analyze --json <path>` (Go parallel scanner), returning both
    /// folder entries and top largest files from a single pass.
    func analyzeFolder(path: String) async -> AnalyzeFolderResult {
        if let payload = await runMoAnalyzePayload(path: path),
           let rawEntries = payload.entries, !rawEntries.isEmpty {
            let entries = rawEntries.filter { $0.size > 0 }.sorted { $0.size > $1.size }
            let largeFiles: [AnalyzeEntry] = (payload.largeFiles ?? [])
                .filter { $0.size > 0 }
                .sorted { $0.size > $1.size }
                .map { AnalyzeEntry(scanStatus: "complete", name: $0.name, path: $0.path, size: $0.size, isDir: false) }
            let total = payload.totalSize ?? entries.reduce(0) { $0 + $1.size }
            return AnalyzeFolderResult(entries: entries, largeFiles: largeFiles, totalSize: total)
        }

        // Fast native Swift fallback only when `mo` is unavailable
        let fallbackEntries: [AnalyzeEntry] = await Task.detached(priority: .utility) {
            let fm = FileManager.default
            guard let names = try? fm.contentsOfDirectory(atPath: path) else { return [] }
            var entries: [AnalyzeEntry] = []
            for name in names {
                let full = path == "/" ? "/\(name)" : "\(path)/\(name)"
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: full, isDirectory: &isDir) else { continue }
                let size = ShellRunner.itemSize(atPath: full)
                if size > 0 {
                    entries.append(AnalyzeEntry(
                        scanStatus: "complete",
                        name: name,
                        path: full,
                        size: size,
                        isDir: isDir.boolValue
                    ))
                }
            }
            return entries.sorted { $0.size > $1.size }
        }.value
        let fallbackLarge = await Task.detached(priority: .utility) {
            Self.collectLargestFilesSync(in: path, limit: 30)
        }.value
        return AnalyzeFolderResult(
            entries: fallbackEntries,
            largeFiles: fallbackLarge,
            totalSize: fallbackEntries.reduce(0) { $0 + $1.size }
        )
    }

    private func runMoAnalyzePayload(path: String?) async -> AnalyzePayload? {
        guard let mo = ShellRunner.moPath else { return nil }
        var args = ["analyze", "--json"]
        if let path {
            args.append(path)
        }
        let res = await ShellRunner.run(
            executable: mo,
            arguments: args,
            timeoutSeconds: 60
        )
        guard res.exitCode == 0, let data = res.stdout.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(AnalyzePayload.self, from: data)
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
