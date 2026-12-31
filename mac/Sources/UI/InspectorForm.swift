import Foundation
import ImageFlowBookCore

/// One photo, text, photo set or element shown in the Inspector's "On this spread" section.
public struct InspectorContentItem: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case content(InspectorModel.Content.Kind)
        /// A text of the layout itself, which is marked on the page: the settings it edits, and which of the places with these it is.
        case marked(edits: [String], occurrence: Int)
    }
    public let id: String
    public let kind: Kind
    public let label: String
    public let value: String
    public let page: PageSide?
    /// The photo or text in it.
    public let source: String?
    /// The photos of a set.
    public let items: [InspectorContentItem]
    /// Whether this photo of a set is one more than the layout shows.
    public let isOverLimit: Bool

    public init(id: String, kind: Kind, label: String, value: String, page: PageSide? = nil, source: String? = nil, items: [InspectorContentItem] = [], isOverLimit: Bool = false) {
        (self.id, self.kind, self.label, self.value) = (id, kind, label, value)
        (self.page, self.source, self.items, self.isOverLimit) = (page, source, items, isOverLimit)
    }
    public init(_ content: InspectorModel.Content, page: PageSide?) {
        self.init(id: content.id, kind: .content(content.kind), label: content.label, value: content.value, page: page, source: content.source?.text,
                  items: content.items.map { InspectorContentItem($0, page: page) }, isOverLimit: content.isOverLimit)
    }

    public var isSet: Bool { kind == .content(.photoSet) }
}

/// One book-wide editor offered by the template (shown under Book settings).
public struct DocumentEditorChoice: Identifiable, Equatable, Sendable {
    public let id: String
    public let label: String
    public init(id: String, label: String) { (self.id, self.label) = (id, label) }
}

/// The print formats a template offers, and which one the book currently uses.
public struct FormatOptionList: Equatable, Sendable {
    public struct Option: Identifiable, Equatable, Sendable {
        public let id: String
        public let label: String
        public init(id: String, label: String) { (self.id, self.label) = (id, label) }
    }
    public let current: String
    public var missing: String?
    public let options: [Option]
    public init(current: String, missing: String? = nil, options: [Option]) {
        (self.current, self.missing, self.options) = (current, missing, options)
    }
    init(_ formats: InspectorModel.Formats) {
        self.init(current: formats.current, missing: formats.isMissing ? formats.current : nil, options: formats.options.entries.map { .init(id: $0.key, label: $0.value) })
    }
}

/// What the Inspector, the book's settings and the section of a selected photo show: settings as `InspectorModel` describes them, and what is beside them.
public struct InspectorForm: Equatable, Sendable {
    /// Settings with the values that their conditions read.
    public struct Settings: Equatable, Sendable {
        public var items: [InspectorModel.Item] = []
        public var values = Record()
        public init(items: [InspectorModel.Item] = [], values: Record = Record()) { (self.items, self.values) = (items, values) }
        init(_ section: InspectorModel.Section) { self.init(items: section.items, values: section.values) }
    }
    public struct SelectedPhoto: Equatable, Sendable {
        public struct Photo: Equatable, Sendable {
            public let id: String
            public let name: String
            public init(id: String, name: String) { (self.id, self.name) = (id, name) }
        }
        public struct Caption: Equatable, Sendable {
            public let text: String
            public let printed: Bool
            public init(text: String, printed: Bool) { (self.text, self.printed) = (text, printed) }
        }
        public var label = "", box = ""
        public var photo: Photo?
        public var caption: Caption?
        /// Those of the box, and those marked on it besides.
        public var own = Settings(), attached: [Settings] = []
        public init(label: String = "", box: String = "", photo: Photo? = nil, caption: Caption? = nil, own: Settings = Settings(), attached: [Settings] = []) {
            (self.label, self.box, self.photo, self.caption, self.own, self.attached) = (label, box, photo, caption, own, attached)
        }
    }
    /// A file of the book, for a setting that names one.
    public struct File: Equatable, Sendable {
        public let id: String, name: String, path: String
        public init(id: String, name: String, path: String) { (self.id, self.name, self.path) = (id, name, path) }
        public func isAccepted(_ extensions: [String]) -> Bool { extensions.contains { path.lowercased().hasSuffix($0) } }
    }

