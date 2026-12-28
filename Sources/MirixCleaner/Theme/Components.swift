import SwiftUI
import AppKit

/// Native AppKit cursor-rect fallback for macOS 14 that switches to a pointing hand without stealing mouse events.
private final class HandCursorNSView: NSView {
    var enabled: Bool = true {
        didSet {
            if oldValue != enabled {
                window?.invalidateCursorRects(for: self)
            }
        }
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if enabled {
            addCursorRect(bounds, cursor: .pointingHand)
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}

private struct HandCursorRepresentable: NSViewRepresentable {
    let enabled: Bool

    func makeNSView(context: Context) -> HandCursorNSView {
        let v = HandCursorNSView()
        v.enabled = enabled
        return v
    }

    func updateNSView(_ nsView: HandCursorNSView, context: Context) {
        nsView.enabled = enabled
    }
}

extension View {
    /// Reliable macOS pointing-hand cursor that works everywhere including inside hidden titlebar,
    /// nav pills, Menu Bar popover, and buttons containing embedded NSViews (such as SceneKit moons).
    /// It marks an active element, so the window does not move by it.
    @ViewBuilder
    func handCursor(_ enabled: Bool = true) -> some View {
        if #available(macOS 15.0, *) {
            self.keepsWindowStill(enabled)
                .pointerStyle(enabled ? .link : .default)
        } else {
            self.keepsWindowStill(enabled)
                .background(HandCursorRepresentable(enabled: enabled))
                .onContinuousHover { phase in
                    switch phase {
                    case .active:
                        if enabled { NSCursor.pointingHand.set() }
                    case .ended:
                        NSCursor.arrow.set()
                    }
                }
        }
    }
}

enum ResourceLoader {
    static func image(named name: String, ext: String = "png", subdirectory: String? = nil) -> NSImage? {
        var bundles: [Bundle] = [Bundle.main]
        #if SWIFT_PACKAGE
        bundles.append(Bundle.module)
        #endif
        for bundle in bundles {
            if let sub = subdirectory,
               let url = bundle.url(forResource: name, withExtension: ext, subdirectory: sub),
               let img = NSImage(contentsOf: url) {
                return img
            }
            if let url = bundle.url(forResource: name, withExtension: ext),
               let img = NSImage(contentsOf: url) {
                return img
            }
        }
        return nil
    }
}

struct MirixEmblemView: View {
    var size: CGFloat = 28

    var body: some View {
        Group {
            if let img = ResourceLoader.image(named: "MirixEmblem", ext: "png") {
                Image(nsImage: img)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
            } else {
                ZStack {
                    Circle().fill(Color.white)
                    Image(systemName: "sparkles")
                        .font(.system(size: size * 0.52, weight: .bold))
                        .foregroundStyle(Color(hex: 0x15161A))
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
    }
}

/// The emblem of the navigation bar. It is black and white like the pill of the selected tab next to it.
struct MonochromeEmblemView: View {
    var size: CGFloat = 28

    var body: some View {
        Canvas { context, canvas in
            context.fill(Path(ellipseIn: CGRect(origin: .zero, size: canvas)), with: .color(.white))
            context.withCGContext { ctx in
                // The face sits in the circle like in the colored emblem
                let scale = canvas.width * 0.56 / MonochromeFace.side
                ctx.translateBy(x: canvas.width * 0.22, y: canvas.height * 0.225)
                ctx.scaleBy(x: scale, y: scale)
                MonochromeFace.draw(in: ctx, color: CGColor(srgbRed: 0.082, green: 0.086, blue: 0.102, alpha: 1))
            }
        }
        .frame(width: size, height: size)
    }
}

struct PrimaryPillButton: View {
    let title: String
    var minWidth: CGFloat = 216
    var height: CGFloat = 46
    var isDisabled: Bool = false
    /// Snow lies on the main button of a screen with a planet
    var wearsSnow: Bool = false
    let action: () -> Void

    @Environment(\.newYearLook) private var newYearLook
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 14.5, weight: .semibold))
                .foregroundStyle(Color(hex: 0x141518))
                .frame(minWidth: minWidth, minHeight: height)
                .padding(.horizontal, 26)
                .background(
                    Capsule()
                        .fill(Color.white.opacity(isDisabled ? 0.45 : (isHovering ? 0.94 : 1.0)))
                        .shadow(color: Color.white.opacity(isHovering ? 0.22 : 0.12), radius: isHovering ? 18 : 12, x: 0, y: 2)
                )
                .overlay(alignment: .top) {
                    if wearsSnow, newYearLook { SnowCap.button }
                }
                .scaleEffect(isHovering && !isDisabled ? 1.015 : 1.0)
                .animation(.spring(response: 0.22, dampingFraction: 0.78), value: isHovering)
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .handCursor(!isDisabled)
        .onHover { isHovering = $0 }
    }
}

struct SoftCheckbox: View {
    let isChecked: Bool
    var isPartial: Bool = false
    var tint: Color = Color(hex: 0x8BAFE8)
    var size: CGFloat = 17
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                    .fill(isChecked || isPartial ? tint : Color.clear)
                    .overlay(
                        RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                            .strokeBorder(
                                isChecked || isPartial ? tint : Color.white.opacity(0.28),
                                lineWidth: 1.25
                            )
                    )
                if isChecked {
                    Image(systemName: "checkmark")
                        .font(.system(size: size * 0.58, weight: .bold))
                        .foregroundStyle(Color(hex: 0x15161A))
                } else if isPartial {
                    Rectangle()
                        .fill(Color(hex: 0x15161A))
                        .frame(width: size * 0.52, height: 2)
                        .clipShape(Capsule())
                }
            }
            .frame(width: size, height: size)
            .contentShape(Rectangle().inset(by: -6))
        }
        .buttonStyle(.plain)
        .handCursor()
        .animation(.easeOut(duration: 0.14), value: isChecked)
    }
}

