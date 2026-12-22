import SwiftUI
import AppKit

/// Borderless floating panel that can become key so SwiftUI buttons, menus, cursors,
/// and child .popover(arrowEdge: .bottom) detail cards work natively without stealing dismissal.
private final class MenuBarFloatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Manages the native NSStatusItem and centers the Menu Bar popover panel directly underneath
/// the status bar icon (1-to-1 with Mole), allowing child .popover(arrowEdge: .bottom) cards
/// to stay open cleanly while interacting with them.
@MainActor
final class MenuBarPanelController: NSObject {
    private let state: AppState
    private let onOpenMainWindow: () -> Void

    private var statusItem: NSStatusItem?
    private var panel: MenuBarFloatingPanel?
    private var hostingView: NSHostingView<AnyView>?
    private var globalMouseMonitor: Any?
    private var localKeyMonitor: Any?
    private var appSwitchObserver: NSObjectProtocol?

    init(state: AppState, onOpenMainWindow: @escaping () -> Void) {
        self.state = state
        self.onOpenMainWindow = onOpenMainWindow
        super.init()
        setupStatusItem()
        state.onMenuBarIconUpdated = { [weak self] image in
            self?.statusItem?.button?.image = image
        }
    }

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            button.image = state.currentMenuBarIcon
            button.imagePosition = .imageOnly
            button.target = self
            button.action = #selector(togglePanel(_:))
            button.sendAction(on: [.leftMouseDown, .rightMouseDown])
        }
        statusItem = item
    }

    @objc private func togglePanel(_ sender: Any?) {
        if let panel, panel.isVisible {
            closePanel()
        } else {
            openPanel()
        }
    }

    func openPanel() {
        state.setMenuBarPanelVisible(true)
        let panel = ensurePanel()
        mountHostingView(on: panel)
        positionPanelCenteredUnderIcon(panel)

        panel.orderFrontRegardless()
        panel.makeKey()
        installDismissMonitors()
    }

    func closePanel() {
        removeDismissMonitors()
        if let panel {
            // Dismiss any attached child NSPopover windows first
            for child in panel.childWindows ?? [] {
                child.orderOut(nil)
            }
            panel.orderOut(nil)
            panel.contentView = nil
        }
        hostingView = nil
        state.setMenuBarPanelVisible(false)
    }

    private func ensurePanel() -> MenuBarFloatingPanel {
        if let existing = panel {
            return existing
        }

        let p = MenuBarFloatingPanel(
            contentRect: NSRect(origin: .zero, size: NSSize(width: 340, height: 834)),
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        p.isFloatingPanel = true
        p.level = .statusBar
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = true
        p.isMovable = false
        p.hidesOnDeactivate = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]

        self.panel = p
        return p
    }

    private func mountHostingView(on panel: MenuBarFloatingPanel) {
        let rootView = MenuBarPopoverView(state: state) { [weak self] in
            self?.closePanel()
            self?.onOpenMainWindow()
        }
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
        )
        .preferredColorScheme(.dark)

        let hosting = NSHostingView(rootView: AnyView(rootView))
        hosting.translatesAutoresizingMaskIntoConstraints = true
        let initialSize = hosting.fittingSize
        hosting.frame = NSRect(origin: .zero, size: initialSize)
        panel.contentView = hosting
        self.hostingView = hosting
    }

    private func positionPanelCenteredUnderIcon(_ panel: MenuBarFloatingPanel) {
        let panelSize: NSSize
        if let hosting = hostingView {
            hosting.layoutSubtreeIfNeeded()
            let fitted = hosting.fittingSize
            panelSize = NSSize(
                width: max(340, ceil(fitted.width)),
                height: max(200, ceil(fitted.height))
            )
            hosting.frame = NSRect(origin: .zero, size: panelSize)
        } else {
            panelSize = NSSize(width: 340, height: 834)
        }

        let clickPt = NSEvent.mouseLocation
        let clickScreen = NSScreen.screens.first(where: { NSMouseInRect(clickPt, $0.frame, false) })

        let anchorX: CGFloat
        let anchorBottomY: CGFloat
        let screen: NSScreen?

        if let button = statusItem?.button, let btnWindow = button.window {
            let btnRectInWindow = button.convert(button.bounds, to: nil)
            let btnRectOnScreen = btnWindow.convertToScreen(btnRectInWindow)
            // On multi-monitor or Bartender setups, NSStatusBarWindow may reside on another display.
            if let cs = clickScreen,
               NSMouseInRect(NSPoint(x: btnRectOnScreen.midX, y: btnRectOnScreen.midY), cs.frame, false),
               abs(btnRectOnScreen.midX - clickPt.x) < 60 {
                anchorX = btnRectOnScreen.midX
                anchorBottomY = btnRectOnScreen.minY
                screen = btnWindow.screen ?? cs
            } else if let cs = clickScreen, clickPt.y >= cs.visibleFrame.maxY - 6 {
                anchorX = clickPt.x
                anchorBottomY = cs.visibleFrame.maxY
                screen = cs
            } else {
                anchorX = btnRectOnScreen.midX
                anchorBottomY = btnRectOnScreen.minY
                screen = btnWindow.screen ?? NSScreen.main
            }
        } else if let cs = clickScreen {
            anchorX = clickPt.x
            anchorBottomY = cs.visibleFrame.maxY
            screen = cs
        } else {
            let fallback = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            anchorX = fallback.maxX - panelSize.width * 0.5 - 12
            anchorBottomY = fallback.maxY
            screen = NSScreen.main
        }

        let fullFrame = screen?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let visibleFrame = screen?.visibleFrame ?? fullFrame

        // Always anchor top edge cleanly below the macOS menu bar (never overlap the menu bar!)
        let topY = min(anchorBottomY, visibleFrame.maxY) - 6
        let maxAvailHeight = max(320, topY - (fullFrame.minY + 10))
        let finalHeight = min(panelSize.height, maxAvailHeight)
        let finalSize = NSSize(width: panelSize.width, height: finalHeight)
        hostingView?.frame = NSRect(origin: .zero, size: finalSize)

        // Center horizontally directly underneath the Menu Bar icon, clamped safely to screen edges
        let idealX = anchorX - (finalSize.width * 0.5)
        let clampedX = min(max(idealX, visibleFrame.minX + 8), visibleFrame.maxX - finalSize.width - 8)
        let originY = topY - finalSize.height

        panel.setFrame(
            NSRect(x: round(clampedX), y: round(originY), width: finalSize.width, height: finalSize.height),
            display: true
        )
    }

    private func installDismissMonitors() {
        removeDismissMonitors()

        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in
                self?.handleOutsideClick()
            }
        }

        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self, let panel = self.panel, panel.isVisible else { return event }
            if event.type == .keyDown && event.keyCode == 53 { // Escape
                let hasPopover = (panel.childWindows ?? []).contains(where: { $0.isVisible })
                if !hasPopover {
                    self.closePanel()
                    return nil
                }
            } else if event.type == .leftMouseDown || event.type == .rightMouseDown {
                let mouseLoc = NSEvent.mouseLocation
                if !self.isPointInsidePanelOrOwnedWindows(mouseLoc) {
                    // Do not interfere if user clicked directly on the status item button itself (togglePanel handles it)
                    if !self.isPointInsideStatusButton(mouseLoc) {
                        self.closePanel()
                    }
                }
            }
            return event
        }

        appSwitchObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            // A question of macOS takes the focus too, and the panel itself brings up the one about the local network
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app != .current, app.activationPolicy == .regular else { return }
            Task { @MainActor in
                self?.closePanel()
            }
        }
    }

    private func handleOutsideClick() {
        let mouseLoc = NSEvent.mouseLocation
        if !isPointInsidePanelOrOwnedWindows(mouseLoc) && !isPointInsideStatusButton(mouseLoc) {
            closePanel()
        }
    }

    private func isPointInsidePanelOrOwnedWindows(_ screenPoint: NSPoint) -> Bool {
        guard let panel else { return false }
        if panel.frame.contains(screenPoint) { return true }
        for child in panel.childWindows ?? [] where child.isVisible {
            if child.frame.contains(screenPoint) { return true }
        }
        // Also keep panel open while clicking inside any SwiftUI popover or context menu window
        for win in NSApp.windows where win.isVisible && win !== panel {
            let cls = win.className
            if (cls.contains("Popover") || cls.contains("Menu") || win.level == .popUpMenu) && win.frame.contains(screenPoint) {
                return true
            }
        }
        return false
    }

    private func isPointInsideStatusButton(_ screenPoint: NSPoint) -> Bool {
        guard let button = statusItem?.button, let btnWindow = button.window else { return false }
        let rect = btnWindow.convertToScreen(button.convert(button.bounds, to: nil))
        return rect.contains(screenPoint)
    }

    private func removeDismissMonitors() {
        if let m = globalMouseMonitor {
            NSEvent.removeMonitor(m)
            globalMouseMonitor = nil
        }
        if let m = localKeyMonitor {
            NSEvent.removeMonitor(m)
            localKeyMonitor = nil
        }
        if let o = appSwitchObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(o)
            appSwitchObserver = nil
        }
    }

    func teardown() {
        closePanel()
        state.setMenuBarPanelVisible(false)
        state.onMenuBarIconUpdated = nil
        if let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
    }
}
