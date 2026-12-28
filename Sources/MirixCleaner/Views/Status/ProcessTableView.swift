import AppKit
import SwiftUI

/// High-frequency native AppKit table for live processes inside StatusView.
/// Reuses a fixed pool of visible cells, handles hover directly on layers without SwiftUI re-renders,
/// and defers background 3s refreshes while the user is actively scrolling.
struct ProcessTableView: NSViewRepresentable {
    let processes: [ProcessMetric]
    let pinnedNames: Set<String>
    let interactionRevision: Int
    let iconProvider: @MainActor (ProcessMetric) -> NSImage
    let onInspect: @MainActor (ProcessMetric) -> Void
    let onTogglePin: @MainActor (String) -> Void
    let onRevealInFinder: @MainActor (Int) -> Void
    let onTerminate: @MainActor (Int, Bool) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = ProcessTableScrollView()
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets = NSEdgeInsets(top: 4, left: 0, bottom: 4, right: 0)

        let tableView = ProcessNSTableView()
        tableView.backgroundColor = .clear
        tableView.headerView = nil
        tableView.rowHeight = 32
        tableView.intercellSpacing = .zero
        tableView.style = .plain
        tableView.selectionHighlightStyle = .none
        tableView.focusRingType = .none
        tableView.allowsEmptySelection = true
        tableView.allowsMultipleSelection = false
        tableView.usesAutomaticRowHeights = false
        tableView.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        tableView.gridStyleMask = []

