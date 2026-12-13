import Foundation
import CoreGraphics

final class AnalyzeService: @unchecked Sendable {
    /// Whole Disk view: builds root sidebar items (`Users/<me>`, `Library`, `Applications`, `opt/homebrew`, `tmp`)
    /// AND expanded treemap entries (expanding Home's top folders like `~/Library`, `~/.t3`, etc. so Whole Disk
    /// never collapses into a single giant `Users` rectangle).
    func analyzeWholeDisk() async -> (sidebarEntries: [AnalyzeEntry], treemapEntries: [AnalyzeEntry]) {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        // Scan Home + key system roots in parallel without double-scanning /Users or walking /System
        async let homeEntriesTask = analyze(path: home)
        async let appsSizeTask = Task.detached(priority: .userInitiated) { ShellRunner.deepSize(atPath: "/Applications") }.value
        async let libSizeTask = Task.detached(priority: .userInitiated) { ShellRunner.deepSize(atPath: "/Library") }.value
        async let brewSizeTask = Task.detached(priority: .userInitiated) { ShellRunner.deepSize(atPath: "/opt/homebrew") }.value
        async let tmpSizeTask = Task.detached(priority: .userInitiated) { ShellRunner.deepSize(atPath: "/tmp") }.value

        let homeEntries = await homeEntriesTask
        let appsSize = await appsSizeTask
        let libSize = await libSizeTask
        let brewSize = await brewSizeTask
        let tmpSize = await tmpSizeTask

        let homeTotal = homeEntries.reduce(0) { $0 + $1.size }
        let userName = (home as NSString).lastPathComponent
        let shortHomeName = userName.count > 9
            ? "Users/...\(userName.suffix(6))"
            : "Users/\(userName)"

        var sidebar: [AnalyzeEntry] = []
        if homeTotal > 0 {
            sidebar.append(AnalyzeEntry(scanStatus: "complete", name: shortHomeName, path: home, size: homeTotal, isDir: true))
        }
        let extraRoots: [(String, String, Int64)] = [
            ("Library", "/Library", libSize),
            ("Applications", "/Applications", appsSize),
            ("opt/homebrew", "/opt/homebrew", brewSize),
            ("tmp", "/tmp", tmpSize)
        ]
        for (label, path, sz) in extraRoots where sz > 50_000_000 {
            sidebar.append(AnalyzeEntry(scanStatus: "complete", name: label, path: path, size: sz, isDir: true))
        }
        sidebar.sort { $0.size > $1.size }

        // Expanded treemap: prefix Home children with `~/` + include non-Users top folders
        var treemap: [AnalyzeEntry] = homeEntries.map {
            AnalyzeEntry(scanStatus: $0.scanStatus, name: "~/\($0.name)", path: $0.path, size: $0.size, isDir: $0.isDir)
        }
        for (label, path, sz) in extraRoots where sz > 1_000_000_000 {
            treemap.append(AnalyzeEntry(scanStatus: "complete", name: label, path: path, size: sz, isDir: true))
        }
        treemap.sort { $0.size > $1.size }

        return (sidebar, treemap)
    }

    func scanLargestFiles(in path: String, limit: Int = 30) async -> [AnalyzeEntry] {
        await Task.detached(priority: .utility) {
            Self.collectLargestFilesSync(in: path, limit: limit)
        }.value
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

    func analyze(path: String) async -> [AnalyzeEntry] {
        // Prefer open-source `mo analyze --json` (fast Go parallel disk scanner)
        if let mo = ShellRunner.moPath {
            let res = await ShellRunner.run(
                executable: mo,
                arguments: ["analyze", "--json", path],
                timeoutSeconds: 60
            )
            if res.exitCode == 0, let data = res.stdout.data(using: .utf8) {
                if let payload = try? JSONDecoder().decode(AnalyzePayload.self, from: data),
                   let entries = payload.entries, !entries.isEmpty {
                    return entries.filter { $0.size > 0 }.sorted { $0.size > $1.size }
                }
            }
        }

        // Fast native Swift fallback
        return await Task.detached(priority: .userInitiated) {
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
