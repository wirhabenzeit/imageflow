import Foundation

/// An asset of the book as the Inspector and the window that manages them all show it.
public struct AssetItem: Identifiable, Equatable, Sendable {
    /// A sheet that uses it, or keeps it out of sight.
    public struct Place: Equatable, Sendable {
        public let label: String, layout: String?
        /// As the sidebar counts the sheets; nil for the settings of the whole book.
        public let sheet: Int?
        public let isAside: Bool
        public init(_ label: String, layout: String? = nil, sheet: Int?, isAside: Bool = false) { (self.label, self.layout, self.sheet, self.isAside) = (label, layout, sheet, isAside) }
    }
    public let kind: AssetKind
    /// Its ID in the book, which another kind can have too.
    public let source: String
    public let name: String, fileName: String
    /// `package`, `linked`, `lightroom` or `photos`
    public let provider: String?
    /// Nil while it is not known, else as `PictureReport.State` has it.
    public var state: String?
    /// The state in a word or two; nil for one that is as it should be.
    public var stateLabel: String?
    public var problem: String?
    public var isPending = false, isOutOfDate = false
    public var usage = "Not placed", places: [Place] = [], isUnused = true
    public var thumbnailPath: String?
    /// The file, where it is on this Mac.
    public var path: String?
    /// What its provider offers for one that cannot be had: "locate", "locate-folder", "launch", "allow".
    public var repairs: [String] = []

    /// `kind` and `source` as the commands name it: "photo:…", "markdown:…" or "file:…".
    public var id: String { Self.key(kind, source) }
    public static func key(_ kind: AssetKind, _ source: String) -> String { (kind == .photo ? "photo:" : kind == .text ? "markdown:" : "file:") + source }
    public var isInBook: Bool { provider == nil || provider == "package" }
    public var isAvailable: Bool { state == nil || state == "available" }
    /// There is something to do about it. One whose preview is on its way needs nothing.
    public var needsAttention: Bool { AssetFilter.needsAttention(state: state, isPending: isPending, isOutOfDate: isOutOfDate) }

    public init(kind: AssetKind, source: String, name: String, fileName: String, provider: String?) {
        (self.kind, self.source, self.name, self.fileName, self.provider) = (kind, source, name, fileName, provider)
    }
}

extension AssetFilter {
    public static func needsAttention(state: String?, isPending: Bool, isOutOfDate: Bool) -> Bool { !isPending && (isOutOfDate || state != nil && state != "available") }
}