        let column = NSTableColumn(identifier: ProcessRowCellView.columnID)
        column.minWidth = 200
        column.maxWidth = 10_000
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)

        let coordinator = context.coordinator
        tableView.dataSource = coordinator
        tableView.delegate = coordinator
        tableView.target = coordinator
        tableView.action = #selector(Coordinator.handleRowClick(_:))
        tableView.onHoverRow = { [weak coordinator] row in
            coordinator?.updateHover(row: row)
        }

        scrollView.documentView = tableView
        coordinator.attach(scrollView: scrollView, tableView: tableView)
        coordinator.applyIncoming(
            processes: processes,
            pinnedNames: pinnedNames,
            interactionRevision: interactionRevision,
            force: true
        )
        return scrollView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        coordinator.applyIncoming(
            processes: processes,
            pinnedNames: pinnedNames,
            interactionRevision: interactionRevision,
            force: false
        )
    }

    static func dismantleNSView(_ nsView: NSScrollView, coordinator: Coordinator) {
        coordinator.teardown()
    }

    // MARK: - Coordinator

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSPopoverDelegate {
        var parent: ProcessTableView
        weak var scrollView: NSScrollView?
        weak var tableView: ProcessNSTableView?

        private(set) var displayedProcesses: [ProcessMetric] = []
        private(set) var displayedPinnedNames: Set<String> = []
        private var lastInteractionRevision: Int = -1
        private var pendingUpdate: (processes: [ProcessMetric], pinnedNames: Set<String>)?
        private(set) var isLiveScrolling = false
        private var hoveredRow: Int = -1
        private(set) var openMenuPID: Int?
        private(set) var popover: NSPopover?
        private var popoverAnchorClipOriginY: CGFloat?
        private var scrollObservers: [NSObjectProtocol] = []

        init(parent: ProcessTableView) {
            self.parent = parent
        }

        func attach(scrollView: NSScrollView, tableView: ProcessNSTableView) {
            self.scrollView = scrollView
            self.tableView = tableView
            scrollView.contentView.postsBoundsChangedNotifications = true
            let nc = NotificationCenter.default
            scrollObservers = [
                nc.addObserver(forName: NSScrollView.willStartLiveScrollNotification, object: scrollView, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.handleLiveScrollStarted()
                    }
                },
                nc.addObserver(forName: NSScrollView.didEndLiveScrollNotification, object: scrollView, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.handleLiveScrollEnded()
                    }
                },
                nc.addObserver(forName: NSView.boundsDidChangeNotification, object: scrollView.contentView, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.handleClipBoundsChanged()
                    }
                }
            ]
        }

        func teardown() {
            for token in scrollObservers {
                NotificationCenter.default.removeObserver(token)
            }
            scrollObservers.removeAll()
            dismissPopoverImmediately()
            pendingUpdate = nil
            tableView?.onHoverRow = nil
            tableView?.dataSource = nil
            tableView?.delegate = nil
            tableView?.target = nil
            tableView?.action = nil
            tableView = nil
            scrollView = nil
        }

        deinit {
            for token in scrollObservers {
                NotificationCenter.default.removeObserver(token)
            }
        }

        func handleLiveScrollStarted() {
            isLiveScrolling = true
            dismissPopoverImmediately()
            if hoveredRow >= 0 {
                let previous = hoveredRow
                hoveredRow = -1
                refreshHighlight(at: previous)
            }
        }

        func handleLiveScrollEnded() {
            isLiveScrolling = false
            flushPendingUpdateIfReady()
            refreshHoverFromCurrentMouse()
        }

        private func handleClipBoundsChanged() {
            guard popover?.isShown == true,
                  let clipView = scrollView?.contentView,
                  let anchorOriginY = popoverAnchorClipOriginY,
                  abs(clipView.bounds.origin.y - anchorOriginY) > 0.5 else {
                return
            }
            dismissPopoverImmediately()
            flushPendingUpdateIfReady()
        }

        private func dismissPopoverImmediately() {
            guard let existing = popover else { return }
            let previousPID = openMenuPID
            existing.delegate = nil
            existing.animates = false
            existing.close()
            existing.contentViewController = nil
            popover = nil
            popoverAnchorClipOriginY = nil
            openMenuPID = nil
            refreshOpenMenuButtons(previousPID: previousPID, currentPID: nil)
        }

        private func flushPendingUpdateIfReady() {
            guard !isLiveScrolling, popover?.isShown != true, let pending = pendingUpdate else { return }
            pendingUpdate = nil
            commit(processes: pending.processes, pinnedNames: pending.pinnedNames)
        }

        func applyIncoming(
            processes: [ProcessMetric],
            pinnedNames: Set<String>,
            interactionRevision: Int,
            force: Bool
        ) {
            let isUserInteraction = interactionRevision != lastInteractionRevision
            lastInteractionRevision = interactionRevision

            if !force && !isUserInteraction && (isLiveScrolling || popover?.isShown == true) {
                pendingUpdate = (processes, pinnedNames)
                return
            }
            pendingUpdate = nil
            commit(processes: processes, pinnedNames: pinnedNames)
        }

        private func commit(processes: [ProcessMetric], pinnedNames: Set<String>) {
            guard let tableView else { return }
            let samePinned = pinnedNames == displayedPinnedNames
            if samePinned && Self.processesVisuallyEqual(displayedProcesses, processes) {
                return
            }

            let sameOrder = displayedProcesses.count == processes.count &&
                zip(displayedProcesses, processes).allSatisfy { ($0.pid ?? 0) == ($1.pid ?? 0) }

            displayedProcesses = processes
            displayedPinnedNames = pinnedNames

            if sameOrder {
                // Fast path: update only the ~12-16 visible rows in place with zero layout churn.
                tableView.enumerateAvailableRowViews { rowView, row in
                    guard row >= 0, row < processes.count,
                          let cell = rowView.view(atColumn: 0) as? ProcessRowCellView else { return }
                    self.configureCell(cell, for: processes[row], row: row)
                }
            } else {
                tableView.reloadData()
                if hoveredRow >= processes.count {
                    hoveredRow = -1
                }
            }
        }

        private static func processesVisuallyEqual(_ lhs: [ProcessMetric], _ rhs: [ProcessMetric]) -> Bool {
            guard lhs.count == rhs.count else { return false }
            for (a, b) in zip(lhs, rhs) {
                if a.pid != b.pid ||
                    a.name != b.name ||
                    a.secondaryName != b.secondaryName ||
                    a.memoryBytes != b.memoryBytes ||
                    a.cpu != b.cpu ||
                    a.powerImpact != b.powerImpact {
                    return false
                }
            }
            return true
        }

        // MARK: - NSTableViewDataSource / Delegate

        func numberOfRows(in tableView: NSTableView) -> Int {
            displayedProcesses.count
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard row >= 0, row < displayedProcesses.count else { return nil }
            let cell = (tableView.makeView(withIdentifier: ProcessRowCellView.reuseID, owner: nil) as? ProcessRowCellView) ?? {
                let created = ProcessRowCellView()
                created.identifier = ProcessRowCellView.reuseID
                return created
            }()
            configureCell(cell, for: displayedProcesses[row], row: row)
            return cell
        }

        private func configureCell(_ cell: ProcessRowCellView, for proc: ProcessMetric, row: Int) {
            let pid = proc.pid ?? 0
            let name = proc.name ?? "Unknown"
            let isPinned = displayedPinnedNames.contains(name)
            let isHovered = (row == hoveredRow)
            let isMenuOpen = (openMenuPID == pid && pid > 0)
            cell.configure(
                proc: proc,
                icon: parent.iconProvider(proc),
                isPinned: isPinned,
                isHovered: isHovered,
                isMenuOpen: isMenuOpen,
                onMenuTap: { [weak self, weak cell] button in
                    guard let self, let cell, let tableView = self.tableView else { return }
                    let currentRow = tableView.row(for: cell)
                    guard currentRow >= 0, currentRow < self.displayedProcesses.count else { return }
                    self.toggleMenu(for: self.displayedProcesses[currentRow], relativeTo: button)
                }
            )
        }

        // MARK: - Hover & Click

        func updateHover(row: Int) {
            guard !isLiveScrolling else { return }
            let clamped = (row >= 0 && row < displayedProcesses.count) ? row : -1
            guard clamped != hoveredRow else { return }
            let previous = hoveredRow
            hoveredRow = clamped
            refreshHighlight(at: previous)
            refreshHighlight(at: clamped)
        }

        private func refreshHoverFromCurrentMouse() {
            guard let tableView, let window = tableView.window else { return }
            let windowPt = window.mouseLocationOutsideOfEventStream
            let localPt = tableView.convert(windowPt, from: nil)
            if tableView.visibleRect.contains(localPt) {
                updateHover(row: tableView.row(at: localPt))
            } else {
                updateHover(row: -1)
            }
        }

        private func refreshHighlight(at row: Int) {
            guard let tableView, row >= 0, row < displayedProcesses.count,
                  let cell = tableView.view(atColumn: 0, row: row, makeIfNecessary: false) as? ProcessRowCellView else { return }
            let pid = displayedProcesses[row].pid ?? 0
            cell.setHoverState(isHovered: row == hoveredRow, isMenuOpen: openMenuPID == pid && pid > 0)
        }

        @objc func handleRowClick(_ sender: NSTableView) {
            let row = sender.clickedRow
            guard row >= 0, row < displayedProcesses.count else { return }
            let proc = displayedProcesses[row]
            if popover?.isShown == true {
                popover?.performClose(nil)
            }
            parent.onInspect(proc)
        }

        private func toggleMenu(for proc: ProcessMetric, relativeTo button: NSView) {
            let pid = proc.pid ?? 0
            let name = proc.name ?? "Unknown"
            let previousPID = openMenuPID

            if let existing = popover {
                if existing.isShown && previousPID == pid {
                    existing.performClose(nil)
                    return
                }
                dismissPopoverImmediately()
            }

            guard button.window != nil, !button.bounds.isEmpty else {
                flushPendingUpdateIfReady()
                return
            }

            let isPinned = displayedPinnedNames.contains(name)
            let pop = NSPopover()
            pop.behavior = .transient
            pop.animates = true
            pop.appearance = NSAppearance(named: .darkAqua)
            pop.delegate = self
            self.popover = pop

            let menuView = ProcessActionPopoverView(
                pid: pid,
                name: name,
                isPinned: isPinned,
                onDismiss: { [weak pop] in pop?.performClose(nil) },
                onTogglePin: { [weak self] in self?.parent.onTogglePin(name) },
                onInspect: { [weak self] in self?.parent.onInspect(proc) },
                onRevealInFinder: { [weak self] in self?.parent.onRevealInFinder(pid) },
                onTerminate: { [weak self] force in self?.parent.onTerminate(pid, force) }
            )
            let hosting = NSHostingController(rootView: menuView)
            hosting.view.wantsLayer = true
            hosting.view.layer?.backgroundColor = NSColor(srgbRed: 0x26 / 255.0, green: 0x22 / 255.0, blue: 0x18 / 255.0, alpha: 1).cgColor
            pop.contentViewController = hosting

            openMenuPID = pid
            popoverAnchorClipOriginY = scrollView?.contentView.bounds.origin.y
            refreshOpenMenuButtons(previousPID: previousPID, currentPID: pid)
            pop.show(relativeTo: button.bounds, of: button, preferredEdge: .maxY)
            if !pop.isShown {
                dismissPopoverImmediately()
                flushPendingUpdateIfReady()
            }
        }

        func popoverDidClose(_ notification: Notification) {
            guard (notification.object as? NSPopover) === self.popover else { return }
            let previousPID = openMenuPID
            popover?.delegate = nil
            popover?.contentViewController = nil
            popover = nil
            popoverAnchorClipOriginY = nil
            openMenuPID = nil
            refreshOpenMenuButtons(previousPID: previousPID, currentPID: nil)
            flushPendingUpdateIfReady()
        }

        private func refreshOpenMenuButtons(previousPID: Int?, currentPID: Int?) {
            guard let tableView else { return }
            tableView.enumerateAvailableRowViews { rowView, row in
                guard row >= 0, row < self.displayedProcesses.count,
                      let cell = rowView.view(atColumn: 0) as? ProcessRowCellView else { return }
                let pid = self.displayedProcesses[row].pid ?? 0
                if pid == previousPID || pid == currentPID {
                    cell.setHoverState(isHovered: row == self.hoveredRow, isMenuOpen: currentPID == pid && pid > 0)
                }
            }
        }
    }
}

