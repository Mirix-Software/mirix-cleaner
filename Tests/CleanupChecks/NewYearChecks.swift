import AppKit
import SceneKit
import SwiftUI

/// The days of the New Year look, its snow and its ornaments.
@MainActor
enum NewYearChecks {
    private static let size = CGSize(width: 1101, height: 864)

    static func run() async {
        season()
        snowField()
        flakeShapes()
        melting()
        pile()
        sweptPile()
        deepPile()
        grains()
        stages()
        windowMotion()
        pendulum()
        tree()
        snowCap()
        await snowOnScreen()
        lyingSnowOnScreen()
        snowOnAButton()
        closedWindow()
        hangingPlanet()
    }

    private static func season() {
        func isSeason(_ day: String, in zone: String = "Europe/Riga") -> Bool {
            let parser = ISO8601DateFormatter()
            return NewYearSeason.contains(parser.date(from: day)!, timeZone: TimeZone(identifier: zone)!)
        }
        for (day, expected) in [
            ("2026-12-14T23:59:59+02:00", false), ("2026-12-15T00:00:00+02:00", true), ("2026-12-31T23:59:59+02:00", true),
            ("2027-01-01T00:00:00+02:00", true), ("2027-01-14T23:59:59+02:00", true), ("2027-01-15T00:00:00+02:00", false),
            ("2027-02-01T12:00:00+02:00", false), ("2027-07-10T12:00:00+03:00", false), ("2027-11-20T12:00:00+02:00", false)
        ] {
            check("new year: season on \(day)", isSeason(day) == expected)
        }
        check("new year: the season starts by the clock of this Mac", !isSeason("2026-12-15T00:00:00+02:00", in: "America/New_York"))
    }

    // MARK: - Falling snow

    /// The numbers come from the snow of Phencord itself, `docs/site/snow.js` in its repository.
    private static func snowField() {
        guard let field = SnowField(over: size) else { return check("new year: snow over a window", false) }
        let flakes = field.flakes
        check("new year: the field is a little larger than the window", field.width == 1152 && field.height == 896, "\(field)")
        check("new year: as many flakes as in Phencord", flakes.count == 145, "\(flakes.count)")
        guard flakes.count == 145 else { return }
        let sizes: [(width: Double, height: Double, count: Int)] = [(1440, 900, 194), (3840, 2160, 780), (90_000, 90_000, 780)]
        for (width, height, count) in sizes {
            let there = SnowField(over: CGSize(width: width, height: height))?.flakes.count
            check("new year: flakes over \(Int(width)) by \(Int(height))", there == count, "\(there ?? 0)")
        }
        let known: [(number: Int, kind: Int, x: Double, y: Double)] = [
            (0, 0, -37.4093, 412.9344), (1, 0, -24.5641, 62.7487), (37, 1, 698.0675, 588.7343), (90, 3, 883.8334, -4.8051),
            (144, 5, 1252.1142, 513.1136)
        ]
        for (number, kind, x, y) in known {
            let place = flakes[number].place(after: 77.7)
            check("new year: flake \(number) is where Phencord has it", flakes[number].kind == kind && hypot(place.x - x, place.y - y) < 0.01, "\(place)")
        }
        check("new year: the same question has the same answer", SnowField.dice(0, 0) == 0 && abs(SnowField.dice(1, 2) - 0.2357696294784546) < 1e-9
            && abs(SnowField.dice(3 << 32 | 5, 4) - 0.6575033068656921) < 1e-9)

        check("new year: a pulled corner does not change the snow", SnowField(over: CGSize(width: 1089, height: 833)) == field
            && SnowField(over: CGSize(width: 1153, height: 896)) != field)
        let wide = Set(SnowField(over: CGSize(width: 1900, height: 864))?.flakes ?? [])
        check("new year: a wider window has the same flakes and some more", wide.count > flakes.count * 3 / 2 && flakes.allSatisfy(wide.contains))
        let wrong = [CGSize(width: 0, height: 0), CGSize(width: 800, height: 0), CGSize(width: -100, height: 800), CGSize(width: Double.nan, height: 800), CGSize(width: 800, height: Double.infinity)]
        check("new year: no snow over a window without a size", wrong.allSatisfy { SnowField(over: $0) == nil })

        var jumps = 0
        for start in [0.0, 41.3, 2_592_000.0] {
            var before = flakes.map { $0.place(after: start) }
            for frame in 1...300 {
                let now = flakes.map { $0.place(after: start + Double(frame) / 60) }
                for (number, (old, new)) in zip(before, now).enumerated() {
                    let half = SnowField.kinds[flakes[number].kind].half
                    // Only a flake that is out of sight begins again
                    let isNew = old.y - half > 863 && new.y + half < 1
                    if !isNew, !(0.1...1).contains(new.y - old.y) || abs(new.x - old.x) > 0.4 { jumps += 1 }
                }
                before = now
            }
        }
        check("new year: flakes fall without a jump", jumps == 0, "\(jumps)")

        var fields = Array(repeating: 0, count: 16)
        for moment in 0..<40 {
            for flake in flakes.map({ $0.place(after: Double(moment) * 97) }) where CGRect(origin: .zero, size: size).contains(flake) {
                fields[Int(flake.y / size.height * 4) * 4 + Int(flake.x / size.width * 4)] += 1
            }
        }
        check("new year: snow is everywhere and nowhere in heaps", fields.min()! * 4 > fields.max()! * 3, "\(fields)")
    }

