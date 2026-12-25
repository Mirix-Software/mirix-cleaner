import Foundation

enum AppsSubTab: String, CaseIterable, Identifiable, Sendable {
    case uninstall = "Uninstall"
    case updates = "Updates"
    case startup = "Startup"

    var id: String { rawValue }
}

enum AppSortOrder: String, CaseIterable, Identifiable, Sendable {
    case name = "Name"
    case size = "App Size"
    case lastUsed = "Last Used"
    case installed = "Installed"

    var id: String { rawValue }
}

enum AppNoticeSeverity: Sendable {
    case success
    case warning
    case error
}

struct AppNotice: Equatable, Sendable {
    let message: String
    let severity: AppNoticeSeverity
}

enum MoleUninstallSection: String, Hashable, Sendable {
    case autoRemove
    case systemAuto
    case personalDefaultRemove
    case personalKept
    case reviewOnly

    var isMoreToReview: Bool {
        self == .personalKept
    }

    var isReviewOnly: Bool {
        self == .reviewOnly
    }

    var isPersonalData: Bool {
        self == .personalDefaultRemove || self == .personalKept
    }

    var isMandatoryUnderMole: Bool {
        self == .autoRemove || self == .systemAuto
    }
}

enum LeftoverKind: String, Sendable {
    case application = "Application"
    case tempCache = "Temporary Cache"
    case cache = "App Cache"
    case httpStorage = "HTTP Storage"
    case cookies = "Cookies"
    case sharedFileList = "Shared File List"
    case electronCache = "Electron Cache"
    case preferences = "Preferences"
    case appSupport = "Application Support"
    case container = "Container"
    case groupContainer = "Group Container"
    case appScripts = "App Scripts"
    case savedState = "Saved State"
    case webKit = "WebKit Data"
    case logs = "Logs"
    case diagnostics = "Diagnostic Report"
    case launchAgent = "Launch Agent"
    case receipts = "Install Receipt"
    case systemData = "System Data"
    case reviewOnly = "Review Only"

    var isUserData: Bool {
        switch self {
        case .preferences, .appSupport, .container, .groupContainer:
            return true
        default:
            return false
        }
    }
}

struct AppLeftoverItem: Identifiable, Hashable, Sendable {
    let id: UUID
    let kind: LeftoverKind
    let path: String
    let displayPath: String
    let sizeBytes: Int64
    let moleSection: MoleUninstallSection
    var isSelected: Bool

    init(
        id: UUID = UUID(),
        kind: LeftoverKind,
        path: String,
        displayPath: String,
        sizeBytes: Int64,
        moleSection: MoleUninstallSection = .autoRemove,
        isSelected: Bool
    ) {
        self.id = id
        self.kind = kind
        self.path = path
        self.displayPath = displayPath
        self.sizeBytes = sizeBytes
        self.moleSection = moleSection
        self.isSelected = isSelected
    }
}

struct InstalledApp: Identifiable, Sendable {
    let id: String // path
    let name: String
    let bundleID: String
    let version: String
    let path: String
    let appSizeBytes: Int64
    let dataSizeBytes: Int64
    let lastUsedDate: Date?
    let installedDate: Date?
    let isRunning: Bool
    let isMenuBarApp: Bool
    let isHomebrewCask: Bool
    let isAppStore: Bool
    let moUninstallName: String?
    var moleVerifiedTarget: String? = nil
    var leftovers: [AppLeftoverItem]
    var leftoversScanned: Bool = false
    var isSelected: Bool = false
    var isExpanded: Bool = false

    var readyToRemoveItems: [AppLeftoverItem] {
        leftovers.filter { !$0.moleSection.isMoreToReview && !$0.moleSection.isReviewOnly }
    }

    var moreToReviewItems: [AppLeftoverItem] {
        leftovers.filter { $0.moleSection.isMoreToReview }
    }

    var reviewOnlyItems: [AppLeftoverItem] {
        leftovers.filter { $0.moleSection.isReviewOnly }
    }

    var selectedRemovalBytes: Int64 {
        if leftoversScanned {
            return leftovers.filter(\.isSelected).reduce(0) { $0 + $1.sizeBytes }
        }
        return appSizeBytes
    }

    var moreToReviewBytes: Int64 {
        moreToReviewItems.filter { !$0.isSelected }.reduce(0) { $0 + $1.sizeBytes }
    }

    var isLongUnused: Bool {
        guard !isRunning && !isMenuBarApp, let date = lastUsedDate ?? installedDate else { return false }
        return Date().timeIntervalSince(date) >= 86400 * 120
    }

    var activeStatusText: String {
        if isMenuBarApp {
            return "Menu bar app"
        }
        if isRunning {
            return "active now"
        }
        guard let date = lastUsedDate ?? installedDate else { return "never opened" }
        let seconds = Date().timeIntervalSince(date)
        if seconds < 120 {
            return "activity just now"
        } else if seconds < 3600 {
            let mins = max(1, Int(seconds / 60))
            return mins == 1 ? "activity 1 minute ago" : "activity \(mins) minutes ago"
        } else if seconds < 86400 {
            let hrs = max(1, Int(seconds / 3600))
            return hrs == 1 ? "activity 1 hour ago" : "activity \(hrs) hours ago"
        } else if seconds < 86400 * 7 {
            let days = max(1, Int(seconds / 86400))
            return days == 1 ? "activity 1 day ago" : "activity \(days) days ago"
        } else if seconds < 86400 * 30 {
            let weeks = max(1, Int(seconds / (86400 * 7)))
            return weeks == 1 ? "activity 1 week ago" : "activity \(weeks) weeks ago"
        } else {
            let months = max(1, Int(seconds / (86400 * 30)))
            return months == 1 ? "opened 1 month ago" : "opened \(months) months ago"
        }
    }
}

enum CaskUpgradeResult: Sendable, Equatable {
    case updated
    case alreadyUpToDate
    case cancelled
    case failed(String)
}

struct AppUpdateItem: Identifiable, Sendable {
    let id: String
    let name: String
    let token: String
    let upgradeToken: String
    let currentVersion: String
    let latestVersion: String
    let appPath: String?
    var isUpdating: Bool = false
    var isUpdated: Bool = false
    var errorMessage: String? = nil

    init(
        id: String,
        name: String,
        token: String,
        upgradeToken: String? = nil,
        currentVersion: String,
        latestVersion: String,
        appPath: String?,
        isUpdating: Bool = false,
        isUpdated: Bool = false,
        errorMessage: String? = nil
    ) {
        self.id = id
        self.name = name
        self.token = token
        self.upgradeToken = upgradeToken ?? token
        self.currentVersion = currentVersion
        self.latestVersion = latestVersion
        self.appPath = appPath
        self.isUpdating = isUpdating
        self.isUpdated = isUpdated
        self.errorMessage = errorMessage
    }
}

struct StartupItem: Identifiable, Sendable {
    let id: String
    let label: String
    let program: String
    let plistPath: String
    let scope: String
    var isEnabled: Bool
    var isRunning: Bool
}
