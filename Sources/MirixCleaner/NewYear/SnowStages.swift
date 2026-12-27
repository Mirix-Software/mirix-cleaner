import CoreGraphics
import Foundation

/// A pile of snow at every stage of its growth, made of the one picture of the full pile, the same as in Phencord. A thin
/// layer comes first, it gets thicker everywhere, hills a bit faster than the rest, and drips hang down. The last stage is
/// the picture itself. Lengths are pixels and go down from the upper side of the picture.
struct SnowStages {
    struct Shadow {
        let color: CGColor
        let below: CGFloat
        let blur: CGFloat
    }

    private typealias Pixel = SIMD4<UInt8>

    /// Where the snow of a column lies in the picture
    private struct Line {
        /// The upper and the lower end of the snow
        let crest: Float
        let foot: Float
        /// The upper side of what it lies on, drips hang below that
        let ground: Float
        /// So far above the snow goes its soft border
        let soft: Float
        /// Hills are above 0 and hollows below it, from -1 to 1
        let hill: Float
    }

    /// How much faster a hill rises than the rest at most
    private static let uneven: Float = 0.3
    /// Drips begin to hang down at this depth
    private static let drips: Float = 0.2
    /// A pixel is looked at in so many places, one under the other
    private static let looks = 4
    /// A pile is drawn again when its snow has grown by so many pixels, nobody sees less
    static let unseen: Float = 0.2

    let width: Int
    let height: Int
    /// Red, green and blue multiplied by alpha, and alpha, by columns from the top
    private let colors: [Pixel]
    private let lines: [Line]
    private let shadow: Shadow?
    /// The most snow above the edge, and the length of the longest drip
    private let tallest: Float
    private let longest: Float
    /// The picture right now without its shadow, and how deep the snow is there
    private var pixels: [Pixel]
    private var drawn: [Float]
    private var isShown = false

