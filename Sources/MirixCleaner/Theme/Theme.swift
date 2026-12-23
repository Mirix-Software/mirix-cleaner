import SwiftUI

extension Color {
    init(hex: UInt32, opacity: Double = 1.0) {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        self.init(.sRGB, red: r, green: g, blue: b, opacity: opacity)
    }
}

struct PlanetPalette: Sendable {
    let topBackground: Color
    let bottomBackground: Color
    let accent: Color
    let cardFill: Color
    let cardHoverFill: Color
    let cardBorder: Color
    let checkboxFill: Color
    let linkColor: Color
}

enum AppTheme {
    static func palette(for tab: NavigationTab) -> PlanetPalette {
        switch tab {
        case .clean:
            return PlanetPalette(
                topBackground: Color(hex: 0x202741),
                bottomBackground: Color(hex: 0x181D31),
                accent: Color(hex: 0x7BA7E7),
                cardFill: Color.white.opacity(0.045),
                cardHoverFill: Color.white.opacity(0.075),
                cardBorder: Color.white.opacity(0.075),
                checkboxFill: Color(hex: 0x8BAFE8),
                linkColor: Color(hex: 0x84A9E2)
            )
        case .apps:
            return PlanetPalette(
                topBackground: Color(hex: 0x35221E),
                bottomBackground: Color(hex: 0x241715),
                accent: Color(hex: 0xCC8A76),
                cardFill: Color.white.opacity(0.044),
                cardHoverFill: Color.white.opacity(0.075),
                cardBorder: Color.white.opacity(0.075),
                checkboxFill: Color(hex: 0xB97E6D),
                linkColor: Color(hex: 0xCC8A76)
            )
        case .optimize:
            return PlanetPalette(
                topBackground: Color(hex: 0x31302F),
                bottomBackground: Color(hex: 0x242322),
                accent: Color(hex: 0xB8B8B8),
                cardFill: Color.white.opacity(0.045),
                cardHoverFill: Color.white.opacity(0.075),
                cardBorder: Color.white.opacity(0.08),
                checkboxFill: Color(hex: 0xA8A8A8),
                linkColor: Color(hex: 0xC8C8C8)
            )
        case .analyze:
            return PlanetPalette(
                topBackground: Color(hex: 0x462D1B),
                bottomBackground: Color(hex: 0x342114),
                accent: Color(hex: 0xD3A474),
                cardFill: Color.white.opacity(0.045),
                cardHoverFill: Color.white.opacity(0.08),
                cardBorder: Color.white.opacity(0.08),
                checkboxFill: Color(hex: 0xC99869),
                linkColor: Color(hex: 0xD8AD82)
            )
        case .status:
            return PlanetPalette(
                topBackground: Color(hex: 0x43391E),
                bottomBackground: Color(hex: 0x282316),
                accent: Color(hex: 0xE6B84C),
                cardFill: Color(hex: 0x241F14).opacity(0.55),
                cardHoverFill: Color(hex: 0x2E281A).opacity(0.75),
                cardBorder: Color.white.opacity(0.08),
                checkboxFill: Color(hex: 0xE6B84C),
                linkColor: Color(hex: 0xE6B84C)
            )
        }
    }

    static let aiCleanupPalette = PlanetPalette(
        topBackground: Color(hex: 0x1D292F),
        bottomBackground: Color(hex: 0x172126),
        accent: Color(hex: 0x8AAEE4),
        cardFill: Color.white.opacity(0.045),
        cardHoverFill: Color.white.opacity(0.075),
        cardBorder: Color.white.opacity(0.075),
        checkboxFill: Color(hex: 0x8BAEE6),
        linkColor: Color(hex: 0x84A9E2)
    )

    static let emerald = Color(hex: 0x4ADE80)
    static let mint = Color(hex: 0x34D399)
    static let amber = Color(hex: 0xE8B954)
    static let coral = Color(hex: 0xE57373)
    static let cyan = Color(hex: 0x4DC4E8)

    static let treemapPalette: [Color] = [
        Color(hex: 0x8F7463), // warm taupe
        Color(hex: 0x8D828F), // dusty lavender-slate
        Color(hex: 0x628A6C), // muted sage green
        Color(hex: 0xAF6646), // terracotta rust
        Color(hex: 0x8F6F46), // warm ochre
        Color(hex: 0x7A5B40), // rich umber
        Color(hex: 0x6B5A4D), // deep cocoa
        Color(hex: 0x856A5B), // soft clay
        Color(hex: 0x6D7E70)  // olive sage
    ]

    static func serifQuoteFont(size: CGFloat = 15) -> Font {
        .system(size: size, weight: .regular, design: .serif)
    }

    static func monoFont(size: CGFloat = 12, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }
}

