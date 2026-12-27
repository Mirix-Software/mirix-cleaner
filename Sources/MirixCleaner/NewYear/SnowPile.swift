import CoreGraphics
import Foundation

/// What a pile of snow lies on, and how much of it there is when the pile is full. The numbers go from the left end to the
/// right one, equally far from each other. `y` goes down.
struct SnowEdge {
    let width: Float
    /// Where the edge is
    var grounds: [Float]
    /// How high the full pile is above it
    var heights: [Float]
    /// The mouse takes the snow so far to both sides
    var brush: Float = 18
    /// Steep snow slides down to both sides, so many square points in a second
    var slide: Float = 3
    /// The mouse goes through a deep drift and leaves what lies below it. A thin cap it sweeps down to the edge.
    var isDeep = false

    var tallest: Float { heights.max() ?? 0 }

    func ground(at x: Float) -> Float { Self.value(of: grounds, at: x / width) }
    func height(at x: Float) -> Float { Self.value(of: heights, at: x / width) }

    private static func value(of numbers: [Float], at part: Float) -> Float {
        guard !numbers.isEmpty else { return 0 }
        return numbers[min(max(Int(part * Float(numbers.count)), 0), numbers.count - 1)]
    }
}

/// Snow that lies on an edge, the same as in Phencord. Every place of the edge grows on its own, and the mouse sweeps it
/// away in grains. There are only numbers here, nobody draws anything. A depth of 1 is all the snow there can be.
struct SnowPile {
    struct Grain: Equatable {
        var x: Float
        var y: Float
        let radius: Float
        var alpha: Float = 1
        fileprivate(set) var speed: SIMD2<Float>
        fileprivate let fades: Float
    }

    /// Until a bare place has all of its snow again. Three quarters of it come in the first half, so a hole catches up with
    /// the snow around it.
    static let timeToGrow: Float = 14
    static let mostGrains = 90
    /// The edge has so many places for every point, each with a depth of its own
    private static let places: Float = 2
    /// Nobody sees that so little is gone
    private static let alike: Float = 1 / 112
    /// So much of the brush sweeps clean, the rest of it leaves a slope
    private static let bare: Float = 0.3
    /// It is enough to come that close to the snow
    private static let reach: Float = 3
    /// One grain stands for so many square points of snow
    private static let snowOfAGrain: Float = 5
    private static let gravity: Float = 300
    /// How much of the speed of the mouse a grain gets, and never more than `fastestPush`
    private static let push: Float = 0.16
    private static let fastestPush: Float = 90

    /// Where nobody swept
    private var depth: Float
    /// In every place of the edge, empty while it is `depth` everywhere
    private var places: [Float] = []
    private(set) var grains: [Grain] = []
    private var dice: UInt32

    init(depth: Float = 1, seed: UInt32) {
        self.depth = depth
        dice = seed | 1
    }

    var isFull: Bool { places.isEmpty && depth >= 1 }

    func depth(at x: Float, width: Float) -> Float {
        guard x >= 0, x < width else { return 0 }
        return places.isEmpty ? depth : places[min(Int(x / width * Float(places.count)), places.count - 1)]
    }

    /// It snowed for so many seconds.
    mutating func grow(_ seconds: Float, on edge: SnowEdge) {
        guard seconds > 0, seconds.isFinite else { return }
        let part = seconds / Self.timeToGrow
        depth = Self.grown(depth, part)
        guard !places.isEmpty else { return }
        for place in places.indices { places[place] = Self.grown(places[place], part) }
        slideDown(seconds, edge.slide)
        if places.allSatisfy({ $0 == depth }) { places = [] }
    }

    /// What a depth has become after another part of the time a bare place needs
    private static func grown(_ depth: Float, _ part: Float) -> Float {
        let missing = max(max(1 - depth, 0).squareRoot() - part, 0)
        return 1 - missing * missing
    }

    private mutating func slideDown(_ seconds: Float, _ slide: Float) {
        let way = slide * Self.places * Self.places * seconds
        let rounds = min(max((way / 0.25).rounded(.up), 1), 40), part = min(way / rounds, 0.25)
        for _ in 0..<Int(rounds) {
            var before = places[0]
            for place in places.indices {
                let here = places[place], next = place + 1 < places.count ? places[place + 1] : here
                places[place] = here + part * ((before - here) + (next - here))
                before = here
            }
        }
    }

    /// How much depth the fastest place wins or loses in a second
    func pace(on edge: SnowEdge) -> Float {
        func growth(_ depth: Float) -> Float { 2 / Self.timeToGrow * max(1 - depth, 0).squareRoot() }
        guard var before = places.first else { return growth(depth) }
        var fastest: Float = 0
        for place in places.indices {
            let here = places[place], next = place + 1 < places.count ? places[place + 1] : here
            let slides = edge.slide * Self.places * Self.places * ((before - here) + (next - here))
            fastest = max(fastest, abs(growth(here) + slides))
            before = here
        }
        return fastest
    }

