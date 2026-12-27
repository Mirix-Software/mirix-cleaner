import AppKit
import SwiftUI

/// What the snow of a view looks like when nobody touched it.
enum SnowArt: Equatable {
    case cap(SnowCapShape)
    /// `share` of the snow a high window has
    case drift(share: Double)

    /// The room for the snow above its edge and below it
    var above: Double {
        switch self {
        case .cap(let shape): (shape.height * 1.5).rounded(.up) + 1
        case .drift: SnowDrift.height
        }
    }

    var below: Double {
        switch self {
        case .cap(let shape): shape.corner + 6
        case .drift: 0
        }
    }

    /// The last drift with its stages. It is large, and the screens with a drift come and go.
    @MainActor private static var lastDrift: (share: Double, width: CGFloat, scale: CGFloat, stages: SnowStages)?

    @MainActor
    fileprivate func stages(width: CGFloat, scale: CGFloat) -> SnowStages? {
        switch self {
        case .cap(let shape):
            return shape.picture(width: width, above: above, below: below, scale: scale).flatMap { picture in
                SnowStages(of: picture, scale: scale, shadow: SnowCap.shadow(scale: scale)) { column in
                    (above + shape.edge((Double(column) + 0.5) / scale, width: width) + SnowCap.overlap) * scale
                }
            }
        case .drift(let share):
            if let last = Self.lastDrift, last.share == share, last.width == width, last.scale == scale { return last.stages }
            let renderer = ImageRenderer(content: DriftArt(share: share).frame(width: width, height: SnowDrift.height))
            renderer.scale = scale
            guard let stages = renderer.cgImage.flatMap({ SnowStages(of: $0, scale: scale) { _ in above * scale } }) else { return nil }
            Self.lastDrift = (share, width, scale, stages)
            return stages
        }
    }

    /// A drift is high, so the mouse takes more of it at once and its steep sides come down faster.
    fileprivate func edge(width: CGFloat, scale: CGFloat, heights: [Float]) -> SnowEdge {
        var edge = SnowEdge(width: Float(width), grounds: [Float(above)], heights: heights.map { $0 / Float(scale) })
        switch self {
        case .cap(let shape):
            edge.grounds = heights.indices.map { Float(above + shape.edge((Double($0) + 0.5) / scale, width: width)) }
        case .drift:
            edge.brush = 30
            edge.slide = 20
            edge.isDeep = true
        }
        return edge
    }
}

/// Snow that the mouse sweeps away and that grows back.
struct LyingSnow: NSViewRepresentable {
    let art: SnowArt

    @Environment(\.newYearScene) private var scene

    func makeNSView(context: Context) -> LyingSnowNSView {
        LyingSnowNSView(art: art, scene: scene)
    }

    func updateNSView(_ nsView: LyingSnowNSView, context: Context) {
        nsView.art = art
    }
}

/// Shows a pile as one layer and each of its loose grains as another. It draws only while the snow changes.
final class LyingSnowNSView: NSView {
    private static let livelyRate = 60
    /// Snow this slow looks the same with less frames
    private static let growingRates = 10...30

    var art: SnowArt {
        didSet { if art != oldValue { needsLayout = true } }
    }

    private weak var scene: NewYearScene?
    private(set) var pile: SnowPile
    private var stages: SnowStages?
    private(set) var edge = SnowEdge(width: 0, grounds: [], heights: [])
    /// What `stages` were made for
    private var made: (art: SnowArt, size: CGSize, scale: CGFloat)?
    private let picture = CALayer()
    private var grainLayers: [CALayer] = []
    /// The snow has grown until then. Nothing while time stands still for it.
    private var grownUntil: CFTimeInterval?

