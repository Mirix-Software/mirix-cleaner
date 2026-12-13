import SwiftUI

enum NavigationTab: String, CaseIterable, Identifiable, Sendable {
    case clean = "Clean"
    case apps = "Apps"
    case optimize = "Optimize"
    case analyze = "Analyze"
    case status = "Status"

    var id: String { rawValue }

    var planet: PlanetKind {
        switch self {
        case .clean: return .earth
        case .apps: return .mars
        case .optimize: return .mercury
        case .analyze: return .jupiter
        case .status: return .sun
        }
    }

    var planetDisplayName: String {
        planet.displayName
    }

    var loreQuote: String {
        switch self {
        case .clean:
            return "Mountain rain washes old dust away.\nThe ebbing tide leaves all things new."
        case .apps:
            return "Red sands bury old traces.\nA great wind opens the road."
        case .optimize:
            return "Closest to the sun, swiftest in flight.\nThe lightest touch, and nothing stalls."
        case .analyze:
            return "The widest eye of all.\nNo grain too small to find."
        case .status:
            return "The light that never sleeps.\nEvery pulse shows in its glow."
        }
    }

    var loreAccentColor: Color {
        switch self {
        case .clean: return Color(hex: 0x6296D6)
        case .apps: return Color(hex: 0xC9684B)
        case .optimize: return Color(hex: 0x9C9C9C)
        case .analyze: return Color(hex: 0xC69A6B)
        case .status: return Color(hex: 0xE2AE46)
        }
    }

    var keyboardShortcutIndex: String {
        switch self {
        case .clean: return "1"
        case .apps: return "2"
        case .optimize: return "3"
        case .analyze: return "4"
        case .status: return "5"
        }
    }
}

enum PlanetKind: String, CaseIterable, Identifiable, Sendable {
    case earth
    case moon
    case mars
    case mercury
    case jupiter
    case sun

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .earth: return "Earth"
        case .moon: return "Moon"
        case .mars: return "Mars"
        case .mercury: return "Mercury"
        case .jupiter: return "Jupiter"
        case .sun: return "Sun"
        }
    }

    var textureFilename: String {
        switch self {
        case .earth: return "earth"
        case .moon: return "moon"
        case .mars: return "mars"
        case .mercury: return "mercury"
        case .jupiter: return "jupiter"
        case .sun: return "sun"
        }
    }

    var rotationDuration: Double {
        switch self {
        case .earth: return 46
        case .moon: return 65
        case .mars: return 50
        case .mercury: return 58
        case .jupiter: return 32
        case .sun: return 40
        }
    }

    var axialTiltDegrees: Double {
        switch self {
        case .earth: return 23.4
        case .moon: return 6.7
        case .mars: return 25.0
        case .mercury: return 2.0
        case .jupiter: return 3.1
        case .sun: return 7.2
        }
    }
}
