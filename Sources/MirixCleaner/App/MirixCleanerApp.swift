import SwiftUI
import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var onTerminate: (() -> Void)?
    var menuBarController: MenuBarPanelController?
    private weak var observedAppState: AppState?
    private var windowObservers: [NSObjectProtocol] = []

    func setupMenuBarIfNeeded(state: AppState, onOpenMainWindow: @escaping () -> Void) {
        observedAppState = state
        showDockIcon()
        installWindowVisibilityObserversIfNeeded()
        updateMainWindowActivity()
        guard menuBarController == nil else { return }
        menuBarController = MenuBarPanelController(state: state, onOpenMainWindow: onOpenMainWindow)
    }

    /// The Dock icon comes together with a window, before the app is activated, or its menus would not appear.
    func showDockIcon() {
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
    }

    /// The last closed window takes the Dock icon with it. A minimized one leaves it, that is where the window comes back from.
    private func hideDockIconWithoutWindows() {
        guard observedAppState?.hideDockIcon == true,
              !NSApp.windows.contains(where: { $0.isMiniaturized || ($0.isVisible && isMainAppWindow($0)) }) else { return }
        NSApp.setActivationPolicy(.accessory)
    }

    private func isMainAppWindow(_ window: NSWindow) -> Bool {
        !(window is NSPanel)
            && window.level != .statusBar
            && window.level != .popUpMenu
            && !window.className.contains("StatusBar")
            && !window.className.contains("Popover")
            && window.canBecomeMain
    }

    private func updateMainWindowActivity(
        excludingWindowID: ObjectIdentifier? = nil,
        forceUnfocused: Bool = false,
        appHidden: Bool = false,
        checkReleaseAnalyzeCache: Bool = false
    ) {
        guard let state = observedAppState else { return }
        var anyUnoccludedVisible = false
        var anyOpenUnminiaturized = false
        var anyFocused = false
        for w in NSApp.windows {
            guard isMainAppWindow(w),
                  ObjectIdentifier(w) != excludingWindowID,
                  w.isVisible,
                  !w.isMiniaturized else { continue }
            anyOpenUnminiaturized = true
            if w.occlusionState.contains(.visible) {
                anyUnoccludedVisible = true
                if w.isKeyWindow || w.isMainWindow {
                    anyFocused = true
                }
            }
        }
        let isVisible = !appHidden && anyUnoccludedVisible
        let isFocused = isVisible && !forceUnfocused && NSApp.isActive && anyFocused
        let releaseAnalyzeCache = checkReleaseAnalyzeCache && (appHidden || !anyOpenUnminiaturized)
        state.updateWindowActivity(
            visible: isVisible,
            focused: isFocused,
            releaseAnalyzeCache: releaseAnalyzeCache
        )
    }

    private func installWindowVisibilityObserversIfNeeded() {
        guard windowObservers.isEmpty else { return }
        let nc = NotificationCenter.default
        let names: [Notification.Name] = [
            NSApplication.didBecomeActiveNotification,
            NSApplication.didResignActiveNotification,
            NSApplication.didHideNotification,
            NSApplication.didUnhideNotification,
            NSWindow.didBecomeKeyNotification,
            NSWindow.didResignKeyNotification,
            NSWindow.didExposeNotification,
            NSWindow.didChangeOcclusionStateNotification,
            NSWindow.willCloseNotification,
            NSWindow.didMiniaturizeNotification,
            NSWindow.didDeminiaturizeNotification
        ]
        for name in names {
            let token = nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let targetWindow = note.object as? NSWindow
                    if let targetWindow, !self.isMainAppWindow(targetWindow) { return }
                    let closingID = (name == NSWindow.willCloseNotification) ? targetWindow.map(ObjectIdentifier.init) : nil
                    let forceUnfocused = (name == NSApplication.didResignActiveNotification)
                    let appHidden = (name == NSApplication.didHideNotification)
                        || (name != NSApplication.didUnhideNotification && NSApp.isHidden)
                    let checkReleaseAnalyzeCache = (
                        name == NSWindow.willCloseNotification
                        || name == NSWindow.didMiniaturizeNotification
                        || name == NSApplication.didHideNotification
                    )
                    self.updateMainWindowActivity(
                        excludingWindowID: closingID,
                        forceUnfocused: forceUnfocused,
                        appHidden: appHidden,
                        checkReleaseAnalyzeCache: checkReleaseAnalyzeCache
                    )
                    if closingID != nil {
                        // The window is still on the screen here
                        DispatchQueue.main.async { self.hideDockIconWithoutWindows() }
                    }
                }
            }
            windowObservers.append(token)
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        if let appIcon = ResourceLoader.image(named: "AppIcon", ext: "png") {
            NSApp.applicationIconImage = appIcon
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            self.configureMainWindow()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        let nc = NotificationCenter.default
        for token in windowObservers {
            nc.removeObserver(token)
        }
        windowObservers.removeAll()
        observedAppState = nil
        menuBarController?.teardown()
        onTerminate?()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false // Keep running quietly in menu bar
    }

    func configureMainWindow() {
        for window in NSApp.windows {
            if window is NSPanel || window.level == .statusBar || window.level == .popUpMenu || window.className.contains("StatusBar") || window.className.contains("Popover") {
                continue
            }
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.styleMask.insert(.fullSizeContentView)
            window.isMovableByWindowBackground = true
            window.minSize = NSSize(width: 920, height: 610)
            window.backgroundColor = NSColor(srgbRed: 0.10, green: 0.12, blue: 0.19, alpha: 1.0)
        }
    }
}