enum ByteFormatter {
    static func format(_ bytes: Int64) -> String {
        if bytes <= 0 { return "Zero KB" }
        let b = Double(bytes)
        let kb = 1000.0
        let mb = kb * 1000.0
        let gb = mb * 1000.0
        let tb = gb * 1000.0
        if b >= tb || ((b / gb) * 10.0).rounded() / 10.0 >= 1000.0 {
            return String(format: "%.2f TB", b / tb)
        } else if b >= gb || ((b / mb) * 10.0).rounded() / 10.0 >= 1000.0 {
            let v = b / gb
            return v >= 100 ? String(format: "%.1f GB", v) : String(format: "%.2f GB", v)
        } else if b >= mb || (b / kb).rounded() >= 1000.0 {
            return String(format: "%.1f MB", b / mb)
        } else if b >= kb {
            return String(format: "%.0f KB", b / kb)
        } else {
            return "\(bytes) B"
        }
    }

    static func formatShort(_ bytes: Int64) -> String {
        if bytes <= 0 { return "0 B" }
        let b = Double(bytes)
        let kb = 1000.0
        let mb = kb * 1000.0
        let gb = mb * 1000.0
        let tb = gb * 1000.0
        if b >= tb || (b / gb).rounded() >= 1000.0 {
            return String(format: "%.1f TB", b / tb)
        } else if b >= gb || (b / mb).rounded() >= 1000.0 {
            let v = b / gb
            return v >= 100 ? String(format: "%.0f GB", v) : String(format: "%.1f GB", v)
        } else if b >= mb || (b / kb).rounded() >= 1000.0 {
            return String(format: "%.0f MB", b / mb)
        } else if b >= kb {
            return String(format: "%.0f KB", b / kb)
        } else {
            return "\(bytes) B"
        }
    }

    /// Formats RAM & process memory using binary 1024-base GiB/MiB (matching macOS Activity Monitor & Mole).
    static func formatMemory(_ bytes: Int64) -> String {
        if bytes <= 0 { return "0 MB" }
        let b = Double(bytes)
        let kb = 1024.0
        let mb = kb * 1024.0
        let gb = mb * 1024.0
        if b >= gb || ((b / mb) * 10.0).rounded() / 10.0 >= 1024.0 {
            let v = b / gb
            return v >= 100 ? String(format: "%.1f GB", v) : String(format: "%.2f GB", v)
        } else if b >= mb || (b / kb).rounded() >= 1024.0 {
            return String(format: "%.1f MB", b / mb)
        } else if b >= kb {
            return String(format: "%.0f KB", b / kb)
        } else {
            return "\(bytes) B"
        }
    }

    static func formatMemoryShort(_ bytes: Int64) -> String {
        if bytes <= 0 { return "0 MB" }
        let b = Double(bytes)
        let kb = 1024.0
        let mb = kb * 1024.0
        let gb = mb * 1024.0
        if b >= gb || (b / mb).rounded() >= 1024.0 {
            let v = b / gb
            let roundedInt = v.rounded()
            if abs(v - roundedInt) < 0.05 && v >= 8 {
                return "\(Int(roundedInt)) GB"
            }
            return v >= 100 ? String(format: "%.0f GB", v) : String(format: "%.1f GB", v)
        } else if b >= mb || (b / kb).rounded() >= 1024.0 {
            return String(format: "%.0f MB", b / mb)
        } else if b >= kb {
            return String(format: "%.0f KB", b / kb)
        } else {
            return "\(bytes) B"
        }
    }

    static func formatRate(_ mbPerSec: Double) -> (value: String, unit: String) {
        let bytesPerSec = max(0, mbPerSec) * 1_000_000.0
        if bytesPerSec >= 1_000_000_000 || ((bytesPerSec / 1_000_000.0) * 10.0).rounded() / 10.0 >= 1000.0 {
            return (String(format: "%.1f", bytesPerSec / 1_000_000_000), "GB/s")
        } else if bytesPerSec >= 1_000_000 || (bytesPerSec / 1_000.0).rounded() >= 1000.0 {
            return (String(format: "%.1f", bytesPerSec / 1_000_000), "MB/s")
        } else if bytesPerSec >= 1_000 || bytesPerSec.rounded() >= 1000.0 {
            return (String(format: "%.0f", bytesPerSec / 1_000), "KB/s")
        } else {
            return (String(format: "%.0f", bytesPerSec), "B/s")
        }
    }

    static func formatRateCompact(_ mbPerSec: Double) -> (value: String, unit: String) {
        let bytesPerSec = max(0, mbPerSec) * 1_000_000.0
        if bytesPerSec < 1_000 {
            return ("<1", "KB/s")
        }
        return formatRate(mbPerSec)
    }

    static func formatSpacedInt(_ value: Int) -> String {
        let s = String(value)
        guard s.count > 3 else { return s }
        var out = ""
        for (i, ch) in s.reversed().enumerated() {
            if i > 0 && i % 3 == 0 { out.append(" ") }
            out.append(ch)
        }
        return String(out.reversed())
    }
}
