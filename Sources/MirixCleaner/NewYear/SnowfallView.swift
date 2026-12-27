import AppKit
import SwiftUI

/// Calls back before a frame while its view is in a window. A rate of zero stops it.
@MainActor
final class FrameClock: NSObject {
    private weak var view: NSView?
    private let onFrame: @MainActor (_ seconds: Double) -> Void
    private var link: CADisplayLink?
    private var last: CFTimeInterval?

    init(view: NSView, onFrame: @escaping @MainActor (_ seconds: Double) -> Void) {
        self.view = view
        self.onFrame = onFrame
    }

    /// Frames a second
    var rate = 0 {
        didSet {
            guard rate != oldValue else { return }
            guard rate > 0, let view else { return stop() }
            if link == nil {
                link = view.displayLink(target: self, selector: #selector(tick))
                link?.add(to: .main, forMode: .common)
            }
            link?.preferredFrameRateRange = CAFrameRateRange(minimum: Float(rate), maximum: Float(rate), preferred: Float(rate))
        }
    }

    private func stop() {
        link?.invalidate()
        link = nil
        last = nil
    }

    @objc private func tick(_ link: CADisplayLink) {
        // The link holds this clock and would go on without its view
        guard view != nil else { return stop() }
        let seconds = last.map { link.timestamp - $0 } ?? 1 / Double(max(rate, 1))
        last = link.timestamp
        // After a pause the picture goes on from where it was
        onFrame(min(max(seconds, 0), 0.12))
    }
}

/// Quiet snow behind the content of the window.
struct SnowfallView: NSViewRepresentable {
    enum Pace {
        /// The window is hidden
        case paused
        /// The person asked macOS for less motion
        case still
        /// Another window is in front
        case drowsy
        case calm
    }

    let scene: NewYearScene
    let pace: Pace
    /// Snow melts above this line, so it does not get under the text of a list. Without a line it falls all the way.
    var meltingLine: CGFloat?
    /// Places of texts and buttons, see `sheltersFromSnow()`
    var shelters: [CGRect] = []
    /// Something lies over the whole window, and the mouse does not reach the snow below it
    var isCovered = false

    func makeNSView(context: Context) -> SnowfallNSView {
        let view = SnowfallNSView(scene: scene)
        scene.snow = view
        return view
    }

    func updateNSView(_ nsView: SnowfallNSView, context: Context) {
        nsView.melting = SnowMelting(line: meltingLine, shelters: shelters)
        nsView.isCovered = isCovered
        nsView.pace = pace
    }

    static func dismantleNSView(_ nsView: SnowfallNSView, coordinator: ()) {
        nsView.pace = .paused
        nsView.watch = nil
    }
}

/// Hangs up the flakes, and from then on Core Animation moves them outside of the app. The view has nothing to do for that.
/// It has the clock for everything else that moves in the New Year look, and that clock mostly stands still.
final class SnowfallNSView: NSView {
    private static let livelyRate = 60
    /// Since when it has been snowing, on the clock of the layers. It is the same for every flake, so new ones begin where
    /// they would be if they were old.
    private static let beginning = 1.0

    private weak var scene: NewYearScene?
    /// As large as the window. Its mask melts the flakes.
    private let glass = CALayer()
    /// Leans with the wind and holds the flakes
    private let snowfall = CALayer()
    private let mask = CALayer()
    private(set) var field: SnowField?
    private var flakes: [SnowField.Fall: CALayer] = [:]

    private var motion = WindowMotion()
    /// The window is followed until then
    private var movesUntil: CFTimeInterval = 0
    /// Which soft melt is current, so an aborted one does not clip the next
    private var meltGeneration = 0
    /// Where the mouse was last in this window
    private var pointer: (place: NSPoint, time: TimeInterval)?
    fileprivate(set) var watch: WindowWatch?
    private lazy var clock = FrameClock(view: self) { [weak self] in self?.advance($0) }
    /// Frames a second that the app draws now, without the snowfall
    var rate: Int { clock.rate }

    var pace = SnowfallView.Pace.paused {
        didSet {
            guard pace != oldValue else { return }
            pointer = nil
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            // Flakes that stand still in the air would look like dirt. A hidden window comes back as it was.
            if pace != .paused { snowfall.isHidden = pace == .still }
            letFall(pace == .calm)
            CATransaction.commit()
            scene?.pace = pace
            updateRate()
        }
    }

