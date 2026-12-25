import Foundation

enum CleanPhase: Equatable, Sendable {
    case idle
    case scanning(currentCategory: String, bytesFound: Int64, itemsFound: Int)
    case found
    case reviewing
    case cleaning(currentItem: String, progress: Double)
    case completed(freedBytes: Int64, removedItems: Int)

    /// The phase without its payload, so progress ticks do not count as a phase change for animations.
    enum Stage: Hashable { case idle, scanning, found, reviewing, cleaning, completed }

    var stage: Stage {
        switch self {
        case .idle: return .idle
        case .scanning: return .scanning
        case .found: return .found
        case .reviewing: return .reviewing
        case .cleaning: return .cleaning
        case .completed: return .completed
        }
    }
}

enum CleanItemAction: Sendable, Hashable {
    case removePath
    case removeStaleChildren(olderThanSeconds: TimeInterval)
    case simctlDeleteUnavailable
    case brewCleanup
    case dockerPrune
    case goCleanCache
    case goCleanModCache
    case tmutilDelete
}

struct CleanItem: Identifiable, Hashable, Sendable {
    let id: UUID
    let name: String
    let path: String
    let sizeBytes: Int64
    let detail: String
    let requiresAdmin: Bool
    let action: CleanItemAction
    /// Set for items offered because nobody uses them. The cleanup skips the item when anything inside is newer.
    let unchangedSince: Date?
    /// The project around a build. It has to stay unused as well.
    let project: String?
    /// Files in an archive that do not belong to the program in it. Such an archive is asked about before it is checked.
    let otherFiles: Int
    var isSelected: Bool

    init(
        id: UUID = UUID(),
        name: String,
        path: String,
        sizeBytes: Int64,
        detail: String = "",
        requiresAdmin: Bool = false,
        action: CleanItemAction = .removePath,
        unchangedSince: Date? = nil,
        project: String? = nil,
        otherFiles: Int = 0,
        isSelected: Bool = true
    ) {
        self.id = id
        self.name = name
        self.path = path
        self.sizeBytes = sizeBytes
        self.detail = detail
        self.requiresAdmin = requiresAdmin
        self.action = action
        self.unchangedSince = unchangedSince
        self.project = project
        self.otherFiles = otherFiles
        self.isSelected = isSelected
    }

    func with(sizeBytes: Int64) -> CleanItem {
        CleanItem(
            id: id, name: name, path: path, sizeBytes: sizeBytes, detail: detail,
            requiresAdmin: requiresAdmin, action: action, unchangedSince: unchangedSince, project: project,
            otherFiles: otherFiles, isSelected: isSelected
        )
    }
}

/// A browser that works with its cache now, so it has to be quit before the cleanup.
struct OpenBrowser: Hashable, Sendable {
    let name: String
    let sizeBytes: Int64
}

struct CleanCategory: Identifiable, Sendable {
    let id: String
    let title: String
    let subtitle: String
    let safetyNote: String
    let iconName: String
    var items: [CleanItem]
    var isExpanded: Bool = false
    /// Checkbox state while the row has no items. Only Trash stays visible empty, because the cleanup itself fills it.
    var isSelectedWhenEmpty: Bool = false
    /// Shown instead of a size while the row has no items.
    var emptyLabel: String = "Empty"

    /// Data of removed apps. Unlike caches and builds, nothing can create it again.
    var holdsUserData: Bool { id == "app_leftovers" }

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
        items.isEmpty ? isSelectedWhenEmpty : items.allSatisfy(\.isSelected)
    }

    var partiallySelected: Bool {
        selectedCount > 0 && selectedCount < items.count
    }

    /// Checks everything, or clears it when everything is checked. Archives with other files in them are never checked along
    /// with the rest, the ones that were left out are returned.
    mutating func toggleAll() -> [CleanItem] {
        let plain = items.filter { $0.otherFiles == 0 }
        let isOn = plain.isEmpty ? !allSelected : !plain.allSatisfy(\.isSelected)
        isSelectedWhenEmpty = isOn
        for index in items.indices where !isOn || items[index].otherFiles == 0 {
            items[index].isSelected = isOn
        }
        return isOn ? items.filter { !$0.isSelected } : []
    }

    /// Returns the item when it stays unchecked until the person agrees to it.
    mutating func toggle(_ itemID: UUID) -> [CleanItem] {
        guard let index = items.firstIndex(where: { $0.id == itemID }) else { return [] }
        if items[index].otherFiles > 0 && !items[index].isSelected { return [items[index]] }
        items[index].isSelected.toggle()
        return []
    }
}

extension [CleanCategory] {
    /// Selected data of removed apps that a cleanup deletes right away instead of leaving it in Trash.
    func userDataDeletedForGood(moveToTrash: Bool) -> [CleanItem] {
        let emptiesTrash = first { $0.id == "trash" }?.allSelected == true
        guard emptiesTrash || !moveToTrash else { return [] }
        return filter(\.holdsUserData).flatMap(\.items).filter(\.isSelected)
    }

    /// Whatever is in Trash after a cleanup was kept there on purpose or was not selected. The row shows it unchecked, so the
    /// next cleanup of the same list does not empty it silently.
    mutating func showInTrash(_ items: [CleanItem]) {
        guard let trash = firstIndex(where: { $0.id == "trash" }) else { return }
        self[trash].items = items.map { item in
            var item = item
            item.isSelected = false
            return item
        }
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
    let extraPaths: [String]
    let sizeBytes: Int64
    let ageDays: Int
    var isSelected: Bool

    var allPaths: [String] {
        extraPaths.isEmpty ? [path] : [path] + extraPaths
    }

    init(
        id: UUID = UUID(),
        name: String,
        path: String,
        extraPaths: [String] = [],
        sizeBytes: Int64,
        ageDays: Int = 0,
        isSelected: Bool = true
    ) {
        self.id = id
        self.name = name
        self.path = path
        self.extraPaths = extraPaths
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

    var allSelected: Bool {
        !entries.isEmpty && entries.allSatisfy(\.isSelected)
    }

    var partiallySelected: Bool {
        selectedCount > 0 && selectedCount < entries.count
    }
}