// MARK: - Native AppKit Table & Cell

private final class ProcessTableScrollView: NSScrollView {
    override var mouseDownCanMoveWindow: Bool { false }
}

final class ProcessNSTableView: NSTableView {
    var onHoverRow: ((Int) -> Void)?
    private var hoverTrackingArea: NSTrackingArea?

    override var mouseDownCanMoveWindow: Bool { false }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = hoverTrackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        let local = convert(event.locationInWindow, from: nil)
        onHoverRow?(row(at: local))
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        onHoverRow?(-1)
    }
}

private final class ProcessEllipsisButton: NSButton {
    override var mouseDownCanMoveWindow: Bool { false }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .pointingHand)
    }
}

private final class ProcessRowCellView: NSTableCellView {
    static let columnID = NSUserInterfaceItemIdentifier("processMainColumn")
    static let reuseID = NSUserInterfaceItemIdentifier("processRowCell")

    private static let hoverBackgroundCG = NSColor.white.withAlphaComponent(0.045).cgColor
    private static let hotEdgeCG = NSColor(srgbRed: 0xD9 / 255.0, green: 0x5C / 255.0, blue: 0x57 / 255.0, alpha: 1).cgColor
    private static let warmEdgeCG = NSColor(srgbRed: 0xDF / 255.0, green: 0xAA / 255.0, blue: 0x52 / 255.0, alpha: 1).cgColor
    private static let activeEdgeCG = NSColor.white.withAlphaComponent(0.14).cgColor
    private static let idleEdgeCG = NSColor.white.withAlphaComponent(0.06).cgColor