@main
struct MirixCleanerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.openWindow) private var openWindow
    @State private var state = AppState()

    private func bringMainWindowToFront() {
        appDelegate.showDockIcon()
        NSApp.activate(ignoringOtherApps: true)
        if let win = NSApp.windows.first(where: { !($0 is NSPanel) && $0.level != .statusBar && !$0.className.contains("StatusBar") && $0.canBecomeMain }) {
            win.makeKeyAndOrderFront(nil)
        } else if let win = NSApp.windows.first(where: \.isMiniaturized) {
            win.deminiaturize(nil)
        } else {
            openWindow(id: "main")
        }
    }

    var body: some Scene {
        WindowGroup("Mirix Cleaner", id: "main") {
            MainWindowView(state: state)
                .preferredColorScheme(.dark)
                .onAppear {
                    appDelegate.onTerminate = { [state] in
                        MainActor.assumeIsolated {
                            state.shutdown()
                        }
                    }
                    appDelegate.setupMenuBarIfNeeded(state: state) {
                        bringMainWindowToFront()
                    }
                    appDelegate.configureMainWindow()
                }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1101, height: 864)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates...") {
                    bringMainWindowToFront()
                    state.checkForAppUpdates()
                }
            }
            CommandGroup(replacing: .appSettings) {
                Button("Settings...") {
                    bringMainWindowToFront()
                    state.settingsTab = .general
                    state.showingSettingsModal = true
                }
                .keyboardShortcut(",", modifiers: .command)
            }
            CommandMenu("Navigate") {
                ForEach(NavigationTab.allCases) { tab in
                    Button(tab.rawValue) {
                        withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
                            state.selectedTab = tab
                        }
                    }
                    .keyboardShortcut(KeyEquivalent(tab.keyboardShortcutIndex.first!), modifiers: .command)
                }
                Divider()
                Button("AI Cleanup & Care") {
                    state.openAICleanup()
                }
                .keyboardShortcut("i", modifiers: [.command, .shift])
                Button("Keep Screen On") {
                    state.toggleKeepAwake()
                }
                Button("Clean Screen") {
                    state.triggerCleanScreen()
                }
            }
        }
    }
}