    var melting = SnowMelting() {
        didSet { if melting != oldValue { melt(softly: true) } }
    }

    var isCovered = false {
        didSet { if isCovered { pointer = nil } }
    }

    init(scene: NewYearScene) {
        self.scene = scene
        super.init(frame: .zero)
        wantsLayer = true
        glass.masksToBounds = true
        glass.mask = mask
        for layer in [glass, snowfall, mask] { layer.anchorPoint = .zero }
        // The wind is a lean of the layer that holds them all
        snowfall.sublayerTransform.m21 = SnowField.wind
        glass.addSublayer(snowfall)
        layer?.addSublayer(glass)
        letFall(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        watch = window.map { window in
            WindowWatch(
                of: window,
                onMove: { [weak self] in self?.windowMoves() },
                onPointer: { [weak self] in self?.pointerMoved(to: $0, at: $1) }
            )
        }
        pointer = nil
        updateRate()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard trackingAreas.isEmpty else { return }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .enabledDuringMouseDrag, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    /// The mouse may come back at another side, it did not go through the window then.
    override func mouseEntered(with event: NSEvent) {
        pointer = nil
    }

    override func mouseExited(with event: NSEvent) {
        pointer = nil
    }

    override func layout() {
        super.layout()
        guard bounds.size != mask.bounds.size else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // The way of a flake depends on the height of the field. No window is higher than its display, so a window that gets
        // higher does not mix up the snow.
        let height = max(bounds.height, field?.height ?? 0, window?.screen?.frame.height ?? 0)
        let field = SnowField(over: bounds.size).flatMap { _ in SnowField(over: CGSize(width: bounds.width, height: height)) }
        if field != self.field { fill(field) }
        melt(softly: false)
        CATransaction.commit()
    }

    // MARK: - Falling snow

    /// Hangs all flakes over the field, as if it had been snowing before. Those that are there already go on falling.
    private func fill(_ field: SnowField?) {
        self.field = field
        snowfall.bounds.size = CGSize(width: field?.width ?? 0, height: field?.height ?? 0)
        let falls = field?.flakes ?? []
        flakes = Dictionary(uniqueKeysWithValues: falls.map { ($0, flakes[$0] ?? Self.flake($0)) })
        snowfall.sublayers = falls.compactMap { flakes[$0] }
    }

    private static func flake(_ fall: SnowField.Fall) -> CALayer {
        let layer = CALayer(), picture = SnowSprite.pictures[fall.kind]
        let side = CGFloat(picture?.width ?? 0) / SnowSprite.scale
        layer.contents = picture
        layer.bounds.size = CGSize(width: side, height: side)
        // The point it turns around, in parts of its own size
        layer.anchorPoint = CGPoint(x: 0.5 - fall.arm.x / side, y: 0.5 - fall.arm.y / side)
        layer.position = CGPoint(x: fall.x, y: -fall.out)
        // Its picture has a soft edge of its own
        layer.allowsEdgeAntialiasing = false
        layer.add(move("position.y", from: -fall.out, to: fall.way - fall.out, time: fall.time, start: fall.start), forKey: "fall")
        layer.add(move("transform.rotation.z", from: 0, to: 2 * .pi * fall.side, time: fall.turnTime, start: fall.turn), forKey: "turn")
        return layer
    }

    /// Something that goes on for ever, equally fast. `start` is the part of the time that is over in the beginning.
    private static func move(_ path: String, from: Double, to: Double, time: Double, start: Double) -> CABasicAnimation {
        let move = CABasicAnimation(keyPath: path)
        move.fromValue = from
        move.toValue = to
        move.duration = time
        move.beginTime = beginning
        move.timeOffset = time * start
        move.repeatCount = .infinity
        // A layer that is in no window for a moment loses all others
        move.isRemovedOnCompletion = false
        // A display that could show twice as many pictures would cost twice as much, and snow this slow looks the same
        move.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        return move
    }

    /// Stops the flakes in the air, or lets them go on from there.
    private func letFall(_ falls: Bool) {
        guard (snowfall.speed != 0) != falls else { return }
        let now = CACurrentMediaTime()
        if falls {
            let stopped = snowfall.timeOffset
            snowfall.speed = 1
            snowfall.timeOffset = 0
            snowfall.beginTime = 0
            snowfall.beginTime = snowfall.convertTime(now, from: nil) - stopped
        } else {
            let stopped = snowfall.convertTime(now, from: nil)
            snowfall.speed = 0
            snowfall.timeOffset = stopped
        }
    }

    /// Draws the mask again. The old one goes over into it, so no flake disappears at once.
    private func melt(softly: Bool) {
        guard bounds.width > 0, bounds.height > 0 else { return }
        meltGeneration += 1
        let generation = meltGeneration
        let old = mask.presentation()?.contents ?? mask.contents
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if softly, old != nil {
            // Above a list only a strip of the window has snow, and macOS draws no more than that
            CATransaction.setCompletionBlock { [weak self] in
                guard let self, generation == meltGeneration, let line = melting.line else { return }
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                glass.bounds.size.height = min(line, bounds.height)
                CATransaction.commit()
            }
            glass.bounds.size = bounds.size
            mask.bounds.size = bounds.size
            mask.contents = melting.picture(size: bounds.size)
            let change = CABasicAnimation(keyPath: "contents")
            change.fromValue = old
            change.duration = 0.3
            mask.add(change, forKey: "melt")
        } else {
            mask.removeAnimation(forKey: "melt")
            glass.bounds.size = CGSize(width: bounds.width, height: melting.line.map { min($0, bounds.height) } ?? bounds.height)
            mask.bounds.size = bounds.size
            mask.contents = melting.picture(size: bounds.size)
        }
        CATransaction.commit()
    }

    // MARK: - The clock

    private func windowMoves() {
        movesUntil = CACurrentMediaTime() + 0.3
        updateRate()
    }

    /// Frames are needed only while an ornament swings, somebody moves the window, or lying snow changes.
    func updateRate() {
        guard window != nil, pace == .calm || pace == .drowsy else {
            clock.rate = 0
            return
        }
        clock.rate = movesUntil > CACurrentMediaTime() ? Self.livelyRate : scene?.rate ?? 0
    }

    func advance(_ seconds: Double) {
        guard let window else { return }
        let now = CACurrentMediaTime()
        // A hand may hold the window still for a while and then go on
        if movesUntil > now, window.isVisible, NSEvent.pressedMouseButtons & 1 != 0 { movesUntil = now + 0.3 }
        scene?.step(seconds, change: motion.change(to: Self.currentFrame(of: window), after: seconds), at: now)
        updateRate()
    }

    private func pointerMoved(to place: NSPoint, at time: TimeInterval) {
        guard pace == .calm, !isCovered, window?.attachedSheet == nil else {
            pointer = nil
            return
        }
        if let pointer, time >= pointer.time, time - pointer.time < 0.25,
           scene?.sweep(from: pointer.place, to: place, seconds: time - pointer.time, at: CACurrentMediaTime()) == true {
            updateRate()
        }
        pointer = (place, time)
    }

    /// AppKit learns where a dragged window is only when the person lets it go, so until then macOS itself is asked.
    private static func currentFrame(of window: NSWindow) -> CGRect {
        guard window.windowNumber > 0, window.isVisible, NSEvent.pressedMouseButtons & 1 != 0,
              let list = CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(window.windowNumber)) as? [[String: Any]],
              let bounds = list.first?[kCGWindowBounds as String] as? NSDictionary,
              let frame = CGRect(dictionaryRepresentation: bounds),
              let main = NSScreen.screens.first else { return window.frame }
        // It counts from the top left corner of the main display
        return CGRect(x: frame.minX, y: main.frame.height - frame.maxY, width: frame.width, height: frame.height)
    }
}

/// Listens to the mouse in one window and to the moves of that window, as long as somebody keeps it.
@MainActor
final class WindowWatch {
    private let monitor: Any?
    private let observers: [NSObjectProtocol]

