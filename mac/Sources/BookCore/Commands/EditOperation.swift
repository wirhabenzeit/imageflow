/// One operation of `apply_book_changes`, or one that only the app itself asks for (`addSources`, `relocateSources`, `moveSpreads`, `dragContent`, `setImportMode`,
/// `setTextDialect`). The app makes them as they are here, and the rules carry them out as they are (`EditOperation.command`). A page and an agent send records, which are read where they
/// arrive (`EditOperation+Record.swift`).
///
/// A sheet is a spread, by its id or by the name that an earlier operation of the batch gave it (`$name`), or the cover (`coverID`), which has no pages.
public enum EditOperation: Equatable, Sendable {
    // MARK: The book
    case setTitle(ExactString)
    /// Chooses one of the template's print formats for the book.
    case selectFormat(ExactString)
    /// Whether files that are imported from now on stay where they are or are copied into the book.
    case setImportMode(ImportMode)

    // MARK: Parameters
    /// Sets a parameter of the document, a spread, a page, the cover, or a box or element of one.
    case setParameter(ParameterAddress, to: Value)
    /// Has the template's default count again for a parameter.
    case resetParameter(ParameterAddress)
    case insertListItem(Record, in: ParameterAddress, at: ListPlace = .last)
    case updateListItem(ExactString, in: ParameterAddress, values: Record)
    case removeListItem(ExactString, from: ParameterAddress)
    /// Puts an item behind another one; nil puts it first.
    case moveListItem(ExactString, in: ParameterAddress, after: ExactString?)

    // MARK: Spreads
    case insertSpread(ExactString, NewContent = NewContent(), at: NewSpreadPlace = NewSpreadPlace())
    /// A sheet shown as two pages, of which one that is nil stays blank.
    case insertPagePair(left: NewPage?, right: NewPage?, at: NewSpreadPlace = NewSpreadPlace())
    /// Adds a copy of a spread, behind it if no place is given.
    case duplicateSpread(ExactString, at: NewSpreadPlace = NewSpreadPlace())
    /// Puts a spread behind another one; nil puts it first.
    case moveSpread(ExactString, after: ExactString?)
    case moveSpreads([ExactString], to: SpreadDirection)
    case removeSpread(ExactString)
    /// Exchanges the two pages of a spread.
    case swapPages(ExactString)
    /// Leaves one page of a spread blank. What it held stays in the spread.
    case clearPage(ExactString, PageSide)
    /// Gives a sheet, or one of its pages, another layout.
    case switchLayout(ExactString, page: PageSide? = nil, to: ExactString)

    // MARK: Boxes
    /// Puts a photo or text into a box, or a photo in the place of an item of a photo set. The crops of the one before go, the settings of the box stay.
    case assignSource(BoxSource, to: BoxPlace)
    /// Takes the photo or text out of a box, an item out of its photo set, or all items out of a set.
    case clearBox(BoxPlace)
    case swapContent(BoxPlace, BoxPlace)
    /// Moves what a box holds to another one, which gives what it had in return, or to the end of a photo set.
    case dragContent(BoxPlace, to: DropPlace)
    /// What is nil of `rotation` (in degrees) and `mirror` stays as it is.
    case setCrop(BoxPlace, Crop, rotation: Int? = nil, mirror: Bool? = nil)
    case turnPhoto(BoxPlace, PhotoTurn)
    /// Puts photos into a set before one of its items; nil puts them at the end.
    case addSetItems([ExactString], to: BoxPlace, before: ExactString? = nil)
    case removeSetItem(ExactString, from: BoxPlace)
    case moveSetItem(ExactString, in: BoxPlace, before: ExactString?)
    /// Puts content that a layout change set aside into a box of its sheet, of which the page is that of `to`. `swapping`: what the box holds is set aside instead;
    /// otherwise the box has to be empty.
    case placeKept(KeptPlace, to: BoxPlace, swapping: Bool)
    /// Takes content that a layout change set aside out of its sheet; the photo or text stays in the book.
    case discardKept(KeptPlace, of: ExactString)