    private static let hotBarCG = NSColor(srgbRed: 0xD9 / 255.0, green: 0x5C / 255.0, blue: 0x57 / 255.0, alpha: 1).cgColor
    private static let warmBarCG = NSColor(srgbRed: 0xCF / 255.0, green: 0xA2 / 255.0, blue: 0x63 / 255.0, alpha: 1).cgColor
    private static let normalBarCG = NSColor.white.withAlphaComponent(0.45).cgColor
    private static let trackBarCG = NSColor.white.withAlphaComponent(0.08).cgColor

    private static let hotTextColor = NSColor(srgbRed: 0xE5 / 255.0, green: 0x6A / 255.0, blue: 0x64 / 255.0, alpha: 1)
    private static let warmTextColor = NSColor(srgbRed: 0xE8 / 255.0, green: 0xA8 / 255.0, blue: 0x4C / 255.0, alpha: 1)
    private static let normalCPUTextColor = NSColor.white.withAlphaComponent(0.74)
    private static let normalPwrTextColor = NSColor.white.withAlphaComponent(0.68)
    private static let emptyPwrTextColor = NSColor.white.withAlphaComponent(0.38)
    private static let pinTintColor = NSColor(srgbRed: 0xE8 / 255.0, green: 0xB9 / 255.0, blue: 0x54 / 255.0, alpha: 0.85)
    private static let ellipsisActiveColor = NSColor.white.withAlphaComponent(0.85)
    private static let ellipsisIdleColor = NSColor.white.withAlphaComponent(0.44)

