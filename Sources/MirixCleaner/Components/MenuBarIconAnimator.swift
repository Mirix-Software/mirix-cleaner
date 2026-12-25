import AppKit
import CoreGraphics

/// Pre-renders crisp Retina (`36x36px` -> `18x18pt`) monochrome template animation frames
/// for the macOS menu bar icon: the Mirix Cleaner face, whose right eye is a gently twinkling spark.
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
            // The face is drawn from the top left corner of its 14x14pt box
            ctx.translateBy(x: 2, y: rect.height - 2)
            ctx.scaleBy(x: 1, y: -1)
            MonochromeFace.draw(in: ctx, color: NSColor.black.cgColor, twinkle: CGFloat(0.88 + 0.12 * cos(phase * 2.0)))
            return true
        }
        img.isTemplate = true
        return img
    }
}

/// The face of Mirix Cleaner in one color, for the menu bar and the navigation bar.
enum MonochromeFace {
    /// Side of the box that the face is drawn in, from its top left corner down.
    static let side: CGFloat = 14

    static func draw(in ctx: CGContext, color: CGColor, twinkle: CGFloat = 1) {
        ctx.setFillColor(color)

        // 1. Left eye: the letter I of the studio name
        ctx.addPath(CGPath(roundedRect: CGRect(x: 0, y: 0, width: 3, height: 7), cornerWidth: 1.5, cornerHeight: 1.5, transform: nil))
        ctx.fillPath()

        // 2. Crooked grin shared by all Mirix apps. It and the left eye stay still, only the spark moves
        let grin = CGMutablePath()
        grin.move(to: CGPoint(x: 0.83, y: 9.83))
        grin.addLine(to: CGPoint(x: 13.17, y: 9.83))
        grin.addCurve(to: CGPoint(x: 5.27, y: 13.17), control1: CGPoint(x: 12.43, y: 11.03), control2: CGPoint(x: 9.19, y: 13.17))
        grin.addCurve(to: CGPoint(x: 0.83, y: 9.83), control1: CGPoint(x: 1.98, y: 13.17), control2: CGPoint(x: 1.2, y: 11.67))
        grin.closeSubpath()
        ctx.addPath(grin)
        ctx.setStrokeColor(color)
        ctx.setLineWidth(1.66)
        ctx.setLineJoin(.round)
        ctx.drawPath(using: .fillStroke)

        // 3. Right eye: a four-point spark with a subtle twinkle
        ctx.translateBy(x: 9.5, y: 3)
        ctx.scaleBy(x: twinkle, y: twinkle)
        ctx.addPath(spark(reach: 4.45, tip: 0.79, waist: 1.62, notch: 0.52))
        ctx.fillPath()
    }

    /// Four straight rays with round ends around the origin. `notch` softens the corners between the rays.
    private static func spark(reach: CGFloat, tip: CGFloat, waist: CGFloat, notch: CGFloat) -> CGPath {
        let path = CGMutablePath()
        // Angle between the ray axis and its side: the side touches the round end and passes through the waist corner
        let dx = reach - tip - waist
        let lean = atan2(waist, dx) - asin(tip / hypot(waist, dx))
        for ray in 0..<4 {
            let turn = CGAffineTransform(rotationAngle: CGFloat(ray) * .pi / 2)
            let start = -(CGFloat.pi / 2 - lean), end = CGFloat.pi / 2 - lean
            let from = CGPoint(x: reach - tip + tip * cos(start), y: tip * sin(start))
            if ray == 0 { path.move(to: from, transform: turn) } else { path.addLine(to: from, transform: turn) }
            path.addArc(center: CGPoint(x: reach - tip, y: 0), radius: tip, startAngle: start, endAngle: end, clockwise: false, transform: turn)
            path.addLine(to: CGPoint(x: waist + notch * cos(lean), y: waist - notch * sin(lean)), transform: turn)
            path.addQuadCurve(to: CGPoint(x: waist - notch * sin(lean), y: waist + notch * cos(lean)), control: CGPoint(x: waist, y: waist), transform: turn)
        }
        path.closeSubpath()
        return path
    }
}
