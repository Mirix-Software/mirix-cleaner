import CoreGraphics
import Foundation

/// How the window moves from frame to frame. A resized window does not count as a moved one.
struct WindowMotion {
    private var frame: CGRect?
    private var velocity = CGVector.zero

    /// Change of the velocity since the last call in points per second. The frame is the one of `NSWindow`, where y goes
    /// up, and the result goes down like in a view.
    mutating func change(to newFrame: CGRect, after seconds: Double) -> CGVector {
        defer { frame = newFrame }
        guard let frame, seconds > 0 else { return .zero }
        var now = CGVector.zero
        if frame.size == newFrame.size {
            now = CGVector(
                dx: min(max((newFrame.minX - frame.minX) / seconds, -2500), 2500),
                dy: min(max((frame.minY - newFrame.minY) / seconds, -2500), 2500)
            )
        }
        // The steps of a dragged window come unevenly
        let blend = 1 - exp(-seconds / 0.04)
        let change = CGVector(dx: (now.dx - velocity.dx) * blend, dy: (now.dy - velocity.dy) * blend)
        velocity.dx += change.dx
        velocity.dy += change.dy
        return change
    }
}

/// A heavy ball on a thread.
struct Pendulum {
    private static let period = 1.9
    private static let damping = 0.13
    private static let widest = 0.5
    /// The farthest that a hand can pull the ball to the side
    private static let pulledFarthest = 0.3

    /// In radians, a positive one is to the right
    private(set) var angle = 0.0
    private(set) var speed = 0.0
    /// Where the hand holds the ball
    private var held: Double?

    var isStill: Bool { held == nil && abs(angle) < 0.0006 && abs(speed) < 0.002 }

    mutating func push(_ change: Double) {
        speed += change
    }

    mutating func pull(to distance: Double) {
        held = Self.pulledFarthest * tanh(distance / 260)
    }

    mutating func release() {
        held = nil
    }

    mutating func step(_ seconds: Double) {
        guard seconds > 0 else { return }
        if let held {
            let last = angle
            angle += (held - angle) * (1 - exp(-seconds / 0.07))
            speed = (angle - last) / seconds
            return
        }
        let steps = max(1, Int((seconds * 120).rounded(.up)))
        let part = seconds / Double(steps), pace = 2 * .pi / Self.period
        for _ in 0..<steps {
            speed -= (pace * pace * sin(angle) + 2 * Self.damping * pace * speed) * part
            angle += speed * part
            if abs(angle) > Self.widest {
                angle = Self.widest * (angle < 0 ? -1 : 1)
                speed = 0
            }
        }
        if isStill {
            angle = 0
            speed = 0
        }
    }
}
