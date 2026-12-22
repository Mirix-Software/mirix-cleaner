import SwiftUI
import AppKit

extension View {
    /// Lets the content act as the frame of its window: any place without an active element moves the window, and a
    /// double click in the header does what a double click on a title bar does on this Mac.
    func actsAsWindowFrame(headerHeight: CGFloat) -> some View {
        gesture(DragGesture(minimumDistance: 3).onChanged { _ in
            // After a small slip on an active element the gesture arrives with the release, when nothing is left to drag
            guard let event = NSApp.currentEvent, event.type == .leftMouseDragged else { return }
            event.window?.performDrag(with: event)
        })
        .onTapGesture(coordinateSpace: .global) { point in
            guard point.y <= headerHeight, let event = NSApp.currentEvent, event.clickCount == 2 else { return }
            event.window?.performTitleBarDoubleClick()
        }
    }

    /// Lets this background move the window while another app is in front, like a title bar does. Anything else takes
    /// the first press only to activate the window. Before macOS 15 the window does this on its own.
    @ViewBuilder
    func movesInactiveWindow() -> some View {
        if #available(macOS 15.0, *) {
            allowsWindowActivationEvents(true)
        } else {
            self
        }
    }

    /// Leaves a press to an active element, so the window does not move when the pointer slips off it. A click may slip
    /// up to 5 points, a lower threshold would take such clicks away from a tap gesture added after this modifier.
    func keepsWindowStill(_ enabled: Bool = true) -> some View {
        gesture(DragGesture(minimumDistance: 5), including: enabled ? .all : .subviews)
    }
}

private extension NSWindow {
    /// The action from System Settings > Desktop & Dock. Without a choice it is a zoom, like in every app.
    func performTitleBarDoubleClick() {
        guard !styleMask.contains(.fullScreen) else { return }
        switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
        case "None": break
        case "Minimize": performMiniaturize(nil)
        default: performZoom(nil)
        }
    }
}