    init(
        of window: NSWindow,
        onMove: @escaping @MainActor () -> Void,
        onPointer: @escaping @MainActor (_ place: NSPoint, _ time: TimeInterval) -> Void
    ) {
        window.acceptsMouseMovedEvents = true
        // Every event goes on to where it was going
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak window] event in
            let eventWindow = event.windowNumber, place = event.locationInWindow, time = event.timestamp, isDrag = event.type == .leftMouseDragged
            MainActor.assumeIsolated {
                guard let window, window.windowNumber > 0, eventWindow == window.windowNumber else { return }
                onPointer(place, time)
                // macOS moves a dragged window on its own and may say so only at the end
                if isDrag { onMove() }
            }
            return event
        }
        observers = [NSWindow.willMoveNotification, NSWindow.didMoveNotification].map { name in
            NotificationCenter.default.addObserver(forName: name, object: window, queue: nil) { _ in
                MainActor.assumeIsolated { onMove() }
            }
        }
    }

    deinit {
        monitor.map(NSEvent.removeMonitor)
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
    }
}

/// Where the snowfall is not to be seen.
struct SnowMelting: Equatable {
    /// Snow falls only above this line
    var line: CGFloat?
    var shelters: [CGRect] = []

    init(line: CGFloat? = nil, shelters: [CGRect] = []) {
        self.line = line
        // Anything starting at or below the melting line cannot change visibility anywhere
        self.shelters = line.map { line in shelters.filter { $0.minY < line } } ?? shelters
    }