    private static let nameFont = NSFont.systemFont(ofSize: 13, weight: .semibold)
    private static let secondaryFont = NSFont.systemFont(ofSize: 11.5, weight: .regular)
    private static let monoRegularFont = NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .regular)
    private static let monoMediumFont = NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .medium)

    private static let flameSymbol: NSImage? = NSImage(systemSymbolName: "flame", accessibilityDescription: nil)?
        .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 10.5, weight: .medium))
    private static let pinSymbol: NSImage? = NSImage(systemSymbolName: "pin.fill", accessibilityDescription: nil)?
        .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 9.5, weight: .regular))
    private static let ellipsisSymbol: NSImage? = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: nil)?
        .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 12, weight: .regular))

    private let edgeView = NSView()
    private let iconView = NSImageView()
    private let titleStack = NSStackView()
    private let nameLabel = NSTextField(labelWithString: "")
    private let secondaryLabel = NSTextField(labelWithString: "")
    private let flameView = NSImageView()
    private let pinView = NSImageView()

    private let memLabel = NSTextField(labelWithString: "")
    private let barTrack = NSView()
    private let barFill = NSView()
    private let cpuLabel = NSTextField(labelWithString: "")
    private let pwrLabel = NSTextField(labelWithString: "")
    private let pidLabel = NSTextField(labelWithString: "")
    private let menuButton = ProcessEllipsisButton()

    private var barFillWidthConstraint: NSLayoutConstraint!
    private var onMenuTap: ((NSView) -> Void)?

    override var mouseDownCanMoveWindow: Bool { false }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true

        edgeView.wantsLayer = true
        edgeView.layer?.cornerRadius = 1.5

        iconView.wantsLayer = true
        iconView.layer?.cornerRadius = 4.5
        iconView.layer?.masksToBounds = true
        iconView.imageScaling = .scaleProportionallyUpOrDown

        nameLabel.font = Self.nameFont
        nameLabel.textColor = NSColor.white.withAlphaComponent(0.92)
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.maximumNumberOfLines = 1
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        secondaryLabel.font = Self.secondaryFont
        secondaryLabel.textColor = NSColor.white.withAlphaComponent(0.42)
        secondaryLabel.lineBreakMode = .byTruncatingTail
        secondaryLabel.maximumNumberOfLines = 1
        secondaryLabel.setContentCompressionResistancePriority(.fittingSizeCompression, for: .horizontal)

        flameView.image = Self.flameSymbol
        flameView.contentTintColor = Self.hotTextColor
        flameView.setContentHuggingPriority(.required, for: .horizontal)
        flameView.setContentCompressionResistancePriority(.required, for: .horizontal)

        pinView.image = Self.pinSymbol
        pinView.contentTintColor = Self.pinTintColor
        pinView.setContentHuggingPriority(.required, for: .horizontal)
        pinView.setContentCompressionResistancePriority(.required, for: .horizontal)

        titleStack.orientation = .horizontal
        titleStack.alignment = .centerY
        titleStack.spacing = 6
        titleStack.detachesHiddenViews = true
        titleStack.addArrangedSubview(nameLabel)
        titleStack.addArrangedSubview(secondaryLabel)
        titleStack.addArrangedSubview(flameView)
        titleStack.addArrangedSubview(pinView)

        memLabel.font = Self.monoRegularFont
        memLabel.textColor = NSColor.white.withAlphaComponent(0.76)
        memLabel.alignment = .right
        memLabel.maximumNumberOfLines = 1

        barTrack.wantsLayer = true
        barTrack.layer?.cornerRadius = 2.5
        barTrack.layer?.backgroundColor = Self.trackBarCG

        barFill.wantsLayer = true
        barFill.layer?.cornerRadius = 2.5
        barFill.translatesAutoresizingMaskIntoConstraints = false
        barTrack.addSubview(barFill)

        cpuLabel.font = Self.monoRegularFont
        cpuLabel.alignment = .right
        cpuLabel.maximumNumberOfLines = 1

        pwrLabel.font = Self.monoRegularFont
        pwrLabel.alignment = .right
        pwrLabel.maximumNumberOfLines = 1

        pidLabel.font = Self.monoRegularFont
        pidLabel.textColor = NSColor.white.withAlphaComponent(0.56)
        pidLabel.alignment = .right
        pidLabel.maximumNumberOfLines = 1

        menuButton.isBordered = false
        menuButton.title = ""
        menuButton.image = Self.ellipsisSymbol
        menuButton.imagePosition = .imageOnly
        menuButton.contentTintColor = Self.ellipsisIdleColor
        menuButton.target = self
        menuButton.action = #selector(menuButtonClicked)

        for view in [edgeView, iconView, titleStack, memLabel, barTrack, cpuLabel, pwrLabel, pidLabel, menuButton] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }

        barFillWidthConstraint = barFill.widthAnchor.constraint(equalToConstant: 0)

        NSLayoutConstraint.activate([
            edgeView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            edgeView.centerYAnchor.constraint(equalTo: centerYAnchor),
            edgeView.widthAnchor.constraint(equalToConstant: 2.5),
            edgeView.heightAnchor.constraint(equalToConstant: 15),

            iconView.leadingAnchor.constraint(equalTo: edgeView.trailingAnchor, constant: 10),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 19),
            iconView.heightAnchor.constraint(equalToConstant: 19),

            titleStack.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 10),
            titleStack.centerYAnchor.constraint(equalTo: centerYAnchor),
            titleStack.trailingAnchor.constraint(lessThanOrEqualTo: memLabel.leadingAnchor, constant: -12),

            menuButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            menuButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            menuButton.widthAnchor.constraint(equalToConstant: 24),
            menuButton.heightAnchor.constraint(equalToConstant: 20),

            pidLabel.trailingAnchor.constraint(equalTo: menuButton.leadingAnchor, constant: -12),
            pidLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            pidLabel.widthAnchor.constraint(equalToConstant: 64),

            pwrLabel.trailingAnchor.constraint(equalTo: pidLabel.leadingAnchor, constant: -12),
            pwrLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            pwrLabel.widthAnchor.constraint(equalToConstant: 60),

            cpuLabel.trailingAnchor.constraint(equalTo: pwrLabel.leadingAnchor, constant: -12),
            cpuLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            cpuLabel.widthAnchor.constraint(equalToConstant: 44),

            barTrack.trailingAnchor.constraint(equalTo: cpuLabel.leadingAnchor, constant: -8),
            barTrack.centerYAnchor.constraint(equalTo: centerYAnchor),
            barTrack.widthAnchor.constraint(equalToConstant: 48),
            barTrack.heightAnchor.constraint(equalToConstant: 5),

            barFill.leadingAnchor.constraint(equalTo: barTrack.leadingAnchor),
            barFill.topAnchor.constraint(equalTo: barTrack.topAnchor),
            barFill.bottomAnchor.constraint(equalTo: barTrack.bottomAnchor),
            barFillWidthConstraint,

            // 112pt CPU column = 48pt bar + 8pt spacing + 44pt text + 12pt leading slack; plus 12pt HStack gap = 24pt.
            memLabel.trailingAnchor.constraint(equalTo: barTrack.leadingAnchor, constant: -24),
            memLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            memLabel.widthAnchor.constraint(equalToConstant: 78)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    @objc private func menuButtonClicked() {
        onMenuTap?(menuButton)
    }

    func configure(
        proc: ProcessMetric,
        icon: NSImage,
        isPinned: Bool,
        isHovered: Bool,
        isMenuOpen: Bool,
        onMenuTap: @escaping (NSView) -> Void
    ) {
        self.onMenuTap = onMenuTap
        let pid = proc.pid ?? 0
        let name = proc.name ?? "Unknown"
        let cpu = proc.cpu ?? 0
        let pwr = proc.powerImpact
        let memBytes = proc.memoryBytes ?? 0

        let isHot = cpu >= 100.0
        let isHighPwr = (pwr ?? 0) >= 20.0
        let isWarm = !isHot && (cpu >= 30.0 || isHighPwr)

        edgeView.layer?.backgroundColor = isHot
            ? Self.hotEdgeCG
            : (isWarm ? Self.warmEdgeCG : (cpu >= 0.5 ? Self.activeEdgeCG : Self.idleEdgeCG))

        if iconView.image !== icon {
            iconView.image = icon
        }
        if nameLabel.stringValue != name {
            nameLabel.stringValue = name
        }
        if let sec = proc.secondaryName, !sec.isEmpty {
            if secondaryLabel.stringValue != sec { secondaryLabel.stringValue = sec }
            secondaryLabel.isHidden = false
        } else {
            secondaryLabel.isHidden = true
        }
        flameView.isHidden = !isHot
        pinView.isHidden = !isPinned

        let memText = ByteFormatter.formatMemoryShort(memBytes)
        if memLabel.stringValue != memText { memLabel.stringValue = memText }

        if cpu >= 0.1 {
            let width = 48.0 * min(1.0, max(0.06, cpu / 100.0))
            if barFillWidthConstraint.constant != width {
                barFillWidthConstraint.constant = width
            }
            barFill.layer?.backgroundColor = isHot ? Self.hotBarCG : (isWarm ? Self.warmBarCG : Self.normalBarCG)
            barFill.isHidden = false
        } else {
            barFill.isHidden = true
        }

        let cpuText = String(format: "%.1f", cpu)
        if cpuLabel.stringValue != cpuText { cpuLabel.stringValue = cpuText }
        cpuLabel.font = (isHot || isWarm) ? Self.monoMediumFont : Self.monoRegularFont
        cpuLabel.textColor = isHot ? Self.hotTextColor : (isWarm ? Self.warmTextColor : Self.normalCPUTextColor)

        if let p = pwr {
            let pwrText = String(format: "%.1f", p)
            if pwrLabel.stringValue != pwrText { pwrLabel.stringValue = pwrText }
            pwrLabel.font = isHighPwr ? Self.monoMediumFont : Self.monoRegularFont
            pwrLabel.textColor = isHighPwr ? Self.warmTextColor : Self.normalPwrTextColor
        } else {
            if pwrLabel.stringValue != "--" { pwrLabel.stringValue = "--" }
            pwrLabel.font = Self.monoRegularFont
            pwrLabel.textColor = Self.emptyPwrTextColor
        }

        let pidText = "\(pid)"
        if pidLabel.stringValue != pidText { pidLabel.stringValue = pidText }

        setHoverState(isHovered: isHovered, isMenuOpen: isMenuOpen)
    }

    func setHoverState(isHovered: Bool, isMenuOpen: Bool) {
        layer?.backgroundColor = isHovered ? Self.hoverBackgroundCG : nil
        menuButton.contentTintColor = (isHovered || isMenuOpen) ? Self.ellipsisActiveColor : Self.ellipsisIdleColor
    }
}