    /// `ground` says for a column how far below the upper side of the picture the edge is. The shadow is not in the
    /// picture, every stage throws its own one. Nothing comes out of a picture without snow.
    init?(of picture: CGImage, scale: CGFloat, shadow: Shadow? = nil, ground: (Int) -> Double) {
        let width = picture.width, height = picture.height
        var pixels = [Pixel](repeating: .zero, count: width * height)
        let isRead = pixels.withUnsafeMutableBytes { bytes in
            guard let context = Self.canvas(bytes.baseAddress, width, height) else { return false }
            context.draw(picture, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard isRead else { return nil }

        let colors = (0..<width * height).map { pixels[$0 % height * width + $0 / height] }
        /// To a part of a pixel, from how much of the outer ones is covered
        func ends(_ x: Int) -> (crest: Float, foot: Float, soft: Float)? {
            func snow(_ y: Int) -> Float { y >= 0 && y < height ? Float(colors[x * height + y].w) / 255 : 0 }
            guard let first = (0..<height).first(where: { snow($0) > 0.5 }),
                  let last = (0..<height).last(where: { snow($0) > 0.5 }),
                  let border = (0..<height).first(where: { snow($0) > 0 }) else { return nil }
            let crest = Float(first) - snow(first - 1) + 1 - snow(first), foot = Float(last) + snow(last) + snow(last + 1)
            return foot > crest ? (crest, foot, crest - Float(border)) : nil
        }
        let found = (0..<width).map(ends)
        guard let start = found.firstIndex(where: { $0 != nil }) else { return nil }
        let points = Double(width) / scale, hill = min(max(points / 7, 9), 64)
        var near = found[start]!
        lines = (0..<width).map { x in
            // The soft ends of the snow go with the column next to them
            near = found[x] ?? near
            let at = Double(x) / scale
            let uneven = 0.78 * Self.noise(at / hill, 0) + 0.4 * Self.noise(at / (hill * 0.37), 1)
            return Line(
                crest: near.crest,
                foot: near.foot,
                ground: min(max(Float(ground(x)), near.crest), near.foot),
                soft: near.soft,
                hill: Float(min(max(uneven, -1), 1))
            )
        }
        self.width = width
        self.height = height
        self.colors = colors
        self.shadow = shadow
        self.pixels = pixels
        tallest = lines.map { $0.ground - $0.crest }.max() ?? 0
        longest = lines.map { $0.foot - $0.ground }.max() ?? 0
        drawn = Array(repeating: 1, count: width)
    }

    /// How high the full pile is above its edge, by columns
    var heights: [Float] { lines.map { $0.ground - $0.crest } }

    /// The picture of a pile that is so deep in each of the columns. Nothing comes out while it would look the same.
    mutating func picture(_ depth: (Int) -> Float) -> CGImage? {
        let depths = (0..<width).map { x -> Float in
            let d = depth(x)
            return d.isFinite ? min(max(d, 0), 1) : 0
        }
        let isSeen = zip(depths, drawn).contains { now, last in
            abs(now - last) * tallest >= Self.unseen || (now != last && (now == 0 || now == 1))
        }
        guard isSeen || !isShown else { return nil }
        isShown = true
        // Nobody else may touch the pixels while they are drawn
        var pixels: [Pixel] = []
        swap(&pixels, &self.pixels)
        defer { swap(&pixels, &self.pixels) }
        pixels.withUnsafeMutableBufferPointer { pixels in
            colors.withUnsafeBufferPointer { colors in
                for x in 0..<width where depths[x] != drawn[x] { draw(x, depths[x], of: colors.baseAddress! + x * height, into: pixels.baseAddress! + x) }
            }
        }
        drawn = depths
        guard let provider = CGDataProvider(data: pixels.withUnsafeBytes { Data($0) } as CFData), let snow = CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: Self.space,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        ) else { return nil }
        guard let shadow, let context = Self.canvas(nil, width, height) else { return snow }
        context.setShadow(offset: CGSize(width: 0, height: -shadow.below), blur: shadow.blur, color: shadow.color)
        context.draw(snow, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    /// Draws a column while its snow is so deep.
    private func draw(_ x: Int, _ depth: Float, of colors: UnsafePointer<Pixel>, into pixels: UnsafeMutablePointer<Pixel>) {
        // The picture itself is shown as sharp as it is
        guard depth < 1 else {
            for row in 0..<height { pixels[row * width] = colors[row] }
            return
        }
        let line = lines[x]
        let up = depth + line.hill * Self.uneven * depth * (1 - depth)
        let crest = line.ground - (line.ground - line.crest) * up
        // Drips come out from behind the edge, the longest first
        let drip = line.foot - line.ground, hidden = longest * (1 - max((depth - Self.drips) / (1 - Self.drips), 0))
        let foot = line.ground + max(drip - hidden, 0), down = drip > 0 ? (foot - line.ground) / drip : 0
        let thick = foot - crest, last = Float(height - 1)
        let top = thick >= 0.01 ? min(max(Int(crest - line.soft - 1), 0), height) : height
        for row in 0..<top { pixels[row * width] = .zero }
        for row in top..<height {
            var sum = SIMD4<Float>.zero
            for look in 0..<Self.looks {
                let y = Float(row) + (Float(look) + 0.5) / Float(Self.looks)
                // Outside of the snow its soft borders keep their size, only the snow itself is thinner
                var from: Float, opacity: Float = 1
                if y < crest {
                    from = line.crest - (crest - y)
                    opacity = line.soft > thick ? thick / line.soft : 1
                } else if y < line.ground {
                    from = line.ground - (line.ground - y) / up
                } else if y < foot {
                    from = line.ground + (y - line.ground) / down
                } else {
                    from = line.foot + (y - foot)
                }
                from = min(max(from - 0.5, 0), last)
                let above = Int(from), color = SIMD4<Float>(colors[above]), next = SIMD4<Float>(colors[min(above + 1, height - 1)])
                sum += (color + (next - color) * (from - Float(above))) * opacity
            }
            // One by one, the conversion of all four at once is ten times slower
            let color = sum / Float(Self.looks) + 0.5
            pixels[row * width] = Pixel(UInt8(color.x), UInt8(color.y), UInt8(color.z), UInt8(color.w))
        }
    }

    static let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    static func canvas(_ pixels: UnsafeMutableRawPointer?, _ width: Int, _ height: Int) -> CGContext? {
        CGContext(
            data: pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
    }

    /// From -1 to 1, with a hill about every length of 1. Always the same, and another one for every `kind`.
    private static func noise(_ x: Double, _ kind: UInt32) -> Double {
        let first = x.rounded(.down), part = x - first
        func height(_ number: Double) -> Double {
            var dice = (UInt32(truncatingIfNeeded: Int(number)) &+ kind &* 7919) ^ 0x9E37_79B9
            dice = dice &* 0x85EB_CA6B
            dice = (dice ^ (dice >> 13)) &* 0xC2B2_AE35
            return Double((dice ^ (dice >> 16)) >> 8) / Double(1 << 24)
        }
        let here = height(first)
        return (here + (height(first + 1) - here) * part * part * (3 - 2 * part)) * 2 - 1
    }
}
