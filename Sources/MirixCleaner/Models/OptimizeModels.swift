import Foundation

enum OptimizePhase: Equatable, Sendable {
    case idle
    case reviewing
    case running(currentTask: String, completed: Int, total: Int)
    case completed(completedCount: Int, summary: String)

    /// The phase without its payload, so progress ticks do not count as a phase change for animations.
    enum Stage: Hashable { case idle, reviewing, running, completed }

    var stage: Stage {
        switch self {
        case .idle: return .idle
        case .reviewing: return .reviewing
        case .running: return .running
        case .completed: return .completed
        }
    }
}

enum OptimizeTaskStatus: Equatable, Sendable {
    case pending
    case running
    case succeeded(String)
    case skipped(String)
    case failed(String)
}

struct OptimizeTaskItem: Identifiable, Sendable {
    let id: String
    let actionKey: String
    let title: String
    let subtitle: String
    let iconName: String
    let requiresAdmin: Bool
    var isSelected: Bool = true
    var status: OptimizeTaskStatus = .pending
}
