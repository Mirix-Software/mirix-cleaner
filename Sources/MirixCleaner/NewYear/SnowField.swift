import CoreGraphics
import Foundation

/// The snow that falls over a window, the same as in Phencord. A flake has only two moves: it falls, and it turns around a
/// point beside it, which sways it and shows another side of it at the same time. The wind leans the snowfall as a whole
/// and is no move at all. So Core Animation can move everything on its own. Lengths are points, times are seconds, y goes
/// down from the top of the window.
struct SnowField: Equatable {
    /// Flakes of one size, all of them equally far from the eye.
    struct Kind {
        /// From the middle to the farthest corner
        let half: Double
        /// A larger flake is closer, so it falls faster.
        let speed: Double
        /// The outline of a small, uneven piece of snow. A place lies on a straight side when its two coordinates, each
        /// times one of the numbers, add up to 1. No corner is farther than 1 from the middle.
        fileprivate let sides: [SIMD2<Double>]

        /// How much of a flake is there at a place around its middle. Its farthest corner is 1 away.
        func cover(x: Double, y: Double, pixel: Double) -> Double {
            // 0 in the middle of a flake and 1 on its outline, with round corners
            let there = pow(sides.reduce(0) { $0 + pow(max($1.x * x + $1.y * y, 0), 7) }, 1.0 / 7)
            guard there >= 1e-3 else { return 1 }
            return min(max(hypot(x, y) * (1 / there - 1) / pixel + 0.5, 0), 1)
        }

        /// How far any part of a flake gets from the point it turns around
        fileprivate var reach: Double { speed * SnowField.arm.upperBound + half }
    }

    /// One flake that falls again and again.
    struct Fall: Hashable {
        /// Place in `kinds`
        let kind: Int
        /// The point it turns around, from the left. This is where the wind has it at the upper edge of the window.
        let x: Double
        /// From that point to the middle of the flake while it is not turned
        let arm: SIMD2<Double>
        /// The point starts so far above the window
        let out: Double
        /// From there to where the flake is out of sight below
        let way: Double
        /// The part of the way that is behind it in the beginning
        let start: Double
        /// For a whole turn
        let turnTime: Double
        /// The part of the turn that is behind it in the beginning
        let turn: Double
        /// 1 if it turns to the right, -1 if it turns to the left
        let side: Double

        /// For the whole way
        var time: Double { way / SnowField.kinds[kind].speed }

        /// The middle of the flake after so many seconds
        func place(after seconds: Double) -> CGPoint {
            func part(_ start: Double, _ whole: Double) -> Double {
                let part = start + seconds / whole
                return part - part.rounded(.down)
            }
            let angle = side * 2 * .pi * part(turn, turnTime)
            let y = part(start, time) * way - out + arm.x * sin(angle) + arm.y * cos(angle)
            return CGPoint(x: x + arm.x * cos(angle) - arm.y * sin(angle) + SnowField.wind * y, y: y)
        }
    }

    private static let shard: [SIMD2<Double>] = [
        [0.074, 2.122], [-1.062, 0], [-0.817, -1.046], [0.443, -1.654], [1.145, -0.462], [1.018, 0.371]
    ]
    private static let chip: [SIMD2<Double>] = [
        [0.567, 1.559], [-0.708, 1.331], [-1.034, 0.072], [-0.266, -1.895], [0.98, -0.766], [0.985, 0.138]
    ]
    private static let crumb: [SIMD2<Double>] = [
        [-0.149, 1.414], [-0.967, 0.559], [-0.952, -0.424], [-0.056, -1.617], [0.67, -1.161], [0.957, 0.033], [0.836, 0.865]
    ]
    static let kinds = [
        Kind(half: 1.7, speed: 17, sides: shard), Kind(half: 2, speed: 22, sides: chip), Kind(half: 2.3, speed: 26, sides: crumb),
        Kind(half: 2.6, speed: 31, sides: shard), Kind(half: 2.9, speed: 35, sides: chip), Kind(half: 3.2, speed: 40, sides: crumb)
    ]
    /// How far the wind carries a flake to the side for every point it falls
    static let wind = 0.12
    static let mostOfAKind = 130.0
    /// The field grows in such steps, so all flakes stay where they are while somebody pulls at the corner of the window.
    static let step = 64.0
    /// How many flakes of a kind hang over an area of 1000 by 1000 points
    private static let crowd = 20.0
    /// How far from a flake the point lies that it turns around, as a part of the way it falls in a second
    private static let arm = 0.2...0.34
    private static let turnTime = 8.0...14
    /// The next start is as far from all others as it can be.
    private static let golden = 0.618_033_988_749_895

    let width: Double
    let height: Double

    /// Nothing over a window that has no size
    init?(over size: CGSize) {
        guard size.width > 0, size.height > 0, size.width.isFinite, size.height.isFinite else { return nil }
        width = (size.width / Self.step).rounded(.up) * Self.step
        height = (size.height / Self.step).rounded(.up) * Self.step
    }

    /// A wider field has the same flakes and some more at its right end.
    var flakes: [Fall] {
        Self.kinds.indices.flatMap { place -> [Fall] in
            let kind = Self.kinds[place]
            let out = kind.reach, way = height + 2 * out
            // The wind brings some of them in from the left
            let left = -out - Self.wind * (height + out)
            let span = width + out + Self.wind * out - left
            // Every flake has a part of the width for itself, and the next one is far above or below it, so there are no
            // crowds and no holes
            let part = max(1e6 / (Self.crowd * way), span / Self.mostOfAKind)
            let ofKind = UInt64(place) << 32
            return (0..<Int((span / part).rounded(.up))).map { number in
                let name = ofKind | UInt64(number)
                let arm = kind.speed * Self.between(Self.arm, Self.dice(name, 2)), angle = 2 * .pi * Self.dice(name, 3)
                // Not quite as regular as a pattern
                let start = Self.dice(ofKind, 0) + 0.03 * Self.dice(name, 1) + Double(number) * Self.golden
                return Fall(
                    kind: place,
                    x: left + (Double(number) + Self.dice(name, 4)) * part,
                    arm: [-arm * cos(angle), -arm * sin(angle)],
                    out: out,
                    way: way,
                    start: start - start.rounded(.down),
                    turnTime: Self.between(Self.turnTime, Self.dice(name, 5)),
                    turn: Self.dice(name, 6),
                    side: number.isMultiple(of: 2) ? 1 : -1
                )
            }
        }
    }

    /// The same number between 0 and 1 for the same question
    static func dice(_ a: UInt64, _ b: UInt64) -> Double {
        var x = a &* 0x9E37_79B9_7F4A_7C15 &+ b &* 0xD1B5_4A32_D192_ED03
        x = (x ^ (x >> 30)) &* 0xBF58_476D_1CE4_E5B9
        x = (x ^ (x >> 27)) &* 0x94D0_49BB_1331_11EB
        return Double((x ^ (x >> 31)) >> 40) / Double(1 << 24)
    }

    private static func between(_ range: ClosedRange<Double>, _ part: Double) -> Double {
        range.lowerBound + (range.upperBound - range.lowerBound) * part
    }
}
