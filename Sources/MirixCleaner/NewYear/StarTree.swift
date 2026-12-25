import SwiftUI

/// A New Year tree as a constellation. While the Mac is being cleaned, its stars light up one by one, the top one last.
struct StarTree: View {
    /// From 0 to 1, how much of the tree is lit
    let progress: Double
    let scale: CGFloat

    private struct Star {
        let place: CGPoint
        let reach: CGFloat
    }

    /// The outline from the top down the left side and up the right one
    private static let stars: [Star] = [
        (0, 0, 17.2), (-21, 58, 6.5), (-9, 55, 3.4), (-47, 124, 8), (-19, 119, 3.6), (-79, 202, 9.5), (-13, 195, 4), (-14, 238, 5),
        (13, 239, 4.4), (11, 197, 3.6), (74, 206, 8.4), (22, 121, 4), (51, 127, 7), (10, 57, 3.6), (25, 61, 7)
    ].map { Star(place: CGPoint(x: $0.0, y: $0.1), reach: $0.2) }

    /// From the trunk to the top
    private static let fromBelow = stars.indices.sorted { stars[$0].place.y > stars[$1].place.y }

    static func litStars(at progress: Double) -> Set<Int> {
        Set(fromBelow.prefix(Int(min(max(progress, 0), 1) * Double(stars.count))))
    }

    /// The stars to the left of the top one need this much room
    private static let left: CGFloat = 79
    private static let size = CGSize(width: 153, height: 239)

    private func place(_ star: Star) -> CGPoint {
        CGPoint(x: (star.place.x + Self.left) * scale, y: star.place.y * scale)
    }

    var body: some View {
        let lit = Self.litStars(at: progress)
        ZStack {
            ForEach(Self.stars.indices, id: \.self) { index in
                let next = (index + 1) % Self.stars.count
                line(from: Self.stars[index], to: Self.stars[next])
                    .stroke(Color(hex: 0xCFE0FF), lineWidth: 1)
                    .opacity(lit.contains(index) && lit.contains(next) ? 0.5 : 0.16)
            }
            ForEach(Self.stars.indices, id: \.self) { index in
                TreeStar(reach: Self.stars[index].reach, isTop: index == 0, isLit: lit.contains(index))
                    .position(place(Self.stars[index]))
            }
        }
        .frame(width: Self.size.width * scale, height: Self.size.height * scale)
        .animation(.easeOut(duration: 0.5), value: lit)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// The line does not touch the stars.
    private func line(from: Star, to: Star) -> Path {
        let start = place(from), end = place(to)
        let length = hypot(end.x - start.x, end.y - start.y)
        let first = min(0.3, (from.reach * 0.9 + 3) / length), last = 1 - min(0.3, (to.reach * 0.9 + 3) / length)
        return Path { path in
            path.move(to: CGPoint(x: start.x + (end.x - start.x) * first, y: start.y + (end.y - start.y) * first))
            path.addLine(to: CGPoint(x: start.x + (end.x - start.x) * last, y: start.y + (end.y - start.y) * last))
        }
    }
}

private struct TreeStar: View {
    let reach: CGFloat
    let isTop: Bool
    let isLit: Bool

    private var color: Color { Color(hex: isTop ? 0xD3F95C : 0xF4F8FF) }
    private var glow: Color { Color(hex: isTop ? 0xD3F95C : 0xDFEAFF) }

    var body: some View {
        ZStack {
            Circle()
                .fill(Color.white)
                .frame(width: 3.2, height: 3.2)
                .opacity(isLit ? 0 : 0.38)
            Circle()
                .fill(RadialGradient(
                    stops: isTop
                        ? [.init(color: glow.opacity(0.7), location: 0), .init(color: glow.opacity(0.24), location: 0.34), .init(color: glow.opacity(0), location: 1)]
                        : [.init(color: glow.opacity(0.48), location: 0), .init(color: glow.opacity(0.13), location: 0.36), .init(color: glow.opacity(0), location: 1)],
                    center: .center,
                    startRadius: 0,
                    endRadius: reach * 3.1
                ))
                .frame(width: reach * 6.2, height: reach * 6.2)
                // A star flares up and calms down
                .scaleEffect(isLit ? 1 : 1.9)
                .opacity(isLit ? 1 : 0)
            SparkleShape()
                .fill(color)
                .frame(width: reach * 2, height: reach * 2)
                .scaleEffect(isLit ? 1 : 0.2)
                .opacity(isLit ? 1 : 0)
        }
    }
}

/// Four thin rays, like the spark in the face of Mirix Cleaner seen from afar.
private struct SparkleShape: Shape {
    func path(in rect: CGRect) -> Path {
        let reach = min(rect.width, rect.height) / 2, waist = reach * 0.13 * 0.7071
        return Path { path in
            path.move(to: CGPoint(x: rect.midX + reach, y: rect.midY))
            for (x, y) in [(0.0, 1.0), (-1, 0), (0, -1), (1, 0)] {
                let end = CGPoint(x: rect.midX + x * reach, y: rect.midY + y * reach)
                // The corner between this ray and the one before it
                let corner = CGPoint(x: rect.midX + (x + y) * waist, y: rect.midY + (y - x) * waist)
                path.addQuadCurve(to: end, control: corner)
            }
            path.closeSubpath()
        }
    }
}