    private static func flakeShapes() {
        for (number, kind) in SnowField.kinds.enumerated() {
            let pixel = 0.5 / kind.half
            let turns = (0..<64).map { Double($0) * .pi / 32 }
            // Where the flake ends in every direction
            let reach = turns.map { turn in
                Array(stride(from: 0.0, through: 1.4, by: 0.005)).last { kind.cover(x: $0 * cos(turn), y: $0 * sin(turn), pixel: pixel) >= 0.5 } ?? 0
            }
            check("new year: flake \(number) is whole in the middle and gone outside", kind.cover(x: 0, y: 0, pixel: pixel) == 1
                && turns.allSatisfy { kind.cover(x: 1.3 * cos($0), y: 1.3 * sin($0), pixel: pixel) == 0 })
            check("new year: flake \(number) is as large as it says", (0.95...1.01).contains(reach.max()!), "\(reach.max()!)")
            check("new year: flake \(number) is uneven", reach.max()! > 1.4 * reach.min()!, "\(reach.min()!) \(reach.max()!)")
        }
        check("new year: a larger flake falls faster", zip(SnowField.kinds, SnowField.kinds.dropFirst()).allSatisfy { $0.half < $1.half && $0.speed < $1.speed })
    }

    private static func melting() {
        let bar = CGRect(x: 331, y: 18, width: 438, height: 49)
        let planet = SnowMelting(shelters: [bar, CGRect(x: 416, y: 540, width: 268, height: 110)])
        check("new year: no snow under a text", planet.visibility(at: CGPoint(x: 500, y: 40)) == 0 && planet.visibility(at: CGPoint(x: 331, y: 18)) == 0)
        check("new year: snow falls on around a shelter", planet.visibility(at: CGPoint(x: 500, y: 300)) == 1 && planet.visibility(at: CGPoint(x: 100, y: 40)) == 1)
        let list = SnowMelting(line: 64, shelters: [bar])
        check("new year: shelters below the melting line do not change it", SnowMelting(line: 64, shelters: [bar, CGRect(x: 416, y: 540, width: 268, height: 110)]) == list)
        check("new year: snow falls above a list", list.visibility(at: CGPoint(x: 100, y: 10)) == 1)
        check("new year: no snow in a list", stride(from: 64.0, to: 864, by: 10).allSatisfy { list.visibility(at: CGPoint(x: 100, y: $0)) == 0 })
        for (name, melting, from, to) in [("a list", list, CGPoint(x: 100, y: 0), CGPoint(x: 100, y: 90)), ("a text", planet, CGPoint(x: 500, y: 300), CGPoint(x: 500, y: 60))] {
            let steps = (0...200).map { melting.visibility(at: CGPoint(x: from.x, y: from.y + (to.y - from.y) * Double($0) / 200)) }
            check("new year: snow melts softly at \(name)", zip(steps, steps.dropFirst()).allSatisfy { $1 <= $0 && $0 - $1 < 0.08 } && steps.first == 1 && steps.last == 0)
        }
        check("new year: a small mask is enough", list.picture(size: size).map { $0.width == 276 && $0.height == 216 } == true)
    }

    // MARK: - Lying snow

    private static let cap = SnowEdge(width: 400, grounds: [0], heights: [12])
    private static let frame: Float = 1.0 / 60

    private static func depths(_ pile: SnowPile, _ places: [Float]) -> [Float] {
        places.map { pile.depth(at: $0, width: cap.width) }
    }

    private static func areClose(_ some: [Float], _ others: [Float]) -> Bool {
        some.count == others.count && zip(some, others).allSatisfy { abs($0 - $1) < 0.002 }
    }

    private static func pile() {
        var pile = SnowPile(depth: 0, seed: 1)
        var before: Float = 0, step: Float = 1
        for part in 1...19 {
            pile.grow(SnowPile.timeToGrow / 20, on: cap)
            let now = pile.depth(at: 200, width: 400)
            check("new year: snow grows and gets slower, \(part)", !pile.isFull && now > before && now - before < step, "\(before) \(now)")
            (before, step) = (now, now - before)
        }
        pile.grow(SnowPile.timeToGrow / 10, on: cap)
        check("new year: a pile is full after 14 seconds", pile.isFull && pile.pace(on: cap) == 0)
        var half = SnowPile(depth: 0, seed: 1)
        half.grow(7, on: cap)
        check("new year: three quarters of the snow come in the first half", abs(half.depth(at: 1, width: 400) - 0.75) < 0.001)
        for seconds in [Float.nan, -1, 0, .infinity] { half.grow(seconds, on: cap) }
        check("new year: no wrong time changes a pile", abs(half.depth(at: 1, width: 400) - 0.75) < 0.001)
    }

