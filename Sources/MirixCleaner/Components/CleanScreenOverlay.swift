import AppKit
import SwiftUI

private final class CleanScreenWindow: NSWindow {
    override var canBecomeKey: Bool { true }
}

/// Full-screen black dust-wiping overlay across all connected displays (Clean Screen feature).
@MainActor
final class CleanScreenController {
    private var windows: [NSWindow] = []
    private var keyMonitor: Any?

    var isActive: Bool { !windows.isEmpty }

    func show() {
        let screens = NSScreen.screens
        guard windows.isEmpty, !screens.isEmpty else { return }

        let mainScreen = NSScreen.main ?? screens[0]
        var keyWindow: CleanScreenWindow?

        for screen in screens {
            let panel = CleanScreenWindow(
                contentRect: NSRect(origin: .zero, size: screen.frame.size),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false,
                screen: screen
            )
            panel.setFrame(screen.frame, display: true)
            panel.level = .screenSaver
            panel.backgroundColor = .black
            panel.isOpaque = true
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.contentView = NSHostingView(rootView: CleanScreenOverlayView(onExit: { [weak self] in
                self?.dismiss()
            }))
            windows.append(panel)
            if screen == mainScreen && keyWindow == nil {
                keyWindow = panel
            }
        }

        NSApp.activate(ignoringOtherApps: true)
        let primaryWindow = keyWindow ?? windows.first
        for w in windows where w !== primaryWindow {
            w.orderFront(nil)
        }
        primaryWindow?.makeKeyAndOrderFront(nil)

        NSCursor.hide()

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 { // Escape
                self?.dismiss()
                return nil
            }
            return nil // swallow stray wipes on keyboard
        }
    }

    func dismiss() {
        guard !windows.isEmpty || keyMonitor != nil else { return }
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
        for w in windows {
            w.contentView = nil
            w.orderOut(nil)
        }
        windows.removeAll()
        NSCursor.unhide()
    }
}

private struct CleanScreenOverlayView: View {
    let onExit: () -> Void
    @State private var showHint = true

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 12) {
                Image(systemName: "sparkles")
                    .font(.system(size: 28, weight: .light))
                    .foregroundStyle(Color.white.opacity(0.35))
                Text("Clean Screen Mode")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.45))
                Text("Wipe your display safely. Press Esc or click Exit to return.")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.white.opacity(0.28))

                Button("Exit") {
                    onExit()
                }
                .buttonStyle(.plain)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.6))
                .padding(.horizontal, 16)
                .padding(.vertical, 7)
                .background(Capsule().fill(Color.white.opacity(0.10)))
                .padding(.top, 8)
            }
            .opacity(showHint ? 1 : 0.18)
            .onAppear {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                    withAnimation(.easeOut(duration: 1.2)) {
                        showHint = false
                    }
                }
            }
        }
    }
}