    // MARK: Sources
    /// Puts what an import found on the book's lists: photos of a library, each with its id of `ids` if there are any, then files that are copied into the book or approved
    /// already. A photo that the book has stays as it is.
    case addSources([LibraryPhoto], ids: [ExactString] = [], files: [ImportedFile] = [], passedOver: PassedOver = PassedOver())
    /// Shows another photo wherever this one is shown.
    case replaceSource(ExactString, with: ExactString)
    /// Takes sources of one kind off the book's lists, and out of every place they are in. The files stay, for Undo.
    case removeSources(SourceListKind, [ExactString])
    /// Says where the originals of sources are now. `areCopies`: they are copies in the book's folder, and new files are copied into the book from then on, too. Undo leaves
    /// that as it is, so it is a batch by itself.
    case relocateSources([RelocatedSource], areCopies: Bool = false)
    /// Sets what the book says of a photo.
    case setPhotoMetadata(ExactString, [PhotoText])
    /// What a text is written in: "obsidian", another name that a later version knows, or nil for Markdown.
    case setTextDialect(ExactString, ExactString?)

    /// What a sender wrote that is none of these: an unknown name, or a field that is missing, unknown or of another type. The rules refuse it, and say why in the
    /// words that agents know.
    case unread(Record)
}

// MARK: What they name

/// A box of a sheet, or a photo set or an item of one.
public struct BoxPlace: Equatable, Sendable {
    public let sheet: ExactString, page: PageSide?, box: ExactString
    public init(_ box: ExactString, of sheet: ExactString, page: PageSide? = nil) { (self.sheet, self.page, self.box) = (sheet, page, box) }
}
public enum BoxSource: Equatable, Sendable { case photo(ExactString), text(ExactString) }
/// Where something dragged is dropped: `target` is a box, or the whole of a photo set.
public struct DropPlace: Equatable, Sendable {
    public let target: BoxPlace, isSet: Bool
    public init(_ target: BoxPlace, isSet: Bool = false) { (self.target, self.isSet) = (target, isSet) }
}
/// The part of a photo that a box shows: its centre from 0 to 1, and how far it is zoomed in from filling the box.
public struct Crop: Equatable, Sendable {
    public let centerX: Double, centerY: Double, zoom: Double
    public init(centerX: Double, centerY: Double, zoom: Double) { (self.centerX, self.centerY, self.zoom) = (centerX, centerY, zoom) }
}
public enum PhotoTurn: String, CaseIterable, Sendable { case left, right, flipHorizontal = "flip-horizontal", flipVertical = "flip-vertical" }

/// Where a new item of a list goes.
public enum ListPlace: Equatable, Sendable { case first, last, after(ExactString) }
/// Where a new spread goes, and what the later operations of the batch call it.
public struct NewSpreadPlace: Equatable, Sendable {
    public enum Place: Equatable, Sendable { case first, after(ExactString) }
    public let name: ExactString?
    /// nil for the operation's own place: the end of the book, or behind the spread that is copied.
    public let place: Place?
    public init(_ place: Place? = nil, name: ExactString? = nil) { (self.name, self.place) = (name, place) }
}
/// What a new spread or page starts with, by the ids of its layout and as the book saves it. The layout says what may be in there.
public struct NewContent: Equatable, Sendable {
    public let parameters: Record, boxes: Record, elements: Record
    public init(parameters: Record = Record(), boxes: Record = Record(), elements: Record = Record()) { (self.parameters, self.boxes, self.elements) = (parameters, boxes, elements) }
}
public struct NewPage: Equatable, Sendable {
    /// nil for a blank page.
    public let layout: ExactString?, content: NewContent
    public init(_ layout: ExactString?, _ content: NewContent = NewContent()) { (self.layout, self.content) = (layout, content) }
}

/// Content that a layout change set aside.
public struct KeptPlace: Equatable, Sendable {
    /// The page whose state holds it; nil for that of the whole sheet.
    public let page: PageSide?
    public let box: ExactString, source: ExactString
    /// Its place among the content that other content replaced; nil for the rest.
    public let displaced: Int?
    public init(page: PageSide?, box: ExactString, source: ExactString, displaced: Int? = nil) { (self.page, self.box, self.source, self.displaced) = (page, box, source, displaced) }
    public init(_ item: KeptContent.Item) { self.init(page: PageSide(rawValue: item.location.text), box: item.box, source: item.source, displaced: item.displaced) }
}

/// Which of the book's lists a source is on.
public enum SourceListKind: String, CaseIterable, Sendable { case photo, text, file }

