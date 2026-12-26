import Foundation

// What the panels, the jobs and the status bar show of a book. The app makes it of the book itself (`ShownSheets`, `StripAssets`, `SwiftPanels`,
// `SwiftPages+Jobs`).

// MARK: The sheets, in the sidebar

struct SidebarSheetLabel: Codable, Equatable {
    let pages: String
    let name: String
}

struct SidebarSheetActions: Codable, Equatable {
    let add: Bool
    let duplicate: Bool
    let delete: Bool
    let up: Bool
    let down: Bool
    let start: Bool
    let end: Bool
}

struct SidebarSheetLayouts: Codable, Equatable {
    struct Choice: Codable, Equatable {
        let id: String
        let label: String
    }
    let current: String?
    let choices: [Choice]
}

struct SidebarBookInfo: Codable, Equatable {
    let title: String
    let pages: Int
    let spreads: Int
    let cover: String
    let coverLabel: String?
}

struct SidebarState: Codable, Equatable {
    let ids: [String]
    let movable: [Bool]
    let swappable: [Bool]
    let canUndo: Bool
    let canRedo: Bool
    var labels: [SidebarSheetLabel]? = nil
    var actions: [SidebarSheetActions]? = nil
    var layouts: [SidebarSheetLayouts]? = nil
    var book: SidebarBookInfo? = nil
}

struct BookInfo: Codable, Equatable {
    let title: String
    let hasCover: Bool
    var draftKey: String? = nil
    var formatLabel: String? = nil
    var sheetWidthMM: Double? = nil
    var sheetHeightMM: Double? = nil
}

// MARK: The asset strip

struct AssetPlace: Codable, Equatable {
    let label: String
    let sheet: Int
}

struct PhotoAsset: Codable, Equatable {
    let id: String
    let title: String
    let fileName: String
    let thumbnailPath: String?
    let originalPath: String?
    let rating: Int?
    let flag: String?
    let usage: String
    let unused: Bool
    let aspectRatio: Double?
    var color: String? = nil
    var favorite: Bool? = nil
    var provider: String? = nil
    var sourceState: String? = nil
    var sourceProblem: String? = nil
    var repairs: [String]? = nil
    var sourcePending: Bool? = nil
    var sourceOutOfDate: Bool? = nil
    var properties: [String]? = nil
    var keywords: [String]? = nil
    var caption: String? = nil
    var captured: String? = nil
    var capturedEstimated: Bool? = nil
    var importIndex: Int? = nil
    var places: [AssetPlace]? = nil
}

struct TextAsset: Codable, Equatable {
    let id: String
    let title: String
    let fileName: String
    let excerpt: String
    let words: Int
    let originalPath: String?
    let usage: String
    let unused: Bool
    var provider: String? = nil
    var sourceState: String? = nil
    var sourceProblem: String? = nil
    var repairs: [String]? = nil
    var sourcePending: Bool? = nil
    var sourceOutOfDate: Bool? = nil
    var importIndex: Int? = nil
    var places: [AssetPlace]? = nil
}

struct FileAsset: Codable, Equatable {
    let id: String
    let fileName: String
    let originalPath: String?
    let usage: String
    let unused: Bool
    var provider: String? = nil
    var sourceState: String? = nil
    var sourceProblem: String? = nil
    var repairs: [String]? = nil
    var sourcePending: Bool? = nil
    var sourceOutOfDate: Bool? = nil
    var places: [AssetPlace]? = nil
}

struct AssetState: Codable, Equatable {
    let photos: [PhotoAsset]
    let texts: [TextAsset]
    var files: [FileAsset]? = nil
    var fileTypes: [String]? = nil
    var book: String? = nil
    var importMode: String? = nil
}

// MARK: The layout picker

struct LayoutChoice: Codable, Equatable {
    let id: String
    let label: String
    let allowed: Bool
    let span: String
    let consequence: String
    let aspectRatio: Double
}

struct LayoutsState: Codable, Equatable {
    let spreadId: String
    let page: String?
    let current: String?
    let previewKey: String
    let batchRenderURL: String
    let choices: [LayoutChoice]
}

// MARK: The export and the book check

struct JobProgress: Codable, Equatable {
    let text: String
    var done: Int? = nil
    var total: Int? = nil
    var cancel: Bool? = nil
}

struct PreviewProgress: Codable, Equatable {
    var done: Int? = nil
    var total: Int? = nil
}

struct FindingPlace: Codable, Equatable {
    var spread: String? = nil
    var cover: Bool? = nil
    var page: String? = nil
    var box: String? = nil
    var place: String? = nil
    var path: String? = nil
    var line: Int? = nil
    var column: Int? = nil
    enum CodingKeys: String, CodingKey { case spread, cover, page, box, place = "where", path, line, column }
}

struct CheckFinding: Codable, Equatable {
    var code: String? = nil
    var stage: String? = nil
    let severity: String
    let message: String
    var suggestion: String? = nil
    var location: FindingPlace? = nil
    var occurrences: [FindingPlace]? = nil
    var needsPermission: Bool? = nil
}

struct CheckReport: Codable, Equatable {
    var state: String? = nil
    var revision: String? = nil
    var issues: [CheckFinding]? = nil
}
