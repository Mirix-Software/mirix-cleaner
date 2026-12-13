import Foundation

enum OptimizePhase: Equatable, Sendable {
    case idle
    case reviewing
    case running(currentTask: String, completed: Int, total: Int)
    case completed(completedCount: Int, summary: String)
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
