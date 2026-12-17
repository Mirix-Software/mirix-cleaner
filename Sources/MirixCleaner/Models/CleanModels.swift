import Foundation

enum CleanPhase: Equatable, Sendable {
    case idle
    case scanning(currentCategory: String, bytesFound: Int64, itemsFound: Int)
    case found
    case reviewing
    case cleaning(currentItem: String, progress: Double)
    case completed(freedBytes: Int64, removedItems: Int)
}

struct CleanItem: Identifiable, Hashable, Sendable {
    let id: UUID
    let name: String
    let path: String
    let sizeBytes: Int64
    let detail: String
    let isMoleManaged: Bool
    var isSelected: Bool

    init(
        id: UUID = UUID(),
        name: String,
        path: String,
        sizeBytes: Int64,
        detail: String = "",
        isMoleManaged: Bool = false,
        isSelected: Bool = true
    ) {
        self.id = id
        self.name = name
        self.path = path
        self.sizeBytes = sizeBytes
        self.detail = detail
        self.isMoleManaged = isMoleManaged
        self.isSelected = isSelected
    }
}

struct CleanCategory: Identifiable, Sendable {
    let id: String
    let title: String
    let subtitle: String
    let safetyNote: String
    let iconName: String
    var items: [CleanItem]
    var isExpanded: Bool = false

    var totalBytes: Int64 {
        items.reduce(0) { $0 + $1.sizeBytes }
    }

    var selectedBytes: Int64 {
        items.filter(\.isSelected).reduce(0) { $0 + $1.sizeBytes }
    }

    var selectedCount: Int {
        items.filter(\.isSelected).count
    }

    var allSelected: Bool {
        !items.isEmpty && items.allSatisfy(\.isSelected)
    }

    var partiallySelected: Bool {
        selectedCount > 0 && selectedCount < items.count
    }
}

enum AISectionKind: String, CaseIterable, Identifiable, Sendable {
    case caches = "Caches and old versions"
    case sessions = "Sessions and worktrees"
    case unusedTools = "Unused tools and maintenance"

    var id: String { rawValue }

    var safetyNote: String {
        switch self {
        case .caches:
            return "Rebuilt automatically after removal"
        case .sessions:
            return "Removed sessions cannot be resumed, review each item"
        case .unusedTools:
            return "Uninstalling also removes its settings and sign-in data"
        }
    }
}

struct AICleanupEntry: Identifiable, Hashable, Sendable {
    let id: UUID
    let name: String
    let path: String
    let sizeBytes: Int64
    let ageDays: Int
    var isSelected: Bool

    init(
        id: UUID = UUID(),
        name: String,
        path: String,
        sizeBytes: Int64,
        ageDays: Int = 0,
        isSelected: Bool = true
    ) {
        self.id = id
        self.name = name
        self.path = path
        self.sizeBytes = sizeBytes
        self.ageDays = ageDays
        self.isSelected = isSelected
    }
}

struct AICleanupGroup: Identifiable, Sendable {
    let id: String
    let section: AISectionKind
    let title: String
    let subtitle: String
    let supportsAgeFilter: Bool
    var entries: [AICleanupEntry]
    var isExpanded: Bool = false

    var totalBytes: Int64 {
        entries.reduce(0) { $0 + $1.sizeBytes }
    }

    var selectedBytes: Int64 {
        entries.filter(\.isSelected).reduce(0) { $0 + $1.sizeBytes }
    }

    var selectedCount: Int {
        entries.filter(\.isSelected).count
    }

    var isSelected: Bool {
        !entries.isEmpty && entries.contains(where: \.isSelected)
    }
}