struct DismissCircleButton: View {
    let action: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(Color.white.opacity(isHovering ? 0.24 : 0.14))
                Image(systemName: "xmark")
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(Color.white.opacity(0.85))
            }
            .frame(width: 24, height: 24)
        }
        .buttonStyle(.plain)
        .handCursor()
        .onHover { isHovering = $0 }
    }
}

extension AnyTransition {
    /// The old content fades out before the new one fades in, so two texts never overlap when a screen changes phase.
    static var phaseSwap: AnyTransition {
        .asymmetric(
            insertion: .opacity.animation(.easeOut(duration: 0.18).delay(0.09)),
            removal: .opacity.animation(.easeOut(duration: 0.09))
        )
    }
}

/// Progress bar that keeps up with frequent updates. The native linear `ProgressView` glides for about half a second
/// per change without retargeting, so on a fast download it stood at 61% while the label already said 100%.
struct GlideProgressBar: View {
    let value: Double
    var tint: Color = .white
    var glide: Double = 0.08

    private var fraction: Double { min(max(value, 0), 1) }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.12))
                Capsule()
                    .fill(tint)
                    .frame(width: max(geo.size.height, geo.size.width * fraction))
            }
        }
        .frame(height: 6)
        .animation(.linear(duration: glide), value: fraction)
        .accessibilityElement()
        .accessibilityLabel("Progress")
        .accessibilityValue(Text(fraction, format: .percent.precision(.fractionLength(0))))
    }
}

struct BentoCard<Content: View>: View {
    var fill: Color = Color(hex: 0x221E14).opacity(0.55)
    var border: Color = Color.white.opacity(0.08)
    var cornerRadius: CGFloat = 14
    var padding: CGFloat = 14
    var borderWidth: CGFloat = 1
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .padding(padding)
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(fill)
                    .overlay(
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .strokeBorder(border, lineWidth: borderWidth)
                    )
            )
    }
}

struct BadgePill: View {
    let text: String
    var background: Color = Color.white.opacity(0.08)
    var foreground: Color = Color.white.opacity(0.72)

    var body: some View {
        Text(text)
            .font(.system(size: 10.5, weight: .medium))
            .monospacedDigit()
            .foregroundStyle(foreground)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(background)
            )
    }
}

