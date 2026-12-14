import SwiftUI
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    var onTerminate: (() -> Void)?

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
        onTerminate?()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false // Keep running quietly in menu bar
    }

    func configureMainWindow() {
        for window in NSApp.windows {
            if window.className.contains("StatusBar") || window.level == .popUpMenu { continue }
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
        NSApp.activate(ignoringOtherApps: true)
        if let win = NSApp.windows.first(where: { !$0.className.contains("StatusBar") && $0.canBecomeMain }) {
            win.makeKeyAndOrderFront(nil)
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
                        Task { @MainActor in
                            state.shutdown()
                        }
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

        MenuBarExtra {
            MenuBarPopoverView(state: state) {
                NSApp.activate(ignoringOtherApps: true)
                if let win = NSApp.windows.first(where: { !$0.className.contains("StatusBar") && $0.canBecomeMain }) {
                    win.makeKeyAndOrderFront(nil)
                }
            }
            .preferredColorScheme(.dark)
        } label: {
            Image(nsImage: state.currentMenuBarIcon)
        }
        .menuBarExtraStyle(.window)
    }
}
