import AppKit
import SwiftUI

/// Checks for the native Status processes table, live-scroll deferral, cell reuse, icon cache, and lazy badge popovers.
@MainActor
enum StatusTableChecks {
    static func run() async {
        lazyBadgePill()
        await prewarmedSmallIcons()
        await tableReuseDeferralAndTeardown()
        wideColumnAlignment()
    }

    private static func lazyBadgePill() {
        var evaluations = 0
        let window = NSWindow(
            contentRect: NSRect(x: -20_000, y: -20_000, width: 300, height: 100),
            styleMask: [],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        let pill = ClickableBadgePill(
            text: "Test",
            rows: {
                evaluations += 1
                return [MetricPopoverRow(label: "A", value: "1")]
            }()
        )
        let host = NSHostingView(rootView: pill.frame(width: 120, height: 40))
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        check("status: ClickableBadgePill does not build popover rows while closed", evaluations == 0, "\(evaluations)")
        window.contentView = nil
    }

    private static func prewarmedSmallIcons() async {
        let samples = [
            ProcessMetric(pid: 999_001, ppid: 1, name: "Finder", command: "Finder", cpu: 0.5, memory: 0, memoryBytes: 50_000_000),
            ProcessMetric(pid: 999_002, ppid: 1, name: "Safari", command: "Safari", cpu: 1.0, memory: 0, memoryBytes: 100_000_000),
            ProcessMetric(pid: 999_003, ppid: 1, name: "nonexistent_daemon_xyz_1", command: "nonexistent_daemon_xyz_1", cpu: 0.0, memory: 0, memoryBytes: 20_000_000),
            ProcessMetric(pid: 999_004, ppid: 1, name: "nonexistent_daemon_xyz_2", command: "nonexistent_daemon_xyz_2", cpu: 0.0, memory: 0, memoryBytes: 20_000_000)
        ]
        let icons = await Task.detached(priority: .utility) {
            StatusService.prewarmSmallProcessIcons(for: samples)
        }.value
        check("status: prewarmSmallProcessIcons returns an icon for every process", icons.count == samples.count, "\(icons.count)")
        let expectedPx = Int((StatusService.processRowIconPointSize * 2).rounded())
        check(
            "status: prewarmed icons are pre-rasterized to 38x38 px",
            icons.values.allSatisfy { $0.width == expectedPx && $0.height == expectedPx },
            "\(icons.values.map { "\($0.width)x\($0.height)" })"
        )
        let d1 = icons["999003|nonexistent_daemon_xyz_1"]
        let d2 = icons["999004|nonexistent_daemon_xyz_2"]
        check("status: unknown daemons share the cached gear CGImage", d1 != nil && d1 === d2)
    }

    private static func makeProcesses(count: Int, pidOffset: Int = 10_000) -> [ProcessMetric] {
        (0..<count).map { i in
            ProcessMetric(
                pid: pidOffset + i,
                ppid: 1,
                name: "proc_\(i)",
                secondaryName: i % 5 == 0 ? "helper" : nil,
                command: "proc_\(i)",
                cpu: Double(i % 120),
                memory: 0,
                memoryBytes: Int64((count - i) * 10_000_000),
                childCount: 1,
                powerImpact: i % 3 == 0 ? nil : Double(i % 30)
            )
        }
    }

    private static func findScrollView(in view: NSView) -> NSScrollView? {
        if let sv = view as? NSScrollView { return sv }
        for sub in view.subviews {
            if let found = findScrollView(in: sub) { return found }
        }
        return nil
    }

    private static func tableReuseDeferralAndTeardown() async {
        let state = AppState()
        state.selectedTab = .status
        state.liveProcesses = makeProcesses(count: 150)
        state.groupedProcessCount = 150

        weak var weakTable: ProcessNSTableView?
        let window = NSWindow(
            contentRect: NSRect(x: -20_000, y: -20_000, width: 1101, height: 800),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false

        autoreleasepool {
            let host = NSHostingView(rootView: StatusView(state: state).frame(width: 1101, height: 800))
            window.contentView = host
            host.layoutSubtreeIfNeeded()

            guard let sv = findScrollView(in: host), let tv = sv.documentView as? ProcessNSTableView else {
                check("status: StatusView mounts ProcessNSTableView", false)
                window.contentView = nil
                return
            }
            weakTable = tv
            check("status: ProcessNSTableView renders all 150 rows", tv.numberOfRows == 150, "\(tv.numberOfRows)")
            check("status: ProcessNSTableView disables window drag on mouseDown", !tv.mouseDownCanMoveWindow && !sv.mouseDownCanMoveWindow)

            // Verify cell reuse: materialized row views must be bounded far below total 150 rows
            var visibleCount = 0
            tv.enumerateAvailableRowViews { _, _ in visibleCount += 1 }
            check("status: ProcessNSTableView reuses visible row pool", visibleCount > 0 && visibleCount < 40, "\(visibleCount)")

            // Verify live-scroll defers background 3s refreshes until scroll ends
            NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: sv)
            state.liveProcesses = makeProcesses(count: 155, pidOffset: 20_000)
            host.layoutSubtreeIfNeeded()
            check("status: background refresh is deferred during live scroll", tv.numberOfRows == 150, "\(tv.numberOfRows)")

            // Explicit user sort/search interaction applies immediately even during live scroll
            state.processSearchText = "proc_10"
            host.layoutSubtreeIfNeeded()
            check("status: explicit user search applies immediately", tv.numberOfRows < 150 && tv.numberOfRows > 0, "\(tv.numberOfRows)")

            // End live scroll and verify deferred background update flushes cleanly
            state.processSearchText = ""
            host.layoutSubtreeIfNeeded()
            NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: sv)
            state.liveProcesses = makeProcesses(count: 142, pidOffset: 30_000)
            host.layoutSubtreeIfNeeded()
            check("status: second background refresh stays deferred while scrolling", tv.numberOfRows == 155, "\(tv.numberOfRows)")
            NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: sv)
            check("status: deferred refresh flushes when live scroll ends", tv.numberOfRows == 142, "\(tv.numberOfRows)")

            window.contentView = nil
        }

        try? await Task.sleep(for: .milliseconds(20))
        check("status: ProcessNSTableView deallocates cleanly after dismantle", weakTable == nil)
    }

    private static func wideColumnAlignment() {
        let state = AppState()
        state.selectedTab = .status
        state.liveProcesses = makeProcesses(count: 20)
        state.groupedProcessCount = 20

        let window = NSWindow(
            contentRect: NSRect(x: -20_000, y: -20_000, width: 1680, height: 900),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: StatusView(state: state).frame(width: 1680, height: 900))
        window.contentView = host
        host.layoutSubtreeIfNeeded()

        if let sv = findScrollView(in: host), let tv = sv.documentView as? ProcessNSTableView, let col = tv.tableColumns.first {
            check("status: table column stretches past 1000pt on wide displays", col.width > 1500 && col.maxWidth >= 10_000, "width=\(col.width) max=\(col.maxWidth)")
        } else {
            check("status: table column stretches past 1000pt on wide displays", false, "table not found")
        }
        window.contentView = nil
    }
}
