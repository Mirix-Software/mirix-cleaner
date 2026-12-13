import AppKit
import CoreGraphics

/// Pre-renders crisp Retina (`36x36px` -> `18x18pt`) monochrome template animation frames
/// for the macOS menu bar icon: a minimalist gliding comet with a gently twinkling four-point star.
enum MenuBarIconFrames {
    static let frameCount = 16

    @MainActor
    static let frames: [NSImage] = {
        (0..<frameCount).map { idx in
            let phase = Double(idx) / Double(frameCount) * .pi * 2.0
            return renderFrame(phase: phase, flipped: false)
        }
    }()

    @MainActor
    static let flippedFrames: [NSImage] = {
        (0..<frameCount).map { idx in
            let phase = Double(idx) / Double(frameCount) * .pi * 2.0
            return renderFrame(phase: phase, flipped: true)
        }
    }()

    @MainActor
    private static func renderFrame(phase: Double, flipped: Bool) -> NSImage {
        let ptSize = NSSize(width: 18, height: 18)
        let img = NSImage(size: ptSize, flipped: false) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.setAllowsAntialiasing(true)
            ctx.setShouldAntialias(true)
            if flipped {
                ctx.translateBy(x: rect.width, y: 0)
                ctx.scaleBy(x: -1, y: 1)
            }

            // Gentle floating bob + subtle breathing scale on the four-point star
            let bobY = CGFloat(sin(phase)) * 0.95
            let bobX = CGFloat(cos(phase)) * 0.45
            let starScale = CGFloat(1.0 + 0.12 * sin(phase * 2.0))

            ctx.setFillColor(NSColor.black.cgColor)

            // 1. Curved sweeping comet tail (bottom-left sweeping up-right)
            let tail = CGMutablePath()
            let sx: CGFloat = 2.2 + bobX * 0.4
            let sy: CGFloat = 2.4 + bobY * 0.4
            let tipX: CGFloat = 10.6 + bobX
            let tipY: CGFloat = 12.2 + bobY

            tail.move(to: CGPoint(x: sx, y: sy))
            tail.addQuadCurve(
                to: CGPoint(x: tipX, y: tipY + 1.1),
                control: CGPoint(x: 3.4 + bobX * 0.5, y: 11.4 + bobY * 0.7)
            )
            tail.addLine(to: CGPoint(x: tipX - 2.2, y: tipY - 0.9))
            tail.addLine(to: CGPoint(x: tipX + 0.3, y: tipY - 2.3))
            tail.addQuadCurve(
                to: CGPoint(x: sx, y: sy),
                control: CGPoint(x: 6.2 + bobX * 0.5, y: 8.6 + bobY * 0.5)
            )
            tail.closeSubpath()
            ctx.addPath(tail)
            ctx.fillPath()

            // 2. Crisp four-point star head with subtle pulse
            let cx: CGFloat = 12.4 + bobX
            let cy: CGFloat = 11.4 + bobY
            let outerR: CGFloat = 4.5 * starScale
            let innerR: CGFloat = 1.45 * starScale

            let star = CGMutablePath()
            for i in 0..<8 {
                let angle = CGFloat(i) * (.pi / 4.0) - (.pi / 2.0)
                let r = (i % 2 == 0) ? outerR : innerR
                let px = cx + cos(angle) * r
                let py = cy + sin(angle) * r
                if i == 0 {
                    star.move(to: CGPoint(x: px, y: py))
                } else {
                    star.addLine(to: CGPoint(x: px, y: py))
                }
            }
            star.closeSubpath()
            ctx.addPath(star)
            ctx.fillPath()

            return true
        }
        img.isTemplate = true
        return img
    }
}