// MARK: - SwiftUI Popover Content (Exact Visual Parity)

private struct ProcessActionPopoverView: View {
    let pid: Int
    let name: String
    let isPinned: Bool
    let onDismiss: () -> Void
    let onTogglePin: () -> Void
    let onInspect: () -> Void
    let onRevealInFinder: () -> Void
    let onTerminate: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            popoverMenuItem(icon: isPinned ? "pin.slash" : "pin", title: isPinned ? "Unpin Row" : "Pin Row") {
                onDismiss()
                onTogglePin()
            }
            popoverMenuItem(icon: "lightbulb", title: "Why is this running?") {
                onDismiss()
                onInspect()
            }
            popoverMenuItem(icon: "folder", title: "Reveal in Finder") {
                onDismiss()
                onRevealInFinder()
            }

            Divider().overlay(Color.white.opacity(0.08)).padding(.vertical, 4)

            popoverMenuItem(icon: "doc.on.doc", title: "Copy Process Name") {
                onDismiss()
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(name, forType: .string)
            }
            popoverMenuItem(icon: "doc.on.doc", title: "Copy PID") {
                onDismiss()
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString("\(pid)", forType: .string)
            }

            Divider().overlay(Color.white.opacity(0.08)).padding(.vertical, 4)

            popoverMenuItem(icon: "rectangle.portrait.and.arrow.right", title: "Terminate") {
                onDismiss()
                onTerminate(false)
            }
            popoverMenuItem(icon: "xmark.circle", title: "Force Quit", isDestructive: true) {
                onDismiss()
                onTerminate(true)
            }
        }
        .padding(8)
        .frame(width: 196)
        .background(Color(hex: 0x262218))
    }

    private func popoverMenuItem(icon: String, title: String, isDestructive: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 12))
                    .frame(width: 16)
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                Spacer()
            }
            .foregroundStyle(isDestructive ? Color(hex: 0xF38B82) : Color.white.opacity(0.88))
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .handCursor()
    }
}