    private static func sweptPile() {
        let places: [Float] = [85, 90, 95, 130, 170, 175, 180]
        var pile = SnowPile(seed: 7)
        check("new year: the mouse takes snow with it", pile.sweep(from: CGPoint(x: 100, y: -4), to: CGPoint(x: 160, y: -4), seconds: frame, on: cap))
        check("new year: a swept pile is like in Phencord", areClose(depths(pile, places), [1, 0.6238, 0.0914, 0, 0.3304, 0.8779, 1]), "\(depths(pile, places))")
        check("new year: steep snow moves faster than it grows", abs(pile.pace(on: cap) - 0.2446) < 0.002, "\(pile.pace(on: cap))")
        for _ in 0..<60 { pile.grow(frame, on: cap) }
        check("new year: a hole after a second", areClose(depths(pile, places), [0.9708, 0.6876, 0.2778, 0.1378, 0.4642, 0.8726, 0.9977]), "\(depths(pile, places))")
        for _ in 0..<300 { pile.grow(frame, on: cap) }
        check("new year: a hole after six seconds", areClose(depths(pile, places), [0.9912, 0.9269, 0.8124, 0.6735, 0.8716, 0.9682, 0.9991]), "\(depths(pile, places))")
        for _ in 0..<485 { pile.grow(frame, on: cap) }
        check("new year: a hole is gone after 14 seconds", pile.isFull)

        var fast = SnowPile(seed: 1)
        _ = fast.sweep(from: CGPoint(x: -50, y: -3), to: CGPoint(x: 450, y: -3), seconds: frame, on: cap)
        check("new year: a fast mouse leaves no gaps", stride(from: Float(0), to: 400, by: 1).allSatisfy { fast.depth(at: $0, width: 400) == 0 })
        var through = SnowPile(seed: 1)
        _ = through.sweep(from: CGPoint(x: 200, y: -300), to: CGPoint(x: 200, y: 300), seconds: frame, on: cap)
        check("new year: a mouse from above goes through", through.depth(at: 200, width: 400) == 0 && through.depth(at: 230, width: 400) == 1)

        var still = SnowPile(seed: 1)
        let away: [(from: Double, to: Double, y: Double)] = [(10, 390, 30), (10, 390, -40), (-90, -20, -4), (430, 500, -4), (.nan, 300, -4)]
        for way in away {
            let isSwept = still.sweep(from: CGPoint(x: way.from, y: way.y), to: CGPoint(x: way.to, y: way.y), seconds: frame, on: cap)
            check("new year: snow stays when the mouse is somewhere else", !isSwept, "\(way)")
        }
        check("new year: nothing falls off a pile that nobody touched", still.isFull && still.grains.isEmpty)

        let wide = SnowEdge(width: 800, grounds: [0], heights: [12])
        _ = pile.sweep(from: CGPoint(x: 180, y: -4), to: CGPoint(x: 220, y: -4), seconds: frame, on: cap)
        _ = pile.sweep(from: CGPoint(x: 80, y: -4), to: CGPoint(x: 90, y: -4), seconds: frame, on: wide)
        check("new year: a hole stays in a pill that got wider", pile.depth(at: 400, width: 800) == 0 && pile.depth(at: 85, width: 800) == 0 && pile.depth(at: 200, width: 800) == 1)

        var nanTime = SnowPile(seed: 1)
        check("new year: nan step time still yields finite grains", nanTime.sweep(from: CGPoint(x: 100, y: -4), to: CGPoint(x: 160, y: -4), seconds: .nan, on: cap)
            && nanTime.grains.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.speed.x.isFinite && $0.speed.y.isFinite })
    }

    /// The mouse goes through a drift and leaves what is below it.
    private static func deepPile() {
        var edge = SnowEdge(width: 400, grounds: [60], heights: [50])
        edge.isDeep = true
        var pile = SnowPile(seed: 3)
        _ = pile.sweep(from: CGPoint(x: 100, y: 40), to: CGPoint(x: 300, y: 40), seconds: 0.2, on: edge)
        check("new year: a drift keeps the snow below the mouse", abs(pile.depth(at: 200, width: 400) - 0.4) < 0.01 && pile.depth(at: 20, width: 400) == 1, "\(pile.depth(at: 200, width: 400))")
        check("new year: the mouse goes over a hole", !pile.sweep(from: CGPoint(x: 150, y: 20), to: CGPoint(x: 250, y: 20), seconds: 0.2, on: edge))
        _ = pile.sweep(from: CGPoint(x: 200, y: 61), to: CGPoint(x: 210, y: 61), seconds: 0.1, on: edge)
        check("new year: at its lower end the mouse takes all of a drift", pile.depth(at: 205, width: 400) == 0)
    }

    private static func grains() {
        var pile = SnowPile(seed: 7)
        _ = pile.sweep(from: CGPoint(x: 100, y: -4), to: CGPoint(x: 160, y: -4), seconds: frame, on: cap)
        check("new year: swept snow falls in grains", pile.grains.count == SnowPile.mostGrains, "\(pile.grains.count)")
        check("new year: the first grain is that of Phencord", pile.grains.first.map {
            abs($0.x - 85.75) < 0.01 && abs($0.y + 11.8909) < 0.01 && abs($0.radius - 1.4399) < 0.001 && abs($0.speed.x - 95.3172) < 0.01 && abs($0.speed.y + 2.7719) < 0.01
        } == true, "\(pile.grains.first as Any)")
        let first = pile.grains.map(\.y).reduce(0, +) / Float(pile.grains.count)
        pile.fall(.nan)
        pile.fall(-1)
        for _ in 0..<20 { pile.fall(frame) }
        let then = pile.grains.map(\.y).reduce(0, +) / Float(pile.grains.count)
        check("new year: grains fall down and fade", then > first + 5 && pile.grains.allSatisfy { $0.alpha > 0 && $0.alpha < 1 }, "\(first) \(then)")
        for _ in 0..<60 { pile.fall(frame) }
        check("new year: grains are gone in a second", pile.grains.isEmpty)
    }

    /// Pixels of a picture as red, green, blue and alpha, from its upper left corner
    private static func pixels(_ picture: CGImage) -> [SIMD4<UInt8>] {
        var pixels = [SIMD4<UInt8>](repeating: .zero, count: picture.width * picture.height)
        pixels.withUnsafeMutableBytes {
            SnowStages.canvas($0.baseAddress, picture.width, picture.height)?
                .draw(picture, in: CGRect(x: 0, y: 0, width: picture.width, height: picture.height))
        }
        return pixels
    }

    private static func stages() {
        let shape = SnowCap.button.shape, art = SnowArt.cap(shape), width = 268.0
        guard let full = shape.picture(width: width, above: art.above, below: art.below, scale: 2),
              var stages = SnowStages(of: full, scale: 2, shadow: nil, ground: { (art.above + shape.edge((Double($0) + 0.5) / 2, width: width)) * 2 }),
              var shaded = SnowStages(of: full, scale: 2, shadow: SnowCap.shadow(scale: 2), ground: { (art.above + shape.edge((Double($0) + 0.5) / 2, width: width)) * 2 })
        else { return check("new year: a snow cap has stages", false) }
        check("new year: a full cap is the picture itself", stages.picture { _ in 1 }.map(pixels) == pixels(full))
        check("new year: the same picture is not drawn again", stages.picture { _ in 1 } == nil && stages.picture { _ in 0.998 } == nil)
        /// How many pixels are snow above the edge and below it, and the darkness under them
        func amounts(_ depth: Float) -> (above: Double, below: Double, dark: Double) {
            guard let snow = stages.picture({ _ in depth }).map(pixels), let all = shaded.picture({ _ in depth }).map(pixels) else { return (0, 0, 0) }
            var above = 0.0, below = 0.0, dark = 0.0
            for (at, pixel) in snow.enumerated() {
                let x = (Double(at % full.width) + 0.5) / 2, y = (Double(at / full.width) + 0.5) / 2 - art.above
                if y < shape.edge(x, width: width) + 1 { above += Double(pixel.w) / 255 } else { below += Double(pixel.w) / 255 }
                dark += Double(all[at].w) / 255 - Double(pixel.w) / 255
            }
            return (above, below, dark)
        }
        let steps = [0, 0.1, 0.2, 0.35, 0.65, 0.9, 1].map { amounts(Float($0)) }
        check("new year: no snow without any depth", steps[0].above == 0 && steps[0].below == 0 && steps[0].dark == 0, "\(steps[0])")
        check("new year: a thin layer comes first and has no drips", steps[1].above > 0 && steps[2].above > steps[1].above && steps[2].below < steps[6].below * 0.02, "\(steps[1]) \(steps[2])")
        check("new year: then the hills grow and drips hang down", steps[4].above > steps[3].above * 1.4 && steps[4].below > steps[6].below * 0.1 && steps[5].below > steps[4].below * 1.5, "\(steps)")
        check("new year: there is more of everything with every stage", zip(steps, steps.dropFirst()).allSatisfy { $0.above < $1.above && $0.below <= $1.below && $0.dark < $1.dark * 1.01 }, "\(steps)")
        check("new year: thin snow throws little shadow", steps[1].dark < steps[6].dark * 0.6, "\(steps.map(\.dark))")

        // How high the snow is in each column while its depth is the same everywhere
        let half = stages.picture { _ in 0.5 }.map(pixels) ?? []
        let parts = stride(from: 40, to: full.width - 40, by: 4).map { x -> Float in
            let rows = (0..<full.height).filter { half[$0 * full.width + x].w > 127 && Double($0) / 2 < art.above }.count
            return Float(rows) / stages.heights[x]
        }
        check("new year: hills rise faster than hollows", parts.max()! - parts.min()! > 0.08 && parts.allSatisfy { $0 > 0.35 && $0 < 0.65 }, "\(parts.min()!) \(parts.max()!)")

        // A hole on one side does not change the other one
        let hole = stages.picture { $0 < full.width / 2 ? 0 : 1 }.map(pixels) ?? [], whole = pixels(full)
        check("new year: only the swept place changes", hole.indices.allSatisfy { $0 % full.width < full.width / 2 ? hole[$0].w == 0 : hole[$0] == whole[$0] })
        check("new year: nan depth clears snow without crashing", stages.picture { _ in .nan }.map(pixels)?.allSatisfy { $0.w == 0 } == true)
        check("new year: a picture without snow has no stages", SnowStages(of: SnowStages.canvas(nil, 40, 20)!.makeImage()!, scale: 2) { _ in 10 } == nil)
    }

    private static func windowMotion() {
        var motion = WindowMotion()
        var frame = CGRect(x: 100, y: 500, width: 1101, height: 864)
        check("new year: the first frame is not a move", motion.change(to: frame, after: 1.0 / 60) == .zero)
        var velocity = CGVector.zero
        func move(_ steps: Int, dx: CGFloat = 0, dy: CGFloat = 0) {
            for _ in 0..<steps {
                frame.origin.x += dx
                frame.origin.y += dy
                let change = motion.change(to: frame, after: 1.0 / 60)
                velocity.dx += change.dx
                velocity.dy += change.dy
            }
        }
        move(30, dx: 10, dy: -5)
        check("new year: a window that goes right and down", abs(velocity.dx - 600) < 5 && abs(velocity.dy - 300) < 5, "\(velocity)")
        move(30)
        check("new year: a stopped window", hypot(velocity.dx, velocity.dy) < 5, "\(velocity)")
        for _ in 0..<30 {
            frame.origin.x -= 12
            frame.size.width += 12
            check("new year: a resized window does not shake the snow", hypot(motion.change(to: frame, after: 1.0 / 60).dx, 0) < 5)
        }
        frame.origin.x += 4000
        let jump = motion.change(to: frame, after: 1.0 / 60)
        check("new year: a jump to another display is not a storm", abs(jump.dx) <= 2500, "\(jump)")
    }

    private static func pendulum() {
        var ball = Pendulum()
        check("new year: an ornament hangs still", ball.isStill)
        ball.push(0.4)
        ball.step(0.2)
        check("new year: a pushed ornament goes where it is pushed", ball.angle > 0.02 && !ball.isStill)
        var turns = 0, last = ball.angle, seconds = 0.2
        while !ball.isStill, seconds < 60 {
            ball.step(1.0 / 60)
            seconds += 1.0 / 60
            if ball.angle * last < 0 { turns += 1 }
            if ball.angle != 0 { last = ball.angle }
        }
        check("new year: an ornament swings and calms down", turns >= 4 && seconds < 20 && ball.angle == 0, "\(turns) turns in \(seconds) s")

        ball.push(500)
        var widest = 0.0
        for _ in 0..<120 {
            ball.step(1.0 / 60)
            widest = max(widest, abs(ball.angle))
        }
        check("new year: an ornament never flies over its thread", widest < 0.6, "\(widest)")

        var held = Pendulum()
        held.pull(to: 200)
        for _ in 0..<60 { held.step(1.0 / 60) }
        let pulled = held.angle
        check("new year: a hand pulls an ornament to its side", pulled > 0.1 && pulled < 0.35 && !held.isStill, "\(pulled)")
        held.pull(to: 100_000)
        for _ in 0..<60 { held.step(1.0 / 60) }
        check("new year: a hand cannot tear an ornament off", held.angle < 0.35, "\(held.angle)")
        held.release()
        for _ in 0..<55 { held.step(1.0 / 60) }
        check("new year: a released ornament swings to the other side", held.angle < -0.05, "\(held.angle)")

        var slow = Pendulum(), fast = Pendulum()
        slow.push(1)
        fast.push(1)
        let differences = (0..<30).map { _ -> Double in
            slow.step(0.1)
            for _ in 0..<12 { fast.step(1.0 / 120) }
            return abs(slow.angle - fast.angle)
        }
        check("new year: rare frames do not change the swing", differences.allSatisfy { $0 < 0.004 }, "\(differences)")
    }

    private static func tree() {
        check("new year: the tree is dark before a cleanup", StarTree.litStars(at: 0).isEmpty && StarTree.litStars(at: -1).isEmpty)
        check("new year: the whole tree is lit after a cleanup", StarTree.litStars(at: 1).count == 15 && StarTree.litStars(at: 7).count == 15)
        let steps = stride(from: 0.0, through: 1, by: 0.01).map { StarTree.litStars(at: $0) }
        check("new year: a lit star stays lit", zip(steps, steps.dropFirst()).allSatisfy { $0.isSubset(of: $1) && $1.count - $0.count <= 1 })
        check("new year: the top star is the last one", steps.dropLast().allSatisfy { !$0.contains(0) } && steps.last?.contains(0) == true)
    }

    private static func snowCap() {
        for (cap, width) in [(SnowCap.bar, 438.0), (.button, 268), (.button, 420)] {
            let shape = cap.shape
            let path = shape.path(in: CGRect(x: 0, y: 0, width: width, height: 1)), box = path.boundingRect
            check("new year: a snow cap lies on its pill \(Int(width))", !path.isEmpty
                && box.minX > shape.inset - 3 && box.maxX < width - shape.inset + 3
                && box.minY > -shape.height * 1.5 && box.minY < -shape.height * 0.7
                && box.maxY < shape.corner + 2, "\(box)")
            check("new year: a snow cap keeps its shape \(Int(width))", path == shape.path(in: CGRect(x: 0, y: 0, width: width, height: 1)))
        }
        check("new year: a tiny pill has no snow", SnowCap.button.shape.path(in: CGRect(x: 0, y: 0, width: 30, height: 1)).isEmpty)
    }

    private static func wait() async {
        CATransaction.flush()
        try? await Task.sleep(for: .milliseconds(20))
    }

    private static func hiddenWindow(_ size: CGSize) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(origin: CGPoint(x: -20_000, y: -20_000), size: size), styleMask: [], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        return window
    }

    /// The layers of the snowfall in a window outside of every screen. Core Animation moves them on its own.
    private static func snowOnScreen() async {
        let window = hiddenWindow(size), scene = NewYearScene(), snow = SnowfallNSView(scene: scene)
        window.contentView = snow
        snow.pace = .calm
        snow.layoutSubtreeIfNeeded()
        guard let glass = snow.layer?.sublayers?.first, let snowfall = glass.sublayers?.first else { return check("new year: snow has its layers", false) }
        let flakes = snowfall.sublayers ?? [], falls = snow.field?.flakes ?? []
        check("new year: every flake is a layer", flakes.count == 145 && falls.count == 145, "\(flakes.count)")
        check("new year: a flake has two moves for ever", flakes.allSatisfy { flake in
            guard let fall = flake.animation(forKey: "fall") as? CABasicAnimation, let turn = flake.animation(forKey: "turn") as? CABasicAnimation else { return false }
            return flake.animationKeys()?.count == 2 && [fall, turn].allSatisfy { $0.repeatCount == .infinity && !$0.isRemovedOnCompletion && $0.preferredFrameRateRange.maximum == 60 }
        })
        // What Core Animation makes of a layer has to be where the numbers say
        let off = zip(flakes, falls).map { flake, fall -> Double in
            guard let fallen = flake.animation(forKey: "fall") as? CABasicAnimation, let turned = flake.animation(forKey: "turn") as? CABasicAnimation else { return .infinity }
            func value(_ move: CABasicAnimation, after seconds: Double) -> Double {
                let from = move.fromValue as? Double ?? .nan, to = move.toValue as? Double ?? .nan
                return from + (to - from) * ((move.timeOffset + seconds) / move.duration).truncatingRemainder(dividingBy: 1)
            }
            let angle = value(turned, after: 77.7), y = value(fallen, after: 77.7), side = flake.bounds.width
            let arm = CGVector(dx: (0.5 - flake.anchorPoint.x) * side, dy: (0.5 - flake.anchorPoint.y) * side)
            let down = y + arm.dx * sin(angle) + arm.dy * cos(angle)
            let across = flake.position.x + arm.dx * cos(angle) - arm.dy * sin(angle) + down * snowfall.sublayerTransform.m21
            let place = fall.place(after: 77.7)
            return hypot(place.x - across, place.y - down)
        }
        check("new year: the layers fall as the numbers say", off.allSatisfy { $0 < 0.001 }, "\(off.max() ?? 0)")
        check("new year: a snowfall needs no frames of the app", snow.rate == 0)

        // The clock of the flakes stands still behind another window and goes on from there
        func now() -> CFTimeInterval { snowfall.convertTime(CACurrentMediaTime(), from: nil) }
        snow.pace = .drowsy
        let stopped = now()
        usleep(60_000)
        check("new year: snow stops in the air behind another window", now() == stopped && snowfall.speed == 0 && !snowfall.isHidden)
        snow.pace = .calm
        check("new year: snow goes on from where it was", abs(now() - stopped) < 0.03 && snowfall.speed == 1, "\(now() - stopped)")
        snow.pace = .still
        check("new year: no flakes hang in the air with less motion", snowfall.isHidden && snowfall.speed == 0)
        snow.pace = .paused
        check("new year: a hidden window has no moving snow", snowfall.speed == 0 && snow.rate == 0)
        snow.pace = .calm
        check("new year: snow comes back", !snowfall.isHidden && snowfall.speed == 1)

        window.setContentSize(CGSize(width: 1300, height: 700))
        snow.layoutSubtreeIfNeeded()
        let wide = snowfall.sublayers ?? []
        check("new year: the flakes stay while a window gets another size", wide.count > flakes.count && flakes.allSatisfy { flake in wide.contains { $0 === flake } }, "\(wide.count)")
        check("new year: the snow fills all of the window", glass.bounds.size == snow.bounds.size && glass.mask?.frame == snow.bounds && glass.masksToBounds)
        let mask = glass.mask?.contents as AnyObject
        snow.melting = SnowMelting(line: 64)
        check("new year: the snow melts softly on another screen", glass.mask?.contents as AnyObject !== mask && glass.mask?.animation(forKey: "melt") != nil)
        for _ in 0..<100 where glass.bounds.height != 64 { await wait() }
        check("new year: only a strip of snow is drawn above a list", glass.bounds.size == CGSize(width: 1300, height: 64), "\(glass.bounds)")
        snow.melting = SnowMelting()
        check("new year: all of the window has snow again", glass.bounds.size == snow.bounds.size)
        // A superseded soft melt must not clip glass.bounds early while the newer fade runs
        let bar = CGRect(x: 331, y: 18, width: 438, height: 49)
        snow.melting = SnowMelting(line: 64)
        await wait()
        snow.melting = SnowMelting(line: 64, shelters: [bar])
        await wait()
        check("new year: a superseded soft melt does not snap glass height early", glass.bounds.height == snow.bounds.height, "\(glass.bounds)")
        for _ in 0..<100 where glass.bounds.height != 64 { await wait() }
        check("new year: the latest soft melt still clips when it finishes", glass.bounds.size == CGSize(width: 1300, height: 64), "\(glass.bounds)")
        // A resize during a soft melt cancels the in-flight animation and settles bounds immediately
        snow.melting = SnowMelting()
        await wait()
        snow.melting = SnowMelting(line: 64)
        window.setContentSize(CGSize(width: 1200, height: 700))
        snow.layoutSubtreeIfNeeded()
        check("new year: resize clears in-flight melt animation and applies line", glass.mask?.animation(forKey: "melt") == nil && glass.bounds.size == CGSize(width: 1200, height: 64), "\(glass.bounds)")
        window.contentView = nil
    }

    /// A pile in a window, swept by the mouse of the checks. The real one stays where it is.
    private static func lyingSnowOnScreen() {
        let window = hiddenWindow(size), scene = NewYearScene(), snow = SnowfallNSView(scene: scene)
        let bar = LyingSnowNSView(art: .cap(SnowCap.bar.shape), scene: scene), drift = LyingSnowNSView(art: .drift(share: 1), scene: scene)
        snow.addSubview(bar)
        snow.addSubview(drift)
        window.contentView = snow
        bar.frame = CGRect(x: 330, y: 2, width: 441, height: bar.art.above + bar.art.below)
        drift.frame = CGRect(x: 0, y: size.height - drift.art.above, width: size.width, height: drift.art.above)
        snow.pace = .calm
        snow.layoutSubtreeIfNeeded()
        check("new year: snow lies there with the window", bar.pile.isFull && drift.pile.isFull && bar.layer?.sublayers?.first?.contents != nil && drift.layer?.sublayers?.first?.contents != nil)
        check("new year: snow that nobody touched needs no frames", scene.rate == 0 && snow.rate == 0)
        check("new year: the snow is as high as its picture", abs(drift.edge.tallest - 63) < 4 && (9...13).contains(bar.edge.tallest), "\(drift.edge.tallest) \(bar.edge.tallest)")

        let start = CACurrentMediaTime()
        func mouse(_ from: CGPoint, _ to: CGPoint, at now: Double) -> Bool {
            scene.sweep(from: snow.convert(from, to: nil), to: snow.convert(to, to: nil), seconds: 0.1, at: start + now)
        }
        func depth(_ x: Float) -> Float { bar.pile.depth(at: x, width: bar.edge.width) }
        /// So many seconds with 20 frames in each of them
        func frames(from: Double, to: Double) {
            for frame in 1...Int(((to - from) * 20).rounded()) { scene.step(0.05, change: .zero, at: start + from + Double(frame) / 20) }
        }
        let onBar = 2 + bar.art.above - 4
        check("new year: the mouse goes past the snow", !mouse(CGPoint(x: 400, y: 300), CGPoint(x: 700, y: 300), at: 0))
        check("new year: the mouse sweeps the bar", mouse(CGPoint(x: 430, y: onBar), CGPoint(x: 530, y: onBar), at: 0) && depth(150) == 0 && depth(300) == 1 && drift.pile.isFull)
        check("new year: falling grains need every frame", bar.rate == 60 && drift.rate == 0 && scene.rate == 60)
        frames(from: 0, to: 2)
        check("new year: growing snow needs few frames", bar.pile.grains.isEmpty && (10...30).contains(scene.rate), "\(scene.rate)")
        check("new year: a hole grows back slowly", depth(150) > 0.2 && depth(150) < 0.35, "\(depth(150))")

        // Nothing was drawn for a while when the mouse comes again. The new hole must not get the snow of that time.
        check("new year: the mouse sweeps growing snow", mouse(CGPoint(x: 630, y: onBar), CGPoint(x: 660, y: onBar), at: 8))
        check("new year: what fell before a sweep lies there first", depth(150) > 0.75, "\(depth(150))")
        scene.step(0.02, change: .zero, at: start + 8.02)
        check("new year: a new hole does not jump", depth(315) < 0.02, "\(depth(315))")

        // A window behind another one keeps its snow as it is
        let before = depth(315)
        snow.pace = .drowsy
        scene.step(0.1, change: .zero, at: start + 60)
        snow.pace = .calm
        scene.step(0.1, change: .zero, at: start + 100)
        check("new year: snow does not grow behind another window", depth(315) == before, "\(before) \(depth(315))")
        frames(from: 100, to: 114.5)
        check("new year: full snow needs no frames again", bar.pile.isFull && scene.rate == 0)

        check("new year: the mouse goes through the drift", mouse(CGPoint(x: 300, y: size.height - 30), CGPoint(x: 500, y: size.height - 30), at: 120) && !drift.pile.isFull && bar.pile.isFull)
        snow.pace = .still
        check("new year: with less motion the snow lies still", drift.pile.isFull && drift.pile.grains.isEmpty && scene.rate == 0
            && !mouse(CGPoint(x: 300, y: size.height - 30), CGPoint(x: 500, y: size.height - 30), at: 121) && drift.pile.isFull)
        check("new year: snow lets every press through", bar.hitTest(CGPoint(x: 400, y: 15)) == nil && drift.hitTest(CGPoint(x: 400, y: size.height - 10)) == nil && snow.hitTest(CGPoint(x: 5, y: 5)) == nil)
        check("new year: drift cache lives on scene and clears when paused", scene.lastDrift != nil)
        snow.pace = .paused
        check("new year: paused scene releases drift cache", scene.lastDrift == nil)
        bar.frame = CGRect(x: 330, y: 2, width: 30, height: bar.art.above + bar.art.below)
        bar.layoutSubtreeIfNeeded()
        check("new year: tiny cap clears stale layer contents", bar.layer?.sublayers?.first?.contents == nil)
        window.contentView = nil
    }

    /// A button gets a bit larger under the mouse. Its snow goes along and does not take the press.
    private static func snowOnAButton() {
        for scale in [1.0, 1.015] {
            let window = hiddenWindow(CGSize(width: 400, height: 200))
            let host = NSHostingView(rootView: Capsule().frame(width: 268, height: 46).overlay(alignment: .top) { SnowCap.button }.scaleEffect(scale)
                .frame(width: 400, height: 200).environment(\.newYearScene, NewYearScene()))
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            guard let snow = views(of: LyingSnowNSView.self, in: host).first else {
                check("new year: snow on a button", false)
                continue
            }
            let edge = snow.convert(CGPoint(x: 134, y: snow.art.above), to: nil)
            check("new year: snow lies on its button, \(scale)", snow.bounds.width == 268 && hypot(edge.x - 200, edge.y - 100 - 23 * scale) < 0.6, "\(snow.bounds) \(edge)")
            check("new year: a button gets the press on its snow, \(scale)", !(host.hitTest(CGPoint(x: 200, y: 126)) is LyingSnowNSView) && !snow.mouseDownCanMoveWindow)
            window.contentView = nil
        }
    }

    /// Nothing listens to a window that is gone.
    private static func closedWindow() {
        weak var watch: WindowWatch?
        weak var view: SnowfallNSView?
        let window = hiddenWindow(size)
        let scene = NewYearScene()
        autoreleasepool {
            let snow = SnowfallNSView(scene: scene)
            snow.pace = .calm
            window.contentView = snow
            watch = snow.watch
            view = snow
            check("new year: the snow listens to its window", watch != nil && snow.rate == 0)
            NotificationCenter.default.post(name: NSWindow.willMoveNotification, object: hiddenWindow(size))
            check("new year: another window moves", snow.rate == 0)
            NotificationCenter.default.post(name: NSWindow.willMoveNotification, object: window)
            check("new year: ornaments get frames when the window moves", snow.rate == 60, "\(snow.rate)")
            for _ in 0..<5 {
                usleep(70_000)
                snow.advance(0.07)
            }
            check("new year: a window that stands still needs no frames", snow.rate == 0, "\(snow.rate)")
            window.contentView = nil
            check("new year: nobody listens to a window without snow", snow.watch == nil && watch == nil)
        }
        check("new year: the snow goes with its window", view == nil)

        // Deferred NSWindow starts with windowNumber <= 0 and must not trap
        let deferred = NSWindow(contentRect: NSRect(origin: CGPoint(x: -20_000, y: -20_000), size: size), styleMask: [], backing: .buffered, defer: true)
        deferred.isReleasedWhenClosed = false
        let deferredSnow = SnowfallNSView(scene: NewYearScene())
        deferredSnow.pace = .calm
        deferred.contentView = deferredSnow
        deferredSnow.advance(0.05)
        check("new year: deferred window handles advance safely", deferred.windowNumber <= 0 && deferredSnow.watch != nil)
        deferred.contentView = nil
    }

    /// The planet of a window outside of every screen.
    private static func hangingPlanet() {
        for isOn in [true, false] {
            let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 400, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let scene = NewYearScene()
            let host = NSHostingView(rootView: PlanetSceneView(planet: .moon)
                .frame(width: 100, height: 100)
                .hangsAsOrnament(from: .windowEdge)
                .frame(width: 400, height: 400)
                .environment(\.newYearScene, scene)
                .environment(\.newYearLook, isOn))
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            guard let planet = views(of: SCNView.self, in: host).first else {
                check("new year: a planet in a window", false)
                continue
            }
            func frames(_ count: Int, change: CGVector = .zero) {
                for _ in 0..<count { scene.step(1.0 / 60, change: change, at: CACurrentMediaTime()) }
            }
            func place() -> NSPoint {
                host.layoutSubtreeIfNeeded()
                return planet.convert(NSPoint(x: 50, y: 50), to: nil)
            }
            let home = place()
            press(planet, in: window, .leftMouseDown, at: home)
            press(planet, in: window, .leftMouseDragged, at: NSPoint(x: home.x + 150, y: home.y))
            frames(30)
            let pulled = place()
            check("new year: a pulled planet, \(isOn)", isOn ? pulled.x > home.x + 15 && pulled.y > home.y : pulled == home, "\(home) \(pulled)")
            press(planet, in: window, .leftMouseUp, at: NSPoint(x: home.x + 150, y: home.y))
            frames(1200)
            check("new year: a released planet comes back, \(isOn)", hypot(place().x - home.x, place().y - home.y) < 0.5, "\(home) \(place())")
            check("new year: a planet that hangs still needs no frames, \(isOn)", !scene.isSwinging)
            frames(1, change: CGVector(dx: 800, dy: 0))
            frames(20)
            check("new year: a planet stays behind its window, \(isOn)", isOn ? place().x < home.x - 5 : place() == home, "\(home) \(place())")
            window.contentView = nil
        }
    }

    private static func press(_ planet: SCNView, in window: NSWindow, _ type: NSEvent.EventType, at point: NSPoint) {
        guard let event = NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ) else { return }
        switch type {
        case .leftMouseDown: planet.mouseDown(with: event)
        case .leftMouseDragged: planet.mouseDragged(with: event)
        default: planet.mouseUp(with: event)
        }
    }

    private static func views<T: NSView>(of type: T.Type, in view: NSView) -> [T] {
        ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { views(of: type, in: $0) }
    }
}