struct SparklineView: View {
    let values: [Double]
    var color: Color
    var fillGradient: Bool = false
    var minMaxFixed: ClosedRange<Double>? = nil
    var minFloor: Double = 1.0
    var autoBaselinePad: Bool = false

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let pts = normalizedPoints(width: w, height: h)
            ZStack {
                if fillGradient && pts.count >= 2 {
                    polylinePath(points: pts, closedToBottom: h)
                        .fill(
                            LinearGradient(
                                colors: [color.opacity(0.36), color.opacity(0.03), color.opacity(0.0)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                }

                polylinePath(points: pts, closedToBottom: nil)
                    .stroke(color, style: StrokeStyle(lineWidth: 1.75, lineCap: .round, lineJoin: .round))
            }
        }
    }

    private func polylinePath(points: [CGPoint], closedToBottom: CGFloat?) -> Path {
        Path { path in
            guard let first = points.first else { return }
            if let bottom = closedToBottom {
                path.move(to: CGPoint(x: first.x, y: bottom))
                path.addLine(to: first)
            } else {
                path.move(to: first)
            }
            for pt in points.dropFirst() {
                path.addLine(to: pt)
            }
            if let bottom = closedToBottom, let last = points.last {
                path.addLine(to: CGPoint(x: last.x, y: bottom))
                path.closeSubpath()
            }
        }
    }

    private func normalizedPoints(width: CGFloat, height: CGFloat) -> [CGPoint] {
        let data = values.isEmpty ? [0.0, 0.0] : (values.count == 1 ? [values[0], values[0]] : values)
        let lo: Double
        let hi: Double
        if let fixed = minMaxFixed {
            lo = fixed.lowerBound
            hi = fixed.upperBound
        } else if autoBaselinePad {
            let dMin = data.min() ?? 0
            let dMax = data.max() ?? minFloor
            let rawSpread = dMax - dMin
            if rawSpread < 0.5 {
                let pad = max(dMax * 0.45, minFloor * 0.5)
                lo = max(0, dMin - pad)
                hi = dMax + pad
            } else {
                let spread = max(rawSpread, minFloor * 0.35)
                lo = max(0, dMin - spread * 0.55)
                hi = dMax + spread * 0.30
            }
        } else {
            lo = 0.0
            hi = max(data.max() ?? minFloor, minFloor)
        }
        let span = max(hi - lo, 0.001)
        let step = width / CGFloat(max(data.count - 1, 1))
        let topPad: CGFloat = 3
        let botPad: CGFloat = 3
        let usableH = max(height - topPad - botPad, 2)
        return data.enumerated().map { idx, val in
            let clamped = min(max(val, lo), hi)
            let norm = (clamped - lo) / span
            let y = topPad + usableH * (1.0 - CGFloat(norm))
            return CGPoint(x: CGFloat(idx) * step, y: y)
        }
    }
}

/// Crisp dual-fan graphics card glyph matching Mole's GPU card header icon.
struct GPUCardIcon: View {
    var color: Color = AppTheme.amber
    var size: CGFloat = 12

    var body: some View {
        Canvas { ctx, sz in
            let w = sz.width
            let h = sz.height
            let rect = CGRect(x: 0.75, y: h * 0.14, width: w - 1.5, height: h * 0.72)
            let outline = Path(roundedRect: rect, cornerRadius: 2.0)
            ctx.stroke(outline, with: .color(color), lineWidth: 1.1)

            let r = min(w, h) * 0.19
            let cy = rect.midY
            let c1 = CGRect(x: rect.minX + rect.width * 0.30 - r, y: cy - r, width: r * 2, height: r * 2)
            let c2 = CGRect(x: rect.minX + rect.width * 0.70 - r, y: cy - r, width: r * 2, height: r * 2)
            ctx.stroke(Path(ellipseIn: c1), with: .color(color), lineWidth: 1.0)
            ctx.stroke(Path(ellipseIn: c2), with: .color(color), lineWidth: 1.0)
        }
        .frame(width: size * 1.15, height: size)
    }
}

/// Screen cleaner squeegee/wiper glyph matching Mole's bottom tools Screen icon.
struct ScreenWiperIcon: View {
    var color: Color = Color.white.opacity(0.76)
    var size: CGFloat = 12

