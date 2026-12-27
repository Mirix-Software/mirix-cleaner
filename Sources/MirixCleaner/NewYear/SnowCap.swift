import SwiftUI

/// Snow on the upper edge of a pill. The ends lie on its round corners and the edge below hangs down in soft drops.
struct SnowCapShape: Shape, Equatable {
    /// Radius of the corners below the snow
    let corner: Double
    let height: Double
    /// How far the drops hang down
    let droop: Double
    /// Distance to the ends of the pill
    let inset: Double
    /// Distance between the drops
    let step: Double
    let seed: Int

    func path(in rect: CGRect) -> Path {
        let width = Double(rect.width), length = width - 2 * inset
        guard length > step else { return Path() }
        var random = SeededRandom(seed: seed)

        func point(_ x: Double, _ below: Double) -> CGPoint {
            CGPoint(x: x, y: edge(x, width: width) + below)
        }

        let humps = max(6, Int((length / (step * 1.35)).rounded())), drops = max(6, Int((length / step).rounded()))
        var top: [CGPoint] = [], bottom: [CGPoint] = []
        for hump in 1..<humps {
            let place = Double(hump) / Double(humps)
            let side = pow(min(1, min(place, 1 - place) * length / (corner * 1.25)), 0.7)
            // The highest place is a little to the left, like the lowest one of the grin
            let slope = 0.72 + 0.28 * cos((place - 0.36) * 4.1)
            let share = hump.isMultiple(of: 2) ? 1.02 + random.next() * 0.22 : 0.86 + random.next() * 0.2
            top.append(point(inset + length * place, -height * side * slope * share))
        }
        for drop in (1..<drops).reversed() {
            let place = Double(drop) / Double(drops)
            let x = inset + length * place + (random.next() - 0.5) * step * 0.34
            let side = min(1, min(place, 1 - place) * length / (corner * 1.1))
            let share = drop.isMultiple(of: 2) ? 0.04 + random.next() * 0.14 : 0.62 + random.next() * 0.62
            bottom.append(point(x, 1 + droop * side * share))
        }

        let tip = min(height * 0.62, length * 0.045), start = inset, end = width - inset
        let outline = [point(start, 0), point(start + tip, -height * 0.5)]
            + top
            + [point(end - tip, -height * 0.46), point(end, 0), point(end - tip * 1.1, 1 + droop * 0.3)]
            + bottom.filter { $0.x > start + tip * 2.4 && $0.x < end - tip * 2.4 }
            + [point(start + tip * 1.1, 1 + droop * 0.3)]
        return Path(smoothThrough: outline, roundness: 0.92).offsetBy(dx: rect.minX, dy: rect.minY)
    }

    /// How far below the top of the pill its edge is
    func edge(_ x: Double, width: Double) -> Double {
        let toEnd = min(x, width - x)
        return toEnd < corner ? corner - max(0, corner * corner - (corner - toEnd) * (corner - toEnd)).squareRoot() : 0
    }

    /// The snow without its shadow
    func picture(width: Double, above: Double, below: Double, scale: CGFloat) -> CGImage? {
        let outline = path(in: CGRect(x: 0, y: 0, width: width, height: 1))
        guard !outline.isEmpty,
              let context = SnowStages.canvas(nil, Int((width * scale).rounded()), Int(((above + below) * scale).rounded())),
              let gradient = CGGradient(
                colorsSpace: SnowStages.space,
                colors: [CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1), CGColor(srgbRed: 0.784, green: 0.855, blue: 0.953, alpha: 1)] as CFArray,
                locations: [0.1, 1]
              ) else { return nil }
        // From here y goes down, and 0 is the top of the pill
        context.translateBy(x: 0, y: CGFloat(context.height))
        context.scaleBy(x: scale, y: -scale)
        context.translateBy(x: 0, y: above)
        context.addPath(outline.cgPath)
        context.clip()
        context.drawLinearGradient(
            gradient,
            start: CGPoint(x: 0, y: -height),
            end: CGPoint(x: 0, y: droop),
            options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
        )
        return context.makeImage()
    }
}

struct SnowCap: View {
    let shape: SnowCapShape

    /// For the navigation bar
    static let bar = SnowCap(shape: SnowCapShape(corner: 20, height: 9.5, droop: 5, inset: 10, step: 21, seed: 88))
    /// For the main button of a screen
    static let button = SnowCap(shape: SnowCapShape(corner: 23, height: 12, droop: 7, inset: 8, step: 22, seed: 57))
    /// The snow hides a bit of the pill it lies on
    static let overlap = 0.4

