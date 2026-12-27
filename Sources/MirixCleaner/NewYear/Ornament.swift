import Observation
import SwiftUI

/// Everything that moves in the New Year look of a window. The snowfall has the clock, the ornaments swing and the lying
/// snow grows by it.
@MainActor
final class NewYearScene {
    private let ornaments = NSHashTable<Ornament>.weakObjects()
    private let lyingSnow = NSHashTable<LyingSnowNSView>.weakObjects()
    weak var snow: SnowfallNSView?
    /// The last drift with its stages. It is large, and the screens with a drift come and go.
    var lastDrift: (share: Double, width: CGFloat, scale: CGFloat, stages: SnowStages)?

    var pace = SnowfallView.Pace.paused {
        didSet {
            if pace == .paused { lastDrift = nil }
            for snow in lyingSnow.allObjects { snow.timeStopped() }
        }
    }

    var isSwinging: Bool { ornaments.allObjects.contains { !$0.isStill } }

    /// Frames a second it needs now, none while nothing moves
    var rate: Int {
        lyingSnow.allObjects.reduce(isSwinging ? 60 : 0) { max($0, $1.rate) }
    }

    func add(_ ornament: Ornament) {
        ornament.scene = self
        ornaments.add(ornament)
    }

    func remove(_ ornament: Ornament) {
        ornaments.remove(ornament)
    }

    func add(_ snow: LyingSnowNSView) {
        lyingSnow.add(snow)
    }

    func remove(_ snow: LyingSnowNSView) {
        lyingSnow.remove(snow)
    }

    /// `change` is how the velocity of the window has changed since the last frame.
    func step(_ seconds: Double, change: CGVector, at now: CFTimeInterval) {
        for ornament in ornaments.allObjects { ornament.step(seconds, change: change) }
        for snow in lyingSnow.allObjects { snow.step(seconds, at: now) }
    }

    /// The mouse went from one place of the window to another. Returns whether it took some snow with it.
    func sweep(from: NSPoint, to: NSPoint, seconds: Double, at now: CFTimeInterval) -> Bool {
        guard pace == .calm else { return false }
        return lyingSnow.allObjects.reduce(false) { $1.sweep(from: from, to: to, seconds: seconds, at: now) || $0 }
    }
}

/// A planet that hangs like a New Year ornament: it swings when the window moves, when a hand pulls it, and when it is pushed.
@MainActor
@Observable
final class Ornament {
    /// In radians, a positive one is to the right
    private(set) var angle = 0.0
    /// From the top of the thread to the middle of the planet
    @ObservationIgnored fileprivate(set) var length: CGFloat = 1
    @ObservationIgnored fileprivate weak var scene: NewYearScene?
    @ObservationIgnored private var pendulum = Pendulum()
    @ObservationIgnored private var lastPushWasRight = false

    var isStill: Bool { pendulum.isStill }

    func pull(by distance: CGFloat) {
        pendulum.pull(to: distance)
        scene?.snow?.updateRate()
    }

    func release() {
        pendulum.release()
        scene?.snow?.updateRate()
    }

    func push() {
        lastPushWasRight.toggle()
        pendulum.push(lastPushWasRight ? 0.32 : -0.32)
        scene?.snow?.updateRate()
    }

    fileprivate func step(_ seconds: Double, change: CGVector) {
        // The ball stays where it was while its window runs away
        pendulum.push(-1.6 * tanh(change.dx * 0.2 / length / 1.6))
        pendulum.step(seconds)
        if angle != pendulum.angle { angle = pendulum.angle }
    }
}

private struct NewYearSceneKey: EnvironmentKey {
    static let defaultValue: NewYearScene? = nil
}

private struct OrnamentKey: EnvironmentKey {
    static let defaultValue: Ornament? = nil
}

extension EnvironmentValues {
    var newYearScene: NewYearScene? {
        get { self[NewYearSceneKey.self] }
        set { self[NewYearSceneKey.self] = newValue }
    }

    /// The ornament that a planet below is a part of.
    var ornament: Ornament? {
        get { self[OrnamentKey.self] }
        set { self[OrnamentKey.self] = newValue }
    }
}

/// What the thread of an ornament is tied to.
enum OrnamentHook {
    case navigationBar, windowEdge
}

extension View {
    /// Hangs a planet on a thread while the New Year look is on. Each time `isTouched` becomes true the planet is pushed.
    func hangsAsOrnament(from hook: OrnamentHook = .navigationBar, isTouched: Bool = false) -> some View {
        modifier(HangingModifier(hook: hook, isTouched: isTouched))
    }
}

private struct HangingModifier: ViewModifier {
    let hook: OrnamentHook
    let isTouched: Bool

    @Environment(\.newYearLook) private var isOn
    @Environment(\.newYearScene) private var scene
    @State private var ornament = Ornament()

