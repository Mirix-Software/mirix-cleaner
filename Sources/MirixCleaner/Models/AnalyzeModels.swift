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

    enum CodingKeys: String, CodingKey {
        case scanStatus = "scan_status"
        case name
        case path
        case size
        case isDir = "is_dir"
    }
}

struct AnalyzePayload: Codable, Sendable {
    let scanStatus: String?
    let path: String
    let overview: Bool?
    let entries: [AnalyzeEntry]?

    enum CodingKeys: String, CodingKey {
        case scanStatus = "scan_status"
        case path
        case overview
        case entries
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
