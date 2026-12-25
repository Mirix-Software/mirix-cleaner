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

/// Quiet snow behind the content of the window. A moved window whirls it up.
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
    /// Quiet snow melts above this line, so it does not get under the text of a list. Without a line it falls all the way.
    var meltingLine: CGFloat?
    /// Places of texts and buttons, see `sheltersFromSnow()`
    var shelters: [CGRect] = []

    func makeNSView(context: Context) -> SnowfallNSView {
        let view = SnowfallNSView(scene: scene)
        scene.snow = view
        return view
    }

    func updateNSView(_ nsView: SnowfallNSView, context: Context) {
        nsView.meltingLine = meltingLine
        nsView.shelters = shelters
        nsView.pace = pace
    }

    static func dismantleNSView(_ nsView: SnowfallNSView, coordinator: ()) {
        nsView.pace = .paused
    }
}

/// Moves small layers instead of drawing the window again, so quiet snow costs almost nothing.
final class SnowfallNSView: NSView {
    private static let calmRate = 30, livelyRate = 60, drowsyRate = 10

    private weak var scene: NewYearScene?
    private var globe: SnowGlobe
    private var motion = WindowMotion()
    private var flakeLayers: [CALayer] = []
    /// How visible each flake is now, from 0 to 1
    private var shown: [Double] = []
    private lazy var clock = FrameClock(view: self) { [weak self] in self?.advance($0) }

    var pace = SnowfallView.Pace.paused {
        didSet { if pace != oldValue { updateRate() } }
    }

    var meltingLine: CGFloat? {
        didSet { if meltingLine != oldValue, clock.rate == 0 { place(after: nil) } }
    }

    var shelters: [CGRect] = [] {
        didSet { if shelters != oldValue, clock.rate == 0 { place(after: nil) } }
    }

    init(scene: NewYearScene, seed: Int = .random(in: 1...1_000_000)) {
        self.scene = scene
        globe = SnowGlobe(size: .zero, seed: seed)
        super.init(frame: .zero)
        wantsLayer = true
        for flake in globe.flakes {
            let flakeLayer = SnowSprite.layer(for: flake)
            flakeLayer.opacity = 0
            layer?.addSublayer(flakeLayer)
            flakeLayers.append(flakeLayer)
            shown.append(0)
        }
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
        updateRate()
    }

    override func layout() {
        super.layout()
        guard bounds.size != globe.size else { return }
        globe.resize(to: bounds.size)
        place(after: nil)
    }

    private var isLively: Bool {
        globe.whirl > 0.03 || scene?.isSwinging == true
    }

    func updateRate() {
        guard window != nil else {
            clock.rate = 0
            return
        }
        switch pace {
        case .paused, .still: clock.rate = 0
        case .drowsy: clock.rate = isLively ? Self.livelyRate : Self.drowsyRate
        case .calm: clock.rate = isLively ? Self.livelyRate : Self.calmRate
        }
    }

    func advance(_ seconds: Double) {
        guard let window else { return }
        let change = motion.change(to: Self.currentFrame(of: window), after: seconds)
        globe.shake(by: change)
        // Snow falls slower while nobody looks at it. With so few frames a full speed would look like jumps.
        globe.step(pace == .drowsy && !isLively ? seconds * Double(Self.drowsyRate) / Double(Self.calmRate) : seconds)
        scene?.step(seconds, change: change)
        place(after: seconds)
        updateRate()
    }

