import AppKit
import SceneKit
import SwiftUI

/// The days of the New Year look, its snow and its ornaments.
@MainActor
enum NewYearChecks {
    private static let size = CGSize(width: 1101, height: 864)

    static func run() {
        season()
        quietSnow()
        shakenSnow()
        windowMotion()
        pendulum()
        tree()
        snowCap()
        snowOnScreen()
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

    private static func quietSnow() {
        var globe = SnowGlobe(size: size, seed: 5)
        for _ in 0..<(10 * 60 * 30) { globe.step(1.0 / 30) }
        let falling = globe.flakes.prefix(SnowGlobe.fallingLimit)
        check("new year: quiet snow stays in the window", falling.allSatisfy(isInside), "\(falling.filter { !isInside($0) }.map(\.position))")
        check("new year: quiet snow falls", falling.allSatisfy { $0.velocity.dy > 5 && $0.velocity.dy < 60 && abs($0.velocity.dx) < 20 })
        check("new year: quiet snow lies in the drift", globe.flakes.dropFirst(SnowGlobe.fallingLimit).allSatisfy(\.isLying))
        let columns = (0..<4).map { column in falling.filter { Int(max(0, min(3, $0.position.x / size.width * 4))) == column }.count }
        check("new year: quiet snow does not gather on one side", columns.allSatisfy { $0 > falling.count / 10 }, "\(columns)")

        globe.resize(to: CGSize(width: 920, height: 642))
        check("new year: snow fits a smaller window", falling.count == SnowGlobe.fallingLimit
            && globe.flakes.prefix(SnowGlobe.fallingLimit).allSatisfy { $0.position.x < 950 && $0.position.y < 670 })
        check("new year: a smaller window has less snow", globe.fallingCount < SnowGlobe(size: size, seed: 5).fallingCount)
        check("new year: a huge window does not have more flakes than there are",
              SnowGlobe(size: CGSize(width: 6000, height: 3000), seed: 5).fallingCount == SnowGlobe.fallingLimit)

        var empty = SnowGlobe(size: .zero, seed: 5)
        empty.step(1.0 / 30)
        empty.shake(by: CGVector(dx: 900, dy: 0))
        empty.resize(to: size)
        let rows = Set(empty.flakes.prefix(SnowGlobe.fallingLimit).map { Int($0.position.y / 100) })
        check("new year: snow fills a window that had no size", rows.count > 6 && empty.flakes.allSatisfy { $0.position.x.isFinite }, "\(rows)")
    }

    private static func shakenSnow() {
        var globe = SnowGlobe(size: size, seed: 5)
        for _ in 0..<600 {
            globe.shake(by: CGVector(dx: 0.9, dy: 0))
            globe.step(1.0 / 30)
        }
        check("new year: a tremble does not lift the drift", globe.flakes.dropFirst(SnowGlobe.fallingLimit).allSatisfy(\.isLying))
        globe.shake(by: CGVector(dx: 700, dy: 0))
        let drift = globe.flakes.prefix(SnowGlobe.fallingLimit).map(\.velocity.dx).reduce(0, +) / Double(SnowGlobe.fallingLimit)
        check("new year: snow stays behind a window that goes right", drift < -100, "\(drift)")

        // The window goes right for half a second and stops
        shake(&globe, 700)
        for _ in 0..<30 { globe.step(1.0 / 60) }
        shake(&globe, -1400)
        let highest = (0..<120).map { _ -> CGFloat in
            globe.step(1.0 / 60)
            return globe.flakes.dropFirst(SnowGlobe.fallingLimit).filter { !$0.isLying }.map(\.position.y).min() ?? size.height
        }.min() ?? size.height
        let flying = globe.flakes.dropFirst(SnowGlobe.fallingLimit).filter { !$0.isLying }.count
        check("new year: a shake lifts the snow of the drift", flying > SnowGlobe.lyingCount * 7 / 10, "\(flying)")
        check("new year: lifted snow flies high", highest < size.height / 2, "\(highest)")
        check("new year: whirling snow stays in the window", globe.flakes.allSatisfy(isInside))
        for _ in 0..<(90 * 30) { globe.step(1.0 / 30) }
        check("new year: the snow settles", globe.whirl == 0 && globe.flakes.dropFirst(SnowGlobe.fallingLimit).allSatisfy(\.isLying))

        for _ in 0..<200 { globe.shake(by: CGVector(dx: 9000, dy: -9000)) }
        globe.step(1.0 / 60)
        check("new year: no shake tears the snow apart", globe.whirl <= 1 && globe.flakes.allSatisfy { isInside($0) && hypot($0.velocity.dx, $0.velocity.dy) < 1500 })
    }

    /// In steps, like a window that a hand starts or stops
    private static func shake(_ globe: inout SnowGlobe, _ change: Double) {
        for _ in 0..<5 {
            globe.shake(by: CGVector(dx: change / 5, dy: 0))
            globe.step(1.0 / 60)
        }
    }

    private static func isInside(_ flake: SnowGlobe.Flake) -> Bool {
        flake.position.x >= -25 && flake.position.x <= size.width + 25 && flake.position.y >= -25 && flake.position.y <= size.height + 25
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

    /// The layers of the snow in a window outside of every screen. Its clock does not run there, the frames are made here.
    private static func snowOnScreen() {
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: size.width, height: size.height), styleMask: [], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let scene = NewYearScene()
        let snow = SnowfallNSView(scene: scene, seed: 5)
        window.contentView = snow
        snow.pace = .calm
        snow.layoutSubtreeIfNeeded()
        func visible() -> [CGPoint] {
            (snow.layer?.sublayers ?? []).filter { $0.opacity > 0.03 }.map(\.position)
        }
        func frames(_ count: Int, step: CGFloat = 0) {
            for _ in 0..<count {
                window.setFrameOrigin(NSPoint(x: window.frame.minX + step, y: window.frame.minY))
                snow.advance(1.0 / 60)
            }
        }
        check("new year: snow is there with the window", visible().count > 60, "\(visible().count)")
        frames(120)
        check("new year: snow falls over the whole planet screen", visible().contains { $0.y > size.height * 0.8 })

        let bar = CGRect(x: 331, y: 18, width: 438, height: 39)
        snow.shelters = [CGRect(x: 0, y: 700, width: 200, height: 100), bar]
        frames(60)
        let under = (0..<80).flatMap { _ -> [CGPoint] in
            frames(20)
            return visible().filter(bar.insetBy(dx: 12, dy: 12).contains)
        }
        check("new year: no snow under the tabs of the navigation bar", under.isEmpty, "\(under)")
        check("new year: snow falls on around a shelter", visible().contains { $0.y > 100 && $0.x > 331 && $0.x < 769 })

        snow.meltingLine = 64
        frames(120)
        let quiet = visible()
        check("new year: snow melts above a list", !quiet.isEmpty && quiet.allSatisfy { $0.y < 76 }, "\(quiet)")
        frames(30, step: 20)
        frames(20)
        check("new year: whirled snow flies over a list", visible().filter { $0.y > 100 }.count > 30, "\(visible().count)")
        frames(900)
        check("new year: whirled snow leaves a list", visible().allSatisfy { $0.y < 76 }, "\(visible())")
        snow.meltingLine = nil
        frames(60)
        check("new year: snow comes back to the planet screen", visible().contains { $0.y > size.height * 0.8 })
        window.contentView = nil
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
                for _ in 0..<count { scene.step(1.0 / 60, change: change) }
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