    public var spreadId = "", page: PageSide?, layout: String?
    public var title = "", readOnly = false
    /// The settings are those of the layout before: which of them the page edits is not known yet.
    public var isHeld = false
    /// Why the sheet has no settings, for the user.
    public var notice: String?
    public var axes: [InspectorModel.Family.Axis] = []
    public var sheet = Settings(), book = Settings()
    /// nil where files cannot be chosen: a setting that names one is then only shown.
    public var files: [File]?
    public var contents: [InspectorContentItem] = [], contentsTitle: String?
    public var formats: FormatOptionList?
    public var documentEditors: [DocumentEditorChoice] = []
    public var selectedPhoto: SelectedPhoto?

    public init() {}

    public static let empty = InspectorForm()

    /// `texts`: those marked on the page, which come before the boxes. `files`: see there.
    public init(_ model: InspectorModel, readOnly: Bool, texts: [InspectorContentItem] = [], files: [File]? = []) {
        let place = model.place
        (spreadId, page, layout) = (place.sheet.text, place.page, place.layout?.text)
        (title, contentsTitle, self.readOnly, self.files) = (place.settingsTitle, place.contentsTitle, readOnly, files)
        if place.problem == .unknownLayout { notice = "This \(place.isCover ? "cover" : place.page == nil ? "spread" : "page") uses a layout the template no longer has: \(place.layout?.text ?? "")." }
        axes = model.family?.axes ?? []
        if let own = model.section("layout") { sheet = Settings(own) }
        if let own = model.section("document") { book = Settings(own) }
        contents = texts + model.contents.map { InspectorContentItem($0, page: place.page) }
        formats = model.formats.map(FormatOptionList.init)
        documentEditors = model.documentEditors.map { DocumentEditorChoice(id: $0.id, label: $0.label) }
        selectedPhoto = model.selectedPhoto.map { photo in
            let own = "box:" + photo.box.text
            let others = model.sections.filter { [.box, .element, .marked].contains($0.kind) && $0.id != own }
            return SelectedPhoto(label: photo.label, box: photo.box.text, photo: photo.photo.map { .init(id: $0.id.text, name: $0.title) },
                                 caption: photo.photo?.caption.map { .init(text: $0, printed: photo.printsCaption) },
                                 own: model.section(own).map(Settings.init) ?? Settings(), attached: others.map(Settings.init))
        }
    }

    /// The settings of the whole book alone, which are about no sheet.
    public init(_ model: BookSettingsModel, readOnly: Bool, files: [File]? = []) {
        (self.readOnly, self.files) = (readOnly, files)
        if let own = model.settings { book = Settings(own) }
        formats = model.formats.map(FormatOptionList.init)
        documentEditors = model.documentEditors.map { DocumentEditorChoice(id: $0.id, label: $0.label) }
    }

    /// What the controls show, in the book with this revision.
    public func basis(_ revision: String?) -> ControlBasis { ControlBasis(revision: revision, spread: spreadId, page: page, layout: layout) }
    public func photoBasis(_ revision: String?) -> ControlBasis {
        ControlBasis(revision: revision, spread: spreadId, page: page, layout: layout, box: selectedPhoto?.box, photo: selectedPhoto?.photo?.id)
    }
    /// The setting with this path, wherever it is shown.
    public func field(_ path: String) -> InspectorModel.Field? {
        let photo = selectedPhoto.map { [$0.own] + $0.attached } ?? []
        return ([sheet, book] + photo).lazy.flatMap(\.items.fields).first { $0.target.editPath == path }
    }
}

public extension ParameterAddress {
    var scope: String { sheet == nil ? "document" : "spread" }
}

public extension Value {
    /// A value that names nothing by itself, for a list of what is on the sheet.
    var words: String {
        switch self {
        case .text(let text): return text.text
        case .number(let number): return number == number.rounded() && abs(number) < 1e15 ? String(Int(number)) : String(number)
        case .bool(let flag): return flag ? "true" : "false"
        case .list(let items): return items.count == 1 ? "1 item" : "\(items.count) items"
        case .null, .record: return ""
        }
    }
}
