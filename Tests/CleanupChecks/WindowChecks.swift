import AppKit
import SwiftUI

/// Presses, drags and double clicks in a window that stands far outside of every screen. Nothing appears on this Mac,
/// and its cursor and focus stay where they are.
@MainActor
enum WindowChecks {
    /// The setting "Double-click a window's title bar to" from System Settings > Desktop & Dock
    private static let settingKey = "AppleActionOnDoubleClick"
    private static var calls: [String] = []

    static func run() async {
        NSApplication.shared.setActivationPolicy(.prohibited)
        NSApp.finishLaunching()
        let window = ParkedWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 400),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        let view = SampleView(rootView: Sample())
        window.contentView = view
        window.alphaValue = 0
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        window.orderBack(nil)
        await wait(300)
        _ = await press(window, 300, 300)

        for (place, x, y) in [("header", 150.0, 45.0), ("empty place", 300, 300), ("text", 100, 100), ("row without an action", 300, 200)] {
            let result = await press(window, x, y, drag: 8)
            check("window: \(place) moves it", result == ["move"], "\(result)")
        }

        for (element, x, y) in [("button", 300.0, 45.0), ("row", 300, 100), ("row marked before its tap", 300, 150)] {
            for slip in [0.0, 1, 2, 4] {
                let result = await press(window, x, y, drag: slip)
                check("window: click on a \(element) with a slip of \(Int(slip))", result == [element], "\(result)")
            }
            let result = await press(window, x, y, drag: 250)
            check("window: press that leaves a \(element)", result.isEmpty, "\(result)")
        }
        // Three points are already outside of this button, but still less than a click may slip
        let edge = await press(window, 306, 45, drag: 3)
        check("window: slip off the edge of a button", edge.isEmpty, "\(edge)")
        for distance in [2.0, 4, 60] {
            let result = await press(window, 500, 300, drag: distance)
            check("window: planet turned by \(Int(distance))", result == ["planet"], "\(result)")
        }

        for (value, action) in [("", "zoom"), ("Maximize", "zoom"), ("Fill", "zoom"), ("Minimize", "minimize"), ("None", nil)] as [(String, String?)] {
            UserDefaults.standard.setVolatileDomain([settingKey: value], forName: UserDefaults.argumentDomain)
            for y in [10.0, 60] {
                let result = await press(window, 150, y, clicks: 2)
                check("window: double click at \(Int(y)) with \"\(value)\"", result == (action.map { [$0] } ?? []), "\(result)")
            }
        }
        UserDefaults.standard.setVolatileDomain([settingKey: ""], forName: UserDefaults.argumentDomain)
        let once = await press(window, 150, 45)
        check("window: one click in the header", once.isEmpty, "\(once)")
        let below = await press(window, 150, 70, clicks: 2)
        check("window: double click below the header", below.isEmpty, "\(below)")
        let button = await press(window, 300, 45, clicks: 2)
        check("window: double click on a button in the header", button == ["button"], "\(button)")
        view.takesAnyPress = false
        let behind = await press(window, 300, 300, drag: 8)
        check("window: empty place moves it behind another app", behind == ["move"], "\(behind)")
        let quiet = await press(window, 300, 100)
        check("window: click on a row behind another app only activates it", quiet.isEmpty, "\(quiet)")
        view.takesAnyPress = true
        window.isInFullScreen = true
        let fullScreen = await press(window, 150, 45, clicks: 2)
        check("window: double click in full screen", fullScreen.isEmpty, "\(fullScreen)")
        window.orderOut(nil)
    }

    /// The pointer goes to the right by `drag` points before the release.
    private static func press(_ window: NSWindow, _ x: Double, _ y: Double, clicks: Int = 1, drag: Double = 0) async -> [String] {
        calls = []
        for click in 1...clicks {
            await send(window, .leftMouseDown, x, y, click)
            if drag > 0 {
                for step in 1...4 { await send(window, .leftMouseDragged, x + drag * Double(step) / 4, y, click) }
            }
            await send(window, .leftMouseUp, x + drag, y, click)
            await wait(60)
        }
        return calls.reduce(into: []) { if $0.last != $1 { $0.append($1) } }
    }

    private static func send(_ window: NSWindow, _ type: NSEvent.EventType, _ x: Double, _ y: Double, _ click: Int) async {
        guard let event = NSEvent.mouseEvent(
            with: type,
            location: NSPoint(x: x, y: window.frame.height - y),
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 0,
            clickCount: click,
            pressure: 1
        ) else { return }
        NSApp.postEvent(event, atStart: false)
        await wait(10)
    }

    /// Lets the window work like in a running app. An app in the background gets no clicks from `NSApp.sendEvent`.
    private static func wait(_ milliseconds: Int) async {
        for _ in 0..<max(1, milliseconds / 10) {
            while let event = NSApp.nextEvent(matching: .any, until: Date(timeIntervalSinceNow: 0.002), inMode: .default, dequeue: true) {
                if let window = event.window as? ParkedWindow { window.sendEvent(event) } else { NSApp.sendEvent(event) }
            }
            try? await Task.sleep(for: .milliseconds(8))
        }
    }

    /// Writes down what it is asked for instead of doing it.
    private final class ParkedWindow: NSWindow {
        var isInFullScreen = false
        override var styleMask: StyleMask {
            get { isInFullScreen ? super.styleMask.union(.fullScreen) : super.styleMask }
            set { super.styleMask = newValue }
        }
        override var isKeyWindow: Bool { true }
        override var isMainWindow: Bool { true }
        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
        override func performDrag(with event: NSEvent) { calls.append("move") }
        override func performZoom(_ sender: Any?) { calls.append("zoom") }
        override func performMiniaturize(_ sender: Any?) { calls.append("minimize") }
    }

    /// The checks run in the background, where a press normally only activates the window.
    private final class SampleView: NSHostingView<Sample> {
        var takesAnyPress = true
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { takesAnyPress || super.acceptsFirstMouse(for: event) }
    }

    private struct Sample: View {
        var body: some View {
            ZStack {
                Color.black.movesInactiveWindow()
                SnowfallView(scene: NewYearScene(), pace: .paused).allowsHitTesting(false)
                Text("Some text").position(x: 100, y: 100)
                Button { calls.append("button") } label: { Color.white.frame(width: 16, height: 16) }
                    .buttonStyle(.plain)
                    .handCursor()
                    .position(x: 300, y: 45)
                row.onTapGesture { calls.append("row") }.handCursor().position(x: 300, y: 100)
                row.handCursor().onTapGesture { calls.append("row marked before its tap") }.position(x: 300, y: 150)
                row.handCursor(false).position(x: 300, y: 200)
                Planet().frame(width: 80, height: 80).keepsWindowStill().position(x: 500, y: 300)
            }
            .ignoresSafeArea()
            // The title bar is outside of this stack, like in the main window
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .actsAsWindowFrame(headerHeight: 64)
        }

        private var row: some View {
            Color.gray.frame(width: 200, height: 40).contentShape(Rectangle())
        }
    }

    /// Handles the mouse itself, like the planets do.
    private struct Planet: NSViewRepresentable {
        final class View: NSView {
            override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
            override func mouseDown(with event: NSEvent) { calls.append("planet") }
            override func mouseDragged(with event: NSEvent) { calls.append("planet") }
        }

        func makeNSView(context: Context) -> View { View() }
        func updateNSView(_ nsView: View, context: Context) {}
    }
}
