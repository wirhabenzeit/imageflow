import Foundation
import ImageFlowBookCore
import ImageFlowPictures

/// Which asset of the book is meant: photos, texts and files may have the same ID.
public struct AssetKey: Hashable, Sendable {
    public let kind: AssetKind, id: String
    public init(_ kind: AssetKind, _ id: String) { (self.kind, self.id) = (kind, id) }
    /// As the edits name it: "photo:…", "markdown:…" or "file:…".
    public var text: String { (kind == .photo ? "photo:" : kind == .text ? "markdown:" : "file:") + id }
}

/// What can be done about an asset that cannot be had.
public enum AssetRepair: Sendable {
    /// The user says where its file is, or in which folder it and others are.
    case locate, locateFolder
    /// Lightroom Classic is opened.
    case launch
    /// The user lets the app read the Photos library.
    case allow
}

/// As Lightroom Classic flags a photo.
public enum PhotoFlag: String, Sendable { case pick, reject }

/// A photo, text or file of the book, as the Asset panel, the Inspector and the window that manages them all show it.
public struct AssetItem: Identifiable, Equatable, Sendable {
    /// What only a photo has.
    public struct Photo: Equatable, Sendable {
        /// Its width by its height, where they are known.
        public var aspectRatio: Double?
        public var rating: Int?, flag: PhotoFlag?, color: AssetColorLabel?, isFavorite = false
        /// Those its library has at all: a filter for others does not hide it.
        public var marks: Set<AssetViewOptions.Mark> = []
        public var keywords: [String] = [], caption: String?
        /// By the camera's clock, `YYYY-MM-DDTHH:MM:SS`; estimated where it is only the date of the file.
        public var captured: String?, isEstimated = false

        public init(aspectRatio: Double? = nil, rating: Int? = nil, flag: PhotoFlag? = nil, color: AssetColorLabel? = nil, isFavorite: Bool = false, marks: Set<AssetViewOptions.Mark> = [],
                    keywords: [String] = [], caption: String? = nil, captured: String? = nil, isEstimated: Bool = false) {
            (self.aspectRatio, self.rating, self.flag, self.color, self.isFavorite, self.marks) = (aspectRatio, rating, flag, color, isFavorite, marks)
            (self.keywords, self.caption, self.captured, self.isEstimated) = (keywords, caption, captured, isEstimated)
        }
    }
    /// What only a text has.
    public struct Text: Equatable, Sendable {
        /// How it begins, below its heading.
        public var excerpt = "", words = 0
        public init(excerpt: String = "", words: Int = 0) { (self.excerpt, self.words) = (excerpt, words) }
    }
    public enum Content: Equatable, Sendable { case photo(Photo), text(Text), file }
    /// A sheet that uses it, or keeps it out of sight.
    public struct Place: Equatable, Sendable {
        public let label: String, layout: String?
        /// As the sidebar counts the sheets; nil for the settings of the whole book.
        public let sheet: Int?
        public let isAside: Bool
        public init(_ label: String, layout: String? = nil, sheet: Int?, isAside: Bool = false) { (self.label, self.layout, self.sheet, self.isAside) = (label, layout, sheet, isAside) }
    }

    public var content: Content
    /// Its ID in the book, which another kind can have too.
    public let source: String
    /// Never empty where the file has a name.
    public let name: String, fileName: String
    /// Nil for one this version does not know.
    public let provider: SourceProvider?
    /// Nil while it is not known.
    public var state: PictureReport.State?
    public var problem: String?
    /// Its library has a newer version.
    public var isOutOfDate = false
    /// What its provider offers while it cannot be had.
    public var repairs: [AssetRepair] = []
    /// The pages in words, empty for one that is on none.
    public var usage = "", places: [Place] = [], isUnused = true
    public var thumbnailPath: String?
    /// The file, where it is on this Mac.
    public var path: String?
    /// In which order those of its kind came into the book.
    public var importIndex = 0

    public init(_ content: Content, source: String, name: String, fileName: String, provider: SourceProvider?, state: PictureReport.State? = nil, problem: String? = nil, isOutOfDate: Bool = false,
                repairs: [AssetRepair] = [], usage: String = "", places: [Place] = [], isUnused: Bool = true, thumbnailPath: String? = nil, path: String? = nil, importIndex: Int = 0) {
        (self.content, self.source, self.name, self.fileName, self.provider) = (content, source, name.isEmpty ? fileName : name, fileName, provider)
        (self.state, self.problem, self.isOutOfDate, self.repairs) = (state, problem, isOutOfDate, repairs)
        (self.usage, self.places, self.isUnused) = (usage, places, isUnused)
        (self.thumbnailPath, self.path, self.importIndex) = (thumbnailPath, path, importIndex)
    }

    public var kind: AssetKind { switch content { case .photo: .photo; case .text: .text; case .file: .file } }
    public var photo: Photo? { if case .photo(let photo) = content { photo } else { nil } }
    public var text: Text? { if case .text(let text) = content { text } else { nil } }
    public var id: AssetKey { AssetKey(kind, source) }

    public var isInBook: Bool { provider == nil || provider == .package }
    public var isAvailable: Bool { state == nil || state == .available }
    /// Its preview is on its way, which is no failure.
    public var isPending: Bool { state == .pending }
    /// There is something to do about it. One whose preview is on its way needs nothing.
    public var needsAttention: Bool { !isPending && (isOutOfDate || !isAvailable) }
    /// The state in a word or two, as the Electron strip's label; nil for one that is as it should be.
    public var stateLabel: String? {
        switch state {
        case nil, .available: isOutOfDate ? "Out of date" : nil
        case .pending: "Loading"
        case .missing: "Missing"
        case .offline: "Offline"
        case .denied: "No access"
        case .unapproved: problem == Self.isOnAnotherMac ? "On another Mac" : "Not approved"
        case .unreadable: "Unavailable"
        }
    }
    static let isOnAnotherMac = "Original on another Mac"
    /// The file to look at: of a photo its preview, if the original is not here.
    public var shownPath: String? { path ?? thumbnailPath }
    /// The sheets that have it, those that keep it out of sight last.
    public var sheets: [(label: String, sheet: Int)] {
        places.compactMap { place in place.sheet.map { (place.label + (place.isAside ? " (Set Aside)" : ""), $0) } }
    }
}
