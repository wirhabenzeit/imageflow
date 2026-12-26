import Foundation
import ImageFlowBookCore
import ImageFlowBookRules

/// What a template says of itself when it is loaded, in its default format.
public struct DeclaredTemplate: Sendable {
    public let template: Template
    /// `TemplateInfo` of src/desktop.ts as it was reported.
    let info: Record

    /// Reads the answer of `DeclarationsPage`. Throws what is wrong with the template.
    public init(answer: Data) throws {
        template = try DefaultFormatDeclarations(reported: Array(answer)).template
        info = Record(try JSONParser.parse(answer).object?.object("info") ?? JObject())
    }
    var openings: [Value] { info["openingSpreads"]?.list ?? [] }
}

/// A template that a book can be made from: one of the app's, or one that the user has imported.
public struct LibraryTemplate: Identifiable, Equatable, Sendable {
    /// A package in its saved bundle. `license`: the declared one, or "".
    public struct Package: Equatable, Sendable { public let name: String, version: String, license: String }

    public let id: String, version: String, label: String, description: String?
    /// The labels of its formats and layouts.
    public let formats: [String], layouts: [String]
    /// How many spreads a new book can start with.
    public let openingSpreads: Int
    /// "Square", "Landscape" or "Portrait"; and the width of the trimmed page by its height.
    public let shape: String?, aspect: Double?
    public let isBuiltIn: Bool
    /// An imported one takes the place of a built-in one with its ID.
    public internal(set) var replacesBuiltIn = false
    public let importedAt: Date?, importedFrom: String?
    /// "" for one that cannot be read.
    public let hash: String
    public let packages: [Package]
    /// The sites it reaches once it may.
    public let network: [String]
    /// Why no book can be made from it.
    public let unavailable: String?
    /// The template itself. Not to be written to.
    public let folder: URL
    /// The picture it brings of itself, or else one that was drawn of its first spread.
    public internal(set) var picture: URL?
    /// What a new book of it is called unless the user says otherwise.
    public let bookName: String

    init(_ declared: DeclaredTemplate?, id: String, hash: String, folder: URL, files: [String: Data], isBuiltIn: Bool, bookName: String? = nil, importedAt: Date? = nil, importedFrom: String? = nil,
         unavailable: String? = nil) {
        let template = declared?.template, geometry = template?.format.geometry
        self.id = template?.id ?? id
        version = template?.version ?? ""
        label = template.flatMap { $0.label ?? $0.id } ?? id
        description = template?.description.flatMap { $0.isEmpty ? nil : $0 }
        let named = template?.formats.entries.map(\.value) ?? []
        formats = named.isEmpty ? template.map { [$0.format.label] } ?? [] : named
        layouts = template?.layouts.entries.map(\.value.label) ?? []
        openingSpreads = declared?.openings.count ?? 0
        // Of the trimmed page. The Electron app takes the bleed in, which is not the same on all sides, and calls a square book Portrait.
        shape = geometry.map { $0.trimWidth == $0.trimHeight ? "Square" : $0.trimWidth > $0.trimHeight ? "Landscape" : "Portrait" }
        aspect = geometry.map { $0.trimWidth / $0.trimHeight }
        (self.isBuiltIn, self.importedAt, self.importedFrom, self.hash, self.folder, self.unavailable) = (isBuiltIn, importedAt, importedFrom, hash, folder, unavailable)
        packages = Self.packages(files["vendor/manifest.json"])
        network = template?.network ?? []
        picture = TemplatePicture.path(template?.preview, in: files).map { folder.appendingPathComponent($0) }
        self.bookName = bookName ?? "Untitled " + label
    }

    /// One line about its size: “Landscape · 3 formats”.
    public var formatSummary: String { [shape, formats.count > 1 ? "\(formats.count) formats" : shape == nil ? formats.first : nil].compactMap { $0 }.joined(separator: " · ") }

    static func packages(_ manifest: Data?) -> [Package] {
        guard let manifest, let json = try? JSONParser.parse(manifest).object, let packages = json.object("packages") else { return [] }
        return packages.entries.sorted { $0.key.localizedCompare($1.key) == .orderedAscending }.map { name, version in
            let license = json.object("licenseNames")?.string(name) ?? json.object("licenses")?.string(name) ?? ""
            return Package(name: name, version: version.string ?? "", license: license.hasPrefix("LICENSES/") ? "" : license)
        }
    }
}

/// What importing a template would do to the library.
public struct TemplateImport: Sendable {
    public enum Kind: Sendable { case new, newer, same, changed, older }
    public let kind: Kind
    public let template: LibraryTemplate
    /// The one with its ID that is there.
    public let current: LibraryTemplate?
}

public struct ImportResult: Equatable, Sendable {
    public enum Status: Equatable, Sendable { case imported, replaced, unchanged, cancelled, failed(TemplateProblem) }
    public let source: URL, status: Status
    /// nil for one that could not be read.
    public let id: String?, name: String?
    public var isInLibrary: Bool { [.imported, .replaced, .unchanged].contains(status) }

    /// In a line, for the user (`describeImport`).
    public var words: String {
        let name = name ?? source.lastPathComponent
        switch status {
        case .imported: return "\(name) was added to the library."
        case .replaced: return "\(name) replaced the earlier version in the library."
        case .unchanged: return "\(name) is already in the library."
        case .cancelled: return "\(name) was not imported."
        case .failed(let problem): return "\(name) could not be imported. \(problem.message)"
        }
    }
}

/// As dot-separated numbers, so 1.10.0 comes after 1.9.2; what is no number compares as text.
public func compareVersions(_ a: String, _ b: String) -> ComparisonResult {
    func parts(_ version: String) -> [String] { version.split(omittingEmptySubsequences: false) { ".+-".contains($0) }.map(String.init) }
    let (left, right) = (parts(a), parts(b))
    for index in 0..<max(left.count, right.count) {
        let x = index < left.count ? left[index] : "0", y = index < right.count ? right[index] : "0"
        let order: ComparisonResult
        if let m = Int(x), let n = Int(y) { order = m < n ? .orderedAscending : m > n ? .orderedDescending : .orderedSame } else { order = x.localizedCompare(y) }
        if order != .orderedSame { return order }
    }
    return .orderedSame
}