    init(art: SnowArt, scene: NewYearScene?) {
        self.art = art
        self.scene = scene
        pile = SnowPile(seed: .random(in: 1...UInt32.max))
        super.init(frame: .zero)
        wantsLayer = true
        layer?.addSublayer(picture)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var isFlipped: Bool { true }

    /// It lies on buttons, and a press there is theirs
    override var mouseDownCanMoveWindow: Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            scene?.remove(self)
        } else {
            scene?.add(self)
            timeStopped()
            needsLayout = true
        }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsLayout = true
    }

    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let scale = window?.backingScaleFactor ?? 2
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        picture.frame = bounds
        guard bounds.width >= 1, bounds.height >= 1 else { return }
        if let made, made.art == art, made.size == bounds.size, made.scale == scale { return }
        // While somebody pulls at the window the old picture gets wider with it
        guard !inLiveResize || stages == nil else { return }
        made = (art, bounds.size, scale)
        stages = art.stages(width: bounds.width, scale: scale)
        edge = art.edge(width: bounds.width, scale: scale, heights: stages?.heights ?? [])
        picture.contentsScale = scale
        show()
    }

    // MARK: - Time

    /// Frames a second it needs now
    var rate: Int {
        if !pile.grains.isEmpty { return Self.livelyRate }
        guard scene?.pace == .calm, !pile.isFull else { return 0 }
        let pixels = pile.pace(on: edge) * edge.tallest * Float(picture.contentsScale)
        return min(max(Int((pixels / SnowStages.unseen).rounded(.up)), Self.growingRates.lowerBound), Self.growingRates.upperBound)
    }

    func step(_ seconds: Double, at now: CFTimeInterval) {
        guard rate > 0 else { return }
        pile.fall(Float(seconds))
        if scene?.pace == .calm { grow(until: now) }
        show()
    }

    /// The snow behind another window does not grow. With less motion it lies there and nothing happens to it.
    func timeStopped() {
        grownUntil = nil
        if scene?.pace == .still, !pile.isFull || !pile.grains.isEmpty {
            pile = SnowPile(seed: 1)
            show()
        }
    }

    private func grow(until now: CFTimeInterval) {
        if let grownUntil, now > grownUntil { pile.grow(Float(now - grownUntil), on: edge) }
        grownUntil = now
    }

    /// The mouse went from one place of the window to another. Returns whether it took some snow with it.
    func sweep(from: NSPoint, to: NSPoint, seconds: Double, at now: CFTimeInterval) -> Bool {
        guard stages != nil else { return false }
        let from = convert(from, from: nil), to = convert(to, from: nil)
        let way = CGRect(x: min(from.x, to.x), y: min(from.y, to.y), width: abs(to.x - from.x), height: abs(to.y - from.y))
        let brush = CGFloat(edge.brush)
        guard way.insetBy(dx: -brush, dy: -brush).intersects(bounds) else { return false }
        // What fell until now lies there before the mouse comes. A hole would get it at once with the next frame.
        grow(until: now)
        return pile.sweep(from: from, to: to, seconds: Float(seconds), on: edge)
    }

    // MARK: - Picture

    private func show() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let width = Float(stages?.width ?? 1), edge = edge, pile = pile
        if let snow = stages?.picture({ pile.depth(at: (Float($0) + 0.5) / width * edge.width, width: edge.width) }) { picture.contents = snow }
        while grainLayers.count < pile.grains.count {
            let grain = CALayer()
            grain.contents = Self.grain
            layer?.addSublayer(grain)
            grainLayers.append(grain)
        }
        for (index, layer) in grainLayers.enumerated() {
            guard index < pile.grains.count else {
                layer.isHidden = true
                continue
            }
            let grain = pile.grains[index]
            layer.isHidden = false
            layer.opacity = grain.alpha
            layer.bounds.size = CGSize(width: CGFloat(grain.radius) * 2, height: CGFloat(grain.radius) * 2)
            layer.position = CGPoint(x: CGFloat(grain.x), y: CGFloat(grain.y))
        }
    }

    /// The same round picture for all of them
    private static let grain: CGImage? = {
        let context = SnowStages.canvas(nil, 16, 16)
        context?.setFillColor(CGColor(srgbRed: 0.957, green: 0.976, blue: 1, alpha: 1))
        context?.fillEllipse(in: CGRect(x: 1, y: 1, width: 14, height: 14))
        return context?.makeImage()
    }()
}