    static func shadow(scale: CGFloat) -> SnowStages.Shadow {
        SnowStages.Shadow(color: CGColor(srgbRed: 0.039, green: 0.063, blue: 0.188, alpha: 0.38), below: 1.6 * scale, blur: 3.6 * scale)
    }

    var body: some View {
        let art = SnowArt.cap(shape)
        Color.clear
            .frame(height: 1)
            .overlay(alignment: .top) {
                LyingSnow(art: art)
                    .frame(height: art.above + art.below)
                    .offset(y: -art.above)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Snow on the lower edge of a screen. A low window has less of it, so it does not reach the content.
struct SnowDrift: View {
    /// Of the highest hill together with the light above it
    static let height = DriftArt.highest + 32

    var body: some View {
        GeometryReader { geometry in
            LyingSnow(art: .drift(share: min(1, geometry.size.height / 801)))
                .frame(height: Self.height)
                .frame(maxHeight: .infinity, alignment: .bottom)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The whole drift, before anybody went through it.
struct DriftArt: View {
    let share: Double

    static let highest = 61.0
    private static let ridge: [(x: Double, height: Double)] = [
        (60, 46), (210, 58), (380, 38), (560, 26), (740, 32), (900, 52), (1060, highest)
    ]

    var body: some View {
        Canvas { context, size in
            let stretch = size.width / 1101
            let points = Self.ridge.map { CGPoint(x: $0.x * stretch, y: size.height - $0.height * share) }

            func hill(_ lower: Double) -> Path {
                let line = points.map { CGPoint(x: $0.x, y: $0.y + lower) }
                return Path(smoothThrough: [
                    CGPoint(x: -60, y: size.height + 60), CGPoint(x: -60, y: line[0].y)
                ] + line + [
                    CGPoint(x: size.width + 60, y: line[line.count - 1].y), CGPoint(x: size.width + 60, y: size.height + 60)
                ], roundness: 0.95)
            }

            context.drawLayer { glow in
                glow.addFilter(.blur(radius: 9))
                glow.fill(hill(-3), with: .color(Color(hex: 0xDFEAFF, opacity: 0.32)))
            }
            let snow = hill(0)
            context.fill(snow, with: .linearGradient(
                Gradient(colors: [Color(hex: 0xFBFDFF), Color(hex: 0xDBE7FA)]),
                startPoint: CGPoint(x: 0, y: size.height - Self.highest * share),
                endPoint: CGPoint(x: 0, y: size.height - 6)
            ))
            context.clip(to: snow)
            context.drawLayer { shade in
                shade.addFilter(.blur(radius: 11))
                for (x, width, height, opacity) in [(330.0, 210.0, 17.0, 0.6), (700, 240, 13, 0.42), (985, 150, 20, 0.52), (60, 130, 14, 0.5)] {
                    let hollow = CGRect(x: (x - width) * stretch, y: size.height - 4 - height * share, width: 2 * width * stretch, height: 2 * height * share)
                    shade.fill(Path(ellipseIn: hollow), with: .color(Color(hex: 0x7F9AD0, opacity: opacity)))
                }
            }
            context.drawLayer { crest in
                crest.addFilter(.blur(radius: 2.2))
                crest.stroke(hill(1.4), with: .color(.white), lineWidth: 3)
            }
            var random = SeededRandom(seed: 77)
            for _ in 0..<Int(size.width / 5) {
                let grain = CGRect(x: random.next() * size.width, y: size.height - random.next() * 58, width: 0.8, height: 0.8)
                context.fill(Path(ellipseIn: grain), with: .color(Color(hex: 0x6F88BC, opacity: 0.12 + random.next() * 0.2)))
            }
            for _ in 0..<Int(size.width / 46) {
                let side = 1 + random.next() * 1.4
                let sparkle = CGRect(x: random.next() * size.width, y: size.height - random.next() * 46, width: side, height: side)
                context.fill(Path(ellipseIn: sparkle), with: .color(.white))
            }
        }
    }
}

extension Path {
    /// A closed line that goes smoothly through all the points.
    init(smoothThrough points: [CGPoint], roundness: Double) {
        self.init()
        guard points.count > 2 else { return }
        let count = points.count, pull = roundness / 3
        move(to: points[0])
        for index in 0..<count {
            let before = points[(index + count - 1) % count], from = points[index]
            let to = points[(index + 1) % count], after = points[(index + 2) % count]
            addCurve(
                to: to,
                control1: CGPoint(x: from.x + (to.x - before.x) * pull, y: from.y + (to.y - before.y) * pull),
                control2: CGPoint(x: to.x - (after.x - from.x) * pull, y: to.y - (after.y - from.y) * pull)
            )
        }
        closeSubpath()
    }
}
