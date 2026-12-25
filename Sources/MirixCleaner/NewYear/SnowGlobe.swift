import CoreGraphics
import Foundation

/// Snow behind the glass of a window: it falls quietly, and a moved window whirls it up like a shaken snow globe.
/// The start of the coordinates is in the top left corner.
struct SnowGlobe {
    struct Flake {
        var position: CGPoint
        var velocity = CGVector.zero
        /// From 0 far away to 1 right behind the glass. Near flakes are bigger, faster and heavier.
        let depth: Double
        /// Seconds of one swing to the side and back
        let swing: Double
        let phase: Double
        var turn: Double
        let turnSpeed: Double
        /// Lies in the drift until the window is shaken
        var isLying: Bool
    }

    /// Flakes for the largest window, a smaller one shows the first of them.
    static let fallingLimit = 170
    static let lyingCount = 130
    private static let areaOfFlake = 10_500.0
    /// How far outside of the window a flake can be
    private static let margin = 24.0
    private static let fastest = 900.0

    private(set) var size: CGSize
    private(set) var flakes: [Flake] = []
    /// How strongly the snow is whirled up, from 0 to 1. It fades in a few seconds.
    private(set) var whirl = 0.0
    private var time = 0.0
    private var random: SeededRandom

    init(size: CGSize, seed: Int) {
        self.size = size
        random = SeededRandom(seed: seed)
        flakes = (0..<Self.fallingLimit + Self.lyingCount).map { index in
            let isLying = index >= Self.fallingLimit
            return Flake(
                position: CGPoint(x: random.next() * size.width, y: isLying ? size.height + Self.margin : random.next() * size.height),
                // Most of the falling snow is far away
                depth: pow(random.next(), isLying ? 1.3 : 2),
                swing: random.next(in: 5...9),
                phase: random.next() * 2 * .pi,
                turn: random.next() * 2 * .pi,
                turnSpeed: random.next(in: -0.5...0.5),
                isLying: isLying
            )
        }
    }

    /// The number of falling flakes that suits the size of the window.
    var fallingCount: Int {
        min(Self.fallingLimit, Int(size.width * size.height / Self.areaOfFlake))
    }

    mutating func resize(to newSize: CGSize) {
        guard newSize != size, newSize.width > 0, newSize.height > 0 else { return }
        let across = size.width > 0 ? newSize.width / size.width : 0
        let down = size.height > 0 ? newSize.height / size.height : 0
        for index in flakes.indices {
            if across > 0, down > 0 {
                flakes[index].position.x *= across
                flakes[index].position.y *= down
            } else {
                flakes[index].position = CGPoint(x: random.next() * newSize.width, y: random.next() * newSize.height)
            }
        }
        size = newSize
    }

    /// The window has changed its velocity by `change` points per second. Snow stays behind the glass, as heavy things do.
    mutating func shake(by change: CGVector) {
        let force = hypot(change.dx, change.dy)
        guard force > 1 else { return }
        whirl = min(1, whirl + force / 2600)
        for index in flakes.indices {
            if flakes[index].isLying {
                guard random.next() < force / 1500 else { continue }
                flakes[index].isLying = false
                flakes[index].position = CGPoint(x: random.next() * size.width, y: size.height)
                flakes[index].velocity = CGVector(
                    dx: random.next(in: -200...200),
                    dy: -random.next(in: 0.2...1.9) * size.height * (0.25 + 0.75 * whirl)
                )
            }
            let weight = 0.2 + 0.3 * flakes[index].depth
            flakes[index].velocity.dx = Self.limited(flakes[index].velocity.dx - change.dx * weight)
            flakes[index].velocity.dy = Self.limited(flakes[index].velocity.dy - change.dy * weight)
        }
    }

    mutating func step(_ seconds: Double) {
        guard seconds > 0, size.width > 0, size.height > 0 else { return }
        time += seconds
        whirl *= exp(-seconds / 1.8)
        if whirl < 0.002 { whirl = 0 }
        let follow = 1 - exp(-seconds / 0.55)
        for index in flakes.indices where !flakes[index].isLying {
            var flake = flakes[index]
            let current = whirl > 0 ? Self.current(at: flake.position, time: time) : .zero
            let strength = whirl * (120 + 120 * flake.depth)
            let side = sin(time * 2 * .pi / flake.swing + flake.phase) * (4 + 6 * flake.depth)
            let fall = 13 + 27 * flake.depth
            flake.velocity.dx += (side + current.dx * strength - flake.velocity.dx) * follow
            flake.velocity.dy += (fall + current.dy * strength - flake.velocity.dy) * follow
            flake.position.x += flake.velocity.dx * seconds
            flake.position.y += flake.velocity.dy * seconds
            flake.turn += flake.turnSpeed * (1 + 6 * whirl) * seconds
            keepInside(&flake, isExtra: index >= Self.fallingLimit)
            flakes[index] = flake
        }
    }

    private mutating func keepInside(_ flake: inout Flake, isExtra: Bool) {
        let width = size.width + 2 * Self.margin
        if flake.position.x < -Self.margin || flake.position.x > size.width + Self.margin {
            let place = (flake.position.x + Self.margin).truncatingRemainder(dividingBy: width)
            flake.position.x = (place < 0 ? place + width : place) - Self.margin
        }
        if flake.position.y < -Self.margin {
            flake.position.y = -Self.margin
            flake.velocity.dy = max(0, flake.velocity.dy)
        } else if flake.position.y > size.height + Self.margin {
            if isExtra {
                flake.isLying = true
                flake.position.y = size.height + Self.margin
                flake.velocity = .zero
            } else {
                flake.position = CGPoint(x: random.next() * size.width, y: -Self.margin)
            }
        }
    }

    /// Direction of the whirling water: three crossing waves that never bring the flakes together in one place.
    private static func current(at point: CGPoint, time: Double) -> CGVector {
        var flow = CGVector.zero
        for (length, angle, pace) in [(430.0, 0.4, 0.9), (270, 2.3, -1.3), (180, 4.1, 1.7)] {
            // In two steps, because older compilers give up on the whole formula
            let along: Double = point.x * cos(angle) + point.y * sin(angle)
            let wave: Double = cos(along * 2 * .pi / length + time * pace)
            flow.dx += wave * sin(angle)
            flow.dy -= wave * cos(angle)
        }
        return flow
    }

    private static func limited(_ speed: Double) -> Double {
        min(max(speed, -fastest), fastest)
    }
}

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