    /// AppKit learns where a dragged window is only when the person lets it go, so until then macOS itself is asked.
    private static func currentFrame(of window: NSWindow) -> CGRect {
        guard NSEvent.pressedMouseButtons & 1 != 0,
              let list = CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(window.windowNumber)) as? [[String: Any]],
              let bounds = list.first?[kCGWindowBounds as String] as? NSDictionary,
              let frame = CGRect(dictionaryRepresentation: bounds),
              let main = NSScreen.screens.first else { return window.frame }
        // It counts from the top left corner of the main display
        return CGRect(x: frame.minX, y: main.frame.height - frame.maxY, width: frame.width, height: frame.height)
    }

    /// Puts the layers where the flakes are. A flake appears and melts softly, without `seconds` at once.
    private func place(after seconds: Double?) {
        let fade = seconds.map { 1 - exp(-$0 / 0.08) } ?? 1
        let fallingCount = globe.fallingCount
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (index, flake) in globe.flakes.enumerated() {
            let isExtra = index >= SnowGlobe.fallingLimit
            let isThere = isExtra ? !flake.isLying : index < fallingCount
            // Whirled snow flies over the whole window for a few seconds, whatever is on the screen
            let target = isThere ? max(quietVisibility(at: flake.position), min(1, globe.whirl * 2.5)) : 0
            guard target > 0 || shown[index] > 0 else { continue }
            shown[index] += (target - shown[index]) * fade
            if shown[index] < 0.01, target == 0 { shown[index] = 0 }
            let flakeLayer = flakeLayers[index]
            flakeLayer.opacity = Float(shown[index]) * SnowSprite.opacity(of: flake)
            flakeLayer.position = flake.position
            if SnowSprite.isStar(flake) {
                flakeLayer.setAffineTransform(CGAffineTransform(rotationAngle: flake.turn))
            }
        }
        CATransaction.commit()
    }

    private func quietVisibility(at point: CGPoint) -> Double {
        if shelters.contains(where: { $0.contains(point) }) { return 0 }
        guard let meltingLine else { return 1 }
        return min(max((meltingLine - point.y) / 28, 0), 1)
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

/// Pictures of the flakes, the same for all of them. The star is made of the letters I and X of the studio name, one over
/// the other.
private enum SnowSprite {
    static func isStar(_ flake: SnowGlobe.Flake) -> Bool {
        // Every sixth flake, near and far ones alike
        Int(flake.phase * 1000) % 6 == 0
    }

    private static func isBlurred(_ flake: SnowGlobe.Flake) -> Bool {
        flake.depth > 0.93
    }

    static func opacity(of flake: SnowGlobe.Flake) -> Float {
        if isBlurred(flake) { return 0.55 }
        return Float(isStar(flake) ? 0.4 + 0.45 * flake.depth : 0.24 + 0.5 * flake.depth)
    }

    static func layer(for flake: SnowGlobe.Flake) -> CALayer {
        let layer = CALayer()
        if isBlurred(flake) {
            layer.contents = isStar(flake) ? blurredStar : blurredDot
            layer.bounds.size = CGSize(width: 34, height: 34)
        } else if isStar(flake) {
            layer.contents = star
            let side = 4.6 + 6 * flake.depth
            layer.bounds.size = CGSize(width: side, height: side)
        } else {
            layer.contents = dot
            let side = 1.4 + 4.6 * flake.depth
            layer.bounds.size = CGSize(width: side, height: side)
        }
        return layer
    }

    private static let dot = picture(side: 24) { $0.fillEllipse(in: CGRect(x: 1, y: 1, width: 22, height: 22)) }
    private static let star = picture(side: 48) { drawStar(in: $0, reach: 23) }
    private static let blurredDot = picture(side: 68, blur: 9) { $0.fillEllipse(in: CGRect(x: 24, y: 24, width: 20, height: 20)) }
    private static let blurredStar = picture(side: 68, blur: 7) { drawStar(in: $0, reach: 22) }

    private static func drawStar(in context: CGContext, reach: CGFloat) {
        let middle = CGFloat(context.width) / 2, width = reach * 0.36
        for ray in 0..<3 {
            context.saveGState()
            context.translateBy(x: middle, y: middle)
            context.rotate(by: CGFloat(ray) * .pi / 3)
            context.addPath(CGPath(
                roundedRect: CGRect(x: -width / 2, y: -reach, width: width, height: reach * 2),
                cornerWidth: width / 2,
                cornerHeight: width / 2,
                transform: nil
            ))
            context.fillPath()
            context.restoreGState()
        }
    }

    private static func picture(side: Int, blur: CGFloat = 0, draw: (CGContext) -> Void) -> CGImage? {
        guard let context = CGContext(
            data: nil,
            width: side,
            height: side,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        if blur > 0 {
            // Only the shadow is left in the picture, the shape itself is drawn outside of it
            let away = CGFloat(side) * 2
            context.setShadow(offset: CGSize(width: away, height: 0), blur: blur, color: CGColor(gray: 1, alpha: 1))
            context.translateBy(x: -away, y: 0)
        }
        draw(context)
        return context.makeImage()
    }
}