    var body: some View {
        Canvas { ctx, sz in
            let w = sz.width
            let h = sz.height
            let headRect = CGRect(x: 0.75, y: 0.75, width: w - 1.5, height: h * 0.42)
            ctx.stroke(Path(roundedRect: headRect, cornerRadius: 1.5), with: .color(color), lineWidth: 1.1)
            let midLine = Path { p in
                p.move(to: CGPoint(x: 1.2, y: headRect.maxY - 1.5))
                p.addLine(to: CGPoint(x: w - 1.2, y: headRect.maxY - 1.5))
            }
            ctx.stroke(midLine, with: .color(color.opacity(0.7)), lineWidth: 0.8)
            let handleRect = CGRect(x: w * 0.38, y: headRect.maxY, width: w * 0.24, height: h - headRect.maxY - 0.75)
            ctx.stroke(Path(roundedRect: handleRect, cornerRadius: 1.1), with: .color(color), lineWidth: 1.1)
        }
        .frame(width: size, height: size)
    }
}

/// Dual overlaid sparkline for Network Download (cyan) + Upload (emerald), matching Mole's Network chart.
struct DualSparklineView: View {
    let primaryValues: [Double]
    let secondaryValues: [Double]
    var primaryColor: Color = AppTheme.cyan
    var secondaryColor: Color = Color(hex: 0x5BE2A2)
    var minFloor: Double = 25.0

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let pData = padded(primaryValues)
            let sData = padded(secondaryValues)
            let peak = max(pData.max() ?? 0, sData.max() ?? 0, minFloor)
            let pPts = mapPoints(pData, width: w, height: h, hi: peak)
            let sPts = mapPoints(sData, width: w, height: h, hi: peak)