/// A file for the book's lists.
public struct ImportedFile: Equatable, Sendable {
    public let kind: SourceListKind, id: String
    /// In the book's folder, or of one that `isLinked` where it is.
    public let path: String, isLinked: Bool
    /// Of a photo.
    public let title: String?
    /// Of a text, what it is written in besides Markdown.
    public let dialect: String?
    public init(_ kind: SourceListKind, id: String, path: String, isLinked: Bool, title: String? = nil, dialect: String? = nil) {
        (self.kind, self.id, self.path, self.isLinked, self.title, self.dialect) = (kind, id, path, isLinked, title, dialect)
    }
}
/// A photo that is no file, by what names it in its library.
public enum LibraryPhoto: Equatable, Sendable {
    /// `cloud` names it on every Mac of the library, `local` on this one.
    case photos(cloud: String, local: String?, name: String?)
    case lightroom(catalog: String, uuid: String, name: String?)
}
/// How many files an import did not add, for its words: those the book had, those it cannot take, and those it cannot read.
public struct PassedOver: Equatable, Sendable {
    public let existing: Int, skipped: Int, failed: Int
    public init(existing: Int = 0, skipped: Int = 0, failed: Int = 0) { (self.existing, self.skipped, self.failed) = (existing, skipped, failed) }
}
/// A source, and where its original is now: an absolute path, or one in the book's folder.
public struct RelocatedSource: Equatable, Sendable {
    public let kind: SourceListKind, id: ExactString, path: ExactString
    /// What its library said of a photo, which the book keeps where it has nothing of its own.
    public let provided: [PhotoText]
    public init(_ kind: SourceListKind, id: String, path: String, provided: [String: String] = [:]) {
        self.init(kind, id: ExactString(id), path: ExactString(path), provided: provided.sorted { $0.key < $1.key }.compactMap { key, text in PhotoText.Field(rawValue: key).map { PhotoText($0, ExactString(text)) } })
    }
    init(_ kind: SourceListKind, id: ExactString, path: ExactString, provided: [PhotoText]) { (self.kind, self.id, self.path, self.provided) = (kind, id, path, provided) }
}
/// One of the texts that the book, a library or a file has for a photo.
public struct PhotoText: Equatable, Sendable {
    public enum Field: String, CaseIterable, Sendable { case title, caption, credit, altText }
    public let field: Field
    /// nil has its library's count again.
    public let text: ExactString?
    public init(_ field: Field, _ text: ExactString?) { (self.field, self.text) = (field, text) }
}

// MARK: Ways to say them

extension EditOperation {
    public static func placePhoto(_ photo: String, in box: String, of sheet: String, page: PageSide?) -> EditOperation {
        .assignSource(.photo(ExactString(photo)), to: BoxPlace(ExactString(box), of: ExactString(sheet), page: page))
    }
    /// Carries out what `LiveBook.plan(dropping:on:page:box:)` says.
    public static func place(_ plan: DropPlan, on sheet: ExactString, page: PageSide?) -> [EditOperation] {
        plan.boxes.map { .assignSource($0.source.isPhoto ? .photo($0.source.id) : .text($0.source.id), to: BoxPlace($0.box, of: sheet, page: page)) } + (plan.set.map { set in
            // One operation takes 100.
            stride(from: 0, to: plan.photos.count, by: 100).map { .addSetItems(Array(plan.photos[$0..<min($0 + 100, plan.photos.count)]), to: BoxPlace(set, of: sheet, page: page)) }
        } ?? [])
    }

    /// Whether it is about this sheet, or about something in it.
    public func isAbout(_ sheet: String) -> Bool {
        let sheet = ExactString(sheet)
        return switch self {
        case .setParameter(let at, _), .resetParameter(let at), .insertListItem(_, let at, _), .updateListItem(_, let at, _), .removeListItem(_, let at), .moveListItem(_, let at, _): at.sheet == sheet
        case .duplicateSpread(let spread, _), .moveSpread(let spread, _), .removeSpread(let spread), .swapPages(let spread), .clearPage(let spread, _), .switchLayout(let spread, _, _): spread == sheet
        case .moveSpreads(let spreads, _): spreads.contains(sheet)
        case .assignSource(_, let at), .clearBox(let at), .setCrop(let at, _, _, _), .turnPhoto(let at, _), .addSetItems(_, let at, _), .removeSetItem(_, let at), .moveSetItem(_, let at, _),
             .placeKept(_, let at, _): at.sheet == sheet
        case .swapContent(let one, let other): one.sheet == sheet || other.sheet == sheet
        case .dragContent(let from, let to): from.sheet == sheet || to.target.sheet == sheet
        case .discardKept(_, let of): of == sheet
        case .setTitle, .selectFormat, .setImportMode, .insertSpread, .insertPagePair, .addSources, .replaceSource, .removeSources, .relocateSources, .setPhotoMetadata, .setTextDialect, .unread: false
        }
    }
}