    /// The grains fall for so many seconds.
    mutating func fall(_ seconds: Float) {
        guard seconds > 0, seconds.isFinite else { return }
        let seconds = min(seconds, 0.1)
        for index in grains.indices {
            grains[index].speed.y += Self.gravity * seconds
            grains[index].x += grains[index].speed.x * seconds
            grains[index].y += grains[index].speed.y * seconds
            grains[index].alpha -= grains[index].fades * seconds
        }
        grains.removeAll { $0.alpha <= 0 }
    }

    /// The mouse went from one place to another. Returns whether it took some snow with it.
    mutating func sweep(from: CGPoint, to: CGPoint, seconds: Float, on edge: SnowEdge) -> Bool {
        let start = SIMD2(Float(from.x), Float(from.y)), way = SIMD2(Float(to.x), Float(to.y)) - start
        guard edge.width >= 1, edge.width.isFinite, (start + way).x.isFinite, (start + way).y.isFinite else { return false }
        let dt = seconds.isFinite ? max(seconds, 1.0 / 240) : 1.0 / 240
        let speed = (way / dt * Self.push)
            .clamped(lowerBound: SIMD2(repeating: -Self.fastestPush), upperBound: SIMD2(repeating: Self.fastestPush))
        // Nothing of the way matters that is far away from the pile
        let steps = min(max((hypot(way.x, way.y) / 3).rounded(.up), 1), 2000)
        var isSwept = false
        for step in 1...Int(steps) {
            let at = start + way * (Float(step) / steps)
            let deepest = max(
                depth(at: at.x - 0.8 * edge.brush, width: edge.width),
                depth(at: at.x, width: edge.width),
                depth(at: at.x + 0.8 * edge.brush, width: edge.width)
            )
            let ground = edge.ground(at: at.x), top = edge.height(at: at.x) * deepest
            if top > 0, at.y >= ground - top - Self.reach, at.y <= ground + Self.reach, take(at: at, speed: speed, on: edge) {
                isSwept = true
            }
        }
        return isSwept
    }

    /// Leaves no more snow around the mouse than the brush does, the rest falls down.
    private mutating func take(at mouse: SIMD2<Float>, speed: SIMD2<Float>, on edge: SnowEdge) -> Bool {
        fit(edge.width)
        let one = edge.width / Float(places.count)
        let first = max(Int((mouse.x - edge.brush) / one), 0), last = min(Int((mouse.x + edge.brush) / one) + 1, places.count - 1)
        guard first <= last else { return false }
        var loose: Float = 0, isTaken = false
        for place in first...last {
            let x = (Float(place) + 0.5) * one, depth = places[place], height = edge.height(at: x)
            let slope = min(max((abs(x - mouse.x) / edge.brush - Self.bare) / (1 - Self.bare), 0), 1)
            let below = edge.isDeep && height > 0 ? min(max((edge.ground(at: x) - mouse.y) / height, 0), 1) : 0
            let left = min(depth, below + (1 - below) * slope * slope * (3 - 2 * slope))
            // A wider brush would only make steps nobody can see. But nothing at all stays right under the mouse, the rests
            // would come back as dots.
            guard depth > 0, left <= 0 || depth - left >= Self.alike else { continue }
            places[place] = left
            isTaken = true
            loose += (depth - left) * height * one
            while loose > Self.snowOfAGrain * random() * 2, grains.count < Self.mostGrains {
                loose -= Self.snowOfAGrain
                let up = left + (depth - left) * random()
                grains.append(Grain(
                    x: x,
                    y: edge.ground(at: x) - height * up,
                    radius: 0.6 + 1.3 * random() * random(),
                    speed: SIMD2(speed.x * (0.4 + random()) + 44 * (random() - 0.5), speed.y * 0.3 - 46 * random()),
                    fades: 1.1 + 0.9 * random()
                ))
            }
        }
        return isTaken
    }

    /// Makes the places of an edge that is so wide.
    private mutating func fit(_ width: Float) {
        let count = Int(min(max((width * Self.places).rounded(), 1), 8192))
        if places.isEmpty {
            places = Array(repeating: depth, count: count)
        } else if places.count != count {
            let old = places, scale = Float(old.count) / Float(count)
            places = (0..<count).map { old[min(Int((Float($0) + 0.5) * scale), old.count - 1)] }
        }
    }

    /// From 0 to 1
    private mutating func random() -> Float {
        dice ^= dice << 13
        dice ^= dice >> 17
        dice ^= dice << 5
        return Float(dice >> 8) / Float(1 << 24)
    }
}