            ZStack {
                if sPts.count >= 2 {
                    smoothPath(points: sPts, closedToBottom: h)
                        .fill(
                            LinearGradient(
                                colors: [secondaryColor.opacity(0.24), secondaryColor.opacity(0.02)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                    smoothPath(points: sPts, closedToBottom: nil)
                        .stroke(secondaryColor.opacity(0.88), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                }
                if pPts.count >= 2 {
                    smoothPath(points: pPts, closedToBottom: h)
                        .fill(
                            LinearGradient(
                                colors: [primaryColor.opacity(0.28), primaryColor.opacity(0.02)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                    smoothPath(points: pPts, closedToBottom: nil)
                        .stroke(primaryColor, style: StrokeStyle(lineWidth: 1.65, lineCap: .round, lineJoin: .round))
                }
            }
        }
    }

    private func padded(_ values: [Double]) -> [Double] {
        if values.isEmpty { return [0, 0] }
        if values.count == 1 { return [values[0], values[0]] }
        return values
    }

    private func mapPoints(_ data: [Double], width: CGFloat, height: CGFloat, hi: Double) -> [CGPoint] {
        let span = max(hi, 0.001)
        let step = width / CGFloat(max(data.count - 1, 1))
        let topPad: CGFloat = 3
        let botPad: CGFloat = 2
        let usableH = max(height - topPad - botPad, 2)
        return data.enumerated().map { idx, val in
            let norm = min(1.0, max(0.0, val / span))
            let y = topPad + usableH * (1.0 - CGFloat(norm))
            return CGPoint(x: CGFloat(idx) * step, y: y)
        }
    }

    private func smoothPath(points: [CGPoint], closedToBottom: CGFloat?) -> Path {
        Path { path in
            guard let first = points.first else { return }
            if let bottom = closedToBottom {
                path.move(to: CGPoint(x: first.x, y: bottom))
                path.addLine(to: first)
            } else {
                path.move(to: first)
            }
            for i in 1..<points.count {
                let prev = points[i - 1]
                let cur = points[i]
                let midX = (prev.x + cur.x) * 0.5
                path.addCurve(
                    to: cur,
                    control1: CGPoint(x: midX, y: prev.y),
                    control2: CGPoint(x: midX, y: cur.y)
                )
            }
            if let bottom = closedToBottom, let last = points.last {
                path.addLine(to: CGPoint(x: last.x, y: bottom))
                path.closeSubpath()
            }
        }
    }
}

/// Reusable warm-dark detail popover matching Mole's clickable card badge popovers.
struct MetricPopoverRow: Identifiable, Sendable {
    var id: String { label }
    let label: String
    let value: String
    var secondaryText: String? = nil
    var copyableValue: String? = nil
}

struct MetricPopoverAction {
    let title: String
    var busyTitle: String? = nil
    var icon: String = "trash"
    var isDestructive: Bool = false
    var isBusy: Bool = false
    var confirmationTitle: String? = nil
    var confirmLabel: String = "Confirm"
    let action: () -> Void
}

struct MetricDetailPopoverView: View {
    let rows: [MetricPopoverRow]
    var action: MetricPopoverAction? = nil
    @State private var copiedID: String? = nil
    @State private var confirmingAction: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            ForEach(rows) { row in
                HStack(spacing: 18) {
                    Text(row.label)
                        .font(.system(size: 13))
                        .foregroundStyle(Color.white.opacity(0.66))
                        .frame(minWidth: 92, alignment: .leading)

                    HStack(spacing: 6) {
                        Text(row.value)
                            .font(.system(size: 13, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(Color.white.opacity(0.95))

                        if let sec = row.secondaryText, !sec.isEmpty {
                            Text(sec)
                                .font(.system(size: 12))
                                .monospacedDigit()
                                .foregroundStyle(Color.white.opacity(0.54))
                        }

                        if let copyVal = row.copyableValue, !copyVal.isEmpty, copyVal != "—" {
                            Button {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(copyVal, forType: .string)
                                copiedID = row.id
                                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                                    if copiedID == row.id { copiedID = nil }
                                }
                            } label: {
                                Image(systemName: copiedID == row.id ? "checkmark" : "doc.on.doc")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(copiedID == row.id ? Color(hex: 0x5BE2A2) : Color.white.opacity(0.45))
                            }
                            .buttonStyle(.plain)
                            .handCursor()
                        }
                    }
                    Spacer(minLength: 0)
                }
            }

            if let action {
                Divider()
                    .overlay(Color.white.opacity(0.08))
                    .padding(.top, 2)

                if confirmingAction && !action.isBusy, let prompt = action.confirmationTitle {
                    HStack(spacing: 8) {
                        Text(prompt)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.86))
                        Spacer(minLength: 4)
                        Button("Cancel") {
                            confirmingAction = false
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.68))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4.5)
                        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.white.opacity(0.08)))
                        .handCursor()

                        Button(action.confirmLabel) {
                            confirmingAction = false
                            action.action()
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(action.isDestructive ? Color(hex: 0xF38B82) : Color.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4.5)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(action.isDestructive ? Color(hex: 0xD95C57).opacity(0.22) : Color.white.opacity(0.14))
                        )
                        .handCursor()
                    }
                } else {
                    Button {
                        if action.confirmationTitle != nil {
                            confirmingAction = true
                        } else {
                            action.action()
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: action.icon)
                                .font(.system(size: 11, weight: .medium))
                            Text(action.isBusy ? (action.busyTitle ?? action.title) : action.title)
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .foregroundStyle(
                            action.isBusy
                                ? Color.white.opacity(0.42)
                                : (action.isDestructive ? Color(hex: 0xF38B82) : Color.white.opacity(0.90))
                        )
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6.5)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(action.isDestructive ? Color(hex: 0xD95C57).opacity(0.16) : Color.white.opacity(0.08))
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(action.isBusy)
                    .handCursor(!action.isBusy)
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 16)
        .frame(minWidth: 256)
        .background(Color(hex: 0x262015))
    }
}

struct ClickableBadgePill: View {
    let text: String
    let rows: () -> [MetricPopoverRow]
    var compact: Bool = false
    var action: MetricPopoverAction? = nil

    @State private var showPopover = false
    @State private var isHovering = false

    init(
        text: String,
        rows: @escaping @autoclosure () -> [MetricPopoverRow],
        compact: Bool = false,
        action: MetricPopoverAction? = nil
    ) {
        self.text = text
        self.rows = rows
        self.compact = compact
        self.action = action
    }

    var body: some View {
        Button {
            showPopover.toggle()
        } label: {
            Text(text)
                .font(.system(size: compact ? 9.8 : 11, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(Color.white.opacity(isHovering ? 0.94 : 0.76))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, compact ? 5 : 8)
                .padding(.vertical, compact ? 2 : 3.5)
                .background(
                    RoundedRectangle(cornerRadius: compact ? 4.5 : 6, style: .continuous)
                        .fill(Color.white.opacity(isHovering ? 0.14 : (compact ? 0.068 : 0.08)))
                )
        }
        .buttonStyle(.plain)
        .handCursor()
        .onHover { isHovering = $0 }
        .popover(isPresented: $showPopover, arrowEdge: .bottom) {
            MetricDetailPopoverView(rows: rows(), action: action)
        }
    }
}
