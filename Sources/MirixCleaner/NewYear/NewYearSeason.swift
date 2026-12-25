import SwiftUI

/// The days when the app wears its New Year look: December 15 to January 14 by the clock of this Mac.
enum NewYearSeason {
    static func contains(_ date: Date, timeZone: TimeZone = .current) -> Bool {
        // The calendar from System Settings may count other months
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let day = calendar.component(.day, from: date)
        switch calendar.component(.month, from: date) {
        case 12: return day >= 15
        case 1: return day <= 14
        default: return false
        }
    }
}

private struct NewYearLookKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Snow, ornaments and a tree of stars. It is on in the main window only.
    var newYearLook: Bool {
        get { self[NewYearLookKey.self] }
        set { self[NewYearLookKey.self] = newValue }
    }
}

/// Random numbers that repeat with the same seed, so every snow cap keeps its shape.
struct SeededRandom {
    private var state: Int

    init(seed: Int) {
        state = seed
    }

    /// From 0 to 1
    mutating func next() -> Double {
        state = state * 16807 % 2_147_483_647
        return Double(state - 1) / 2_147_483_646
    }

    mutating func next(in range: ClosedRange<Double>) -> Double {
        range.lowerBound + (range.upperBound - range.lowerBound) * next()
    }
}
