import Foundation
import CoreGraphics

enum AnalyzeSidebarMode: String, CaseIterable, Identifiable, Sendable {
    case thisFolder = "This Folder"
    case largestFiles = "Largest Files"
    var id: String { rawValue }
}

struct AnalyzeEntry: Identifiable, Hashable, Codable, Sendable {
    var id: String { path }
    let scanStatus: String?
    let name: String
    let path: String
    let size: Int64
    let isDir: Bool
    let insight: Bool?

    init(
        scanStatus: String?,
        name: String,
        path: String,
        size: Int64,
        isDir: Bool,
        insight: Bool? = nil
    ) {
        self.scanStatus = scanStatus
        self.name = name
        self.path = path
        self.size = size
        self.isDir = isDir
        self.insight = insight
    }

    enum CodingKeys: String, CodingKey {
        case scanStatus = "scan_status"
        case name
        case path
        case size
        case isDir = "is_dir"
        case insight
    }
}

struct AnalyzeLargeFile: Codable, Sendable {
    let name: String
    let path: String
    let size: Int64
}

struct AnalyzePayload: Codable, Sendable {
    let scanStatus: String?
    let path: String
    let overview: Bool?
    let entries: [AnalyzeEntry]?
    let largeFiles: [AnalyzeLargeFile]?
    let totalSize: Int64?

    enum CodingKeys: String, CodingKey {
        case scanStatus = "scan_status"
        case path
        case overview
        case entries
        case largeFiles = "large_files"
        case totalSize = "total_size"
    }
}

struct TreemapTile: Identifiable, Sendable {
    let id: String
    let name: String
    let path: String?
    let size: Int64
    let isDir: Bool
    let isGroup: Bool
    let groupCount: Int
    let rect: CGRect
    let colorIndex: Int
}