    /// Snow gets thinner on the last points before a line or a shelter
    static let fade: CGFloat = 28
    /// Points for a pixel of the mask. It is soft everywhere, so it may be small.
    private static let grid: CGFloat = 4

    /// How much of a flake is there, from 0 to 1
    func visibility(at point: CGPoint) -> Double {
        let toLine = line.map { $0 - point.y } ?? .infinity
        let nearest = shelters.reduce(toLine) { nearest, shelter in
            let across = max(shelter.minX - point.x, point.x - shelter.maxX, 0)
            return min(nearest, hypot(across, max(shelter.minY - point.y, point.y - shelter.maxY, 0)))
        }
        let clear = min(max(nearest / Self.fade, 0), 1)
        return clear * clear * (3 - 2 * clear)
    }

    func picture(size: CGSize) -> CGImage? {
        let width = Int((size.width / Self.grid).rounded(.up)), height = Int((size.height / Self.grid).rounded(.up))
        guard let context = SnowStages.canvas(nil, width, height), let pixels = context.data else { return nil }
        for y in 0..<height {
            for x in 0..<width {
                let place = CGPoint(x: (CGFloat(x) + 0.5) / CGFloat(width) * size.width, y: (CGFloat(y) + 0.5) / CGFloat(height) * size.height)
                pixels.storeBytes(of: UInt8(visibility(at: place) * 255), toByteOffset: y * context.bytesPerRow + x * 4 + 3, as: UInt8.self)
            }
        }
        return context.makeImage()
    }
}

extension View {
    /// Keeps quiet snow from getting under this text or button.
    func sheltersFromSnow() -> some View {
        background {
            GeometryReader { geometry in
                Color.clear.preference(key: SnowShelterKey.self, value: [geometry.frame(in: .global)])
            }
        }
    }
}

struct SnowShelterKey: PreferenceKey {
    static let defaultValue: [CGRect] = []

    static func reduce(value: inout [CGRect], nextValue: () -> [CGRect]) {
        value += nextValue()
    }
}

/// Pictures of the flakes, one for every kind.
private enum SnowSprite {
    /// Pixels of a point
    static let scale: CGFloat = 2
    /// Snow at night is a little blue
    private static let color = SIMD4<Double>(240, 246, 255, 255)

    static let pictures = SnowField.kinds.map { kind -> CGImage? in
        // One clear pixel is around a flake, so that it stays soft however it is turned
        let half = kind.half * scale, side = Int((half * 2).rounded(.up)) + 2
        guard let context = SnowStages.canvas(nil, side, side), let pixels = context.data else { return nil }
        for y in 0..<side {
            for x in 0..<side {
                let place = (SIMD2(Double(x), Double(y)) + 0.5 - Double(side) / 2) / half
                let color = SIMD4<UInt8>((color * kind.cover(x: place.x, y: place.y, pixel: 1 / half)).rounded(.toNearestOrEven))
                pixels.storeBytes(of: color, toByteOffset: y * context.bytesPerRow + x * 4, as: SIMD4<UInt8>.self)
            }
        }
        return context.makeImage()
    }
}