    func body(content: Content) -> some View {
        content
            .environment(\.ornament, isOn ? ornament : nil)
            .modifier(SwingingOffset(ornament: isOn ? ornament : nil))
            .overlay {
                if isOn {
                    GeometryReader { geometry in
                        // The visible sphere takes 0.433 of the side of its view
                        let side = geometry.size.width, radius = side * 0.433
                        let top = side / 2 - radius
                        let drop = top + distanceToHook(geometry)
                        OrnamentHanger(ornament: ornament, radius: radius, drop: drop)
                            .position(x: side / 2, y: top - drop / 2)
                            .onChange(of: drop + radius, initial: true) { _, length in ornament.length = max(length, 1) }
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .transition(.opacity)
                }
            }
            .onAppear { scene?.add(ornament) }
            .onDisappear { scene?.remove(ornament) }
            .onChange(of: isTouched) { _, isTouched in
                if isTouched, isOn { ornament.push() }
            }
    }

    /// From the top of the planet's view up to where the thread is tied.
    private func distanceToHook(_ geometry: GeometryProxy) -> CGFloat {
        switch hook {
        case .navigationBar: geometry.frame(in: .named(MainWindowView.screenSpace)).minY + MainWindowView.navigationBarGap
        case .windowEdge: geometry.frame(in: .global).minY + 4
        }
    }
}

/// Moves the planet along the arc of its thread.
private struct SwingingOffset: ViewModifier {
    let ornament: Ornament?

    func body(content: Content) -> some View {
        let angle = ornament?.angle ?? 0, length = ornament?.length ?? 0
        content.offset(x: length * sin(angle), y: -length * (1 - cos(angle)))
    }
}

/// The thread, the ring and the metal cap over the top of a planet.
private struct OrnamentHanger: View {
    let ornament: Ornament
    let radius: CGFloat
    /// Length of the thread together with the ring and the cap
    let drop: CGFloat

    var body: some View {
        hanger
            .rotationEffect(.radians(-ornament.angle), anchor: UnitPoint(x: 0.5, y: 0))
    }

    private var hanger: some View {
        let width = radius * 0.3, height = radius * 0.15, ring = radius * 0.1
        return ZStack(alignment: .bottom) {
            Rectangle()
                .fill(Color(hex: 0xE8EEFB, opacity: 0.62))
                .frame(width: max(0.8, radius * 0.012), height: max(0, drop - height - ring * 1.5))
                .frame(maxHeight: .infinity, alignment: .top)
            Circle()
                .stroke(Self.metal, lineWidth: radius * 0.026)
                .frame(width: ring * 2, height: ring * 2)
                .offset(y: -height + ring * 0.45)
            ZStack(alignment: .top) {
                CapShape()
                    .fill(Self.metal)
                ForEach(1..<5) { groove in
                    Rectangle()
                        .fill(Color(hex: 0x39425E, opacity: 0.28))
                        .frame(width: radius * 0.01, height: height * 1.12)
                        .offset(x: width * (CGFloat(groove) * 0.2 - 0.5))
                }
                Ellipse()
                    .fill(Color(hex: 0xF4F7FF, opacity: 0.85))
                    .frame(width: width, height: height * 0.32)
                    .offset(y: -height * 0.2)
            }
            .frame(width: width * 1.1, height: height * 1.4)
            .offset(y: height * 0.4)
        }
        .frame(width: width * 1.2, height: max(drop, 1))
    }

    private static let metal = LinearGradient(
        stops: [
            .init(color: Color(hex: 0x6D7690), location: 0), .init(color: Color(hex: 0xCFD7E8), location: 0.2),
            .init(color: .white, location: 0.38), .init(color: Color(hex: 0xAEB8CF), location: 0.6),
            .init(color: Color(hex: 0x7A849E), location: 0.84), .init(color: Color(hex: 0x4F5873), location: 1)
        ],
        startPoint: .leading,
        endPoint: .trailing
    )

    /// A crimped cap, a little wider below. Its scalloped edge lies on the planet.
    private struct CapShape: Shape {
        func path(in rect: CGRect) -> Path {
            let slant = rect.width / 22, edge = rect.height * 0.886
            return Path { path in
                path.move(to: CGPoint(x: rect.minX + slant, y: 0))
                path.addQuadCurve(to: CGPoint(x: rect.maxX - slant, y: 0), control: CGPoint(x: rect.midX, y: -rect.height * 0.214))
                path.addLine(to: CGPoint(x: rect.maxX, y: edge))
                for scallop in 0..<6 {
                    let part = rect.width / 6
                    let middle = rect.maxX - part * (CGFloat(scallop) + 0.5), end = rect.maxX - part * CGFloat(scallop + 1)
                    path.addQuadCurve(to: CGPoint(x: end, y: edge), control: CGPoint(x: middle, y: rect.height * 1.114))
                }
                path.closeSubpath()
            }
        }
    }
}
