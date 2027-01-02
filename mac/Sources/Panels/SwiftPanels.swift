import Foundation
import ImageFlowAppSupport
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowConcurrency
import ImageFlowEditing
import ImageFlowOpenBook
import ImageFlowPageChannel
import ImageFlowPictures
import ImageFlowUI

/// The panels of a book that the app edits itself, from the book and the declarations of its template: they show an edit as soon as the book has it. What a
/// template calls its sheets comes from the page a moment later. The pictures of the sheets and of the layout picker's tiles are drawn by hidden
/// pages, whose addresses `LocalDrawings` has. The asset strip reads the book itself (`StripAssets`).
///
/// `PanelReader` asks for what a panel shows, and when. An answer is nil when the book has no such sheet.
@MainActor
public final class SwiftPanels {
    /// The newest there is.
    public var drawing: ShownDrawing? { drawings.drawing }
    var onNews: ((PanelNews) -> Void)?

    private let queue: EditQueue
    private let pictures: DocumentPictures?
    private let declarations: TemplatePages
    private let sites: BookSites
    private let drawings: LocalDrawings
    /// Tells the tiles of this open book from those of another: what the sites give may be another thing by then.
    private let id = UUID().uuidString

    private var names = SheetNames()
    private var marks = PageMarkMemory()
    /// The settings of the sheet as they were shown last.
    private var last: (place: PageMarkMemory.Place, layout: String?, settings: InspectorForm.Settings)?
    /// Since when they stand in for those of another layout, which the page has not drawn yet.
    private var held: (layout: String, since: ContinuousClock.Instant)?
    /// A page that is not on show, or has no such layout, never says what is marked there.
    private static let patience = Duration.seconds(3)

    /// The book is open for reading only.
    public var isReadOnly = false

    public init(_ queue: EditQueue, _ pictures: DocumentPictures?, _ declarations: TemplatePages, _ sites: BookSites, _ drawings: LocalDrawings, _ status: BookStatus) {
        (self.queue, self.pictures, self.declarations, self.sites, self.drawings) = (queue, pictures, declarations, sites, drawings)
        var observer = DrawingObserver()
        observer.onTiles = { [weak self] in self?.onNews?(.tiles) }
        observation = drawings.observe(observer)
        naming = Follower(of: { status.sheetNames }) { [weak self] in if let names = $0 { self?.take(names) } }
    }

    private var observation: ObservationToken?, naming: Follower?
    func end() {
        observation?.cancel()
        naming?.end()
        onNews = nil
    }

    private var template: String { declarations.bundle?.lastPathComponent ?? "" }

    public func templateChanged() { onNews?(.template) }
    /// What the live page has marked, now that it shows a sheet as it is.
    public func take(_ marks: PageMarks) { if self.marks.take(marks, template: template) { onNews?(.marks) } }
    /// What the live page calls the sheets of a book. It may be behind the book on show, or ahead of it.
    private func take(_ names: PageNames) { if self.names.take(names.names, revision: names.revision) { onNews?(.names) } }

    // MARK: The sheets

    /// Throws while nothing is known of what the template declares.
    public func sheets() async throws -> ShownSheets {
        var (list, facts, number, revision) = try await queue.sheets()
        let rows = list.rows.map { SheetNames.Row(id: $0.id.text, layout: $0.layout, label: $0.name) }
        list.name(names.names(of: rows, revision: revision.id))
        return ShownSheets(number: number, revision: revision, state: list, info: BookInfo(facts),
                           pages: PageSteps(halves: list.rows.map(\.halves)), split: Set(list.rows.filter(\.isSplit).map(\.id.text)))
    }

    // MARK: The layout picker

    /// `page`: which one is meant, of a sheet whose pages have a layout each; nil: the left one.
    public func layouts(of sheet: String, page: PageSide?) async throws -> PanelAnswer<LayoutsState>? {
        let (book, snapshot) = try await queue.book()
        let details = await pictures?.details() ?? [:], linked = await pictures?.linked() ?? [:], template = template
        // What the sites give is loaded again with every loading of the book.
        guard let (picker, key) = await Self.layouts(of: ExactString(sheet), page, book, snapshot, details, linked, template, network: sites.isAllowed ? sites.allowed + ["\(id) \(drawings.loads)"] : []) else { return nil }
        let page = picker.page
        return PanelAnswer(state: LayoutsState(spreadId: sheet, page: page, current: picker.current, previewKey: key + (page.map { ":" + $0.rawValue } ?? ""),
                                               batchRenderURL: drawings.tiles(of: sheet, page: page?.rawValue, in: snapshot.revision) ?? "", choices: picker.choices.map { choice in
            LayoutChoice(id: choice.id, label: choice.label, allowed: choice.isAllowed, span: choice.span, consequence: choice.consequence, aspectRatio: choice.aspectRatio)
        }), revision: snapshot.revision)
    }
    /// Off the main thread: the key is made of the whole index of the book.
    nonisolated private static func layouts(of sheet: ExactString, _ page: PageSide?, _ book: LiveBook, _ snapshot: BookSnapshot, _ details: [String: PictureDetails], _ linked: [String: LinkedDocument],
                                            _ template: String, network: [String]) async -> (LayoutPicker, key: String)? {
        guard let picker = book.layoutPicker(for: sheet, page: book.sheet(sheet)?.isSplit == true ? page : nil) else { return nil }
        let sources = book.sources()
        var known = LayoutTileSources(folder: snapshot.folder.lastPathComponent, drawing: snapshot.revision.id, templateHash: template.isEmpty ? nil : template, network: network)
        for (id, picture) in details {
            var size: (width: Double, height: Double)?
            if let width = picture.width, let height = picture.height { size = (Double(width), Double(height)) }
            known.photos[ExactString(id)] = .init(isReadable: picture.isDrawn, size: size, revision: picture.revision, state: picture.state.rawValue)
        }
        for text in sources.texts {
            guard let contents = text.path.map({ snapshot.documents[$0] }) ?? linked["markdown:" + text.id]?.contents else { continue }
            known.texts[ExactString(text.id)] = String(decoding: contents, as: UTF8.self)
        }
        for file in sources.files {
            let stamp = file.path.flatMap { snapshot.resources[$0] }.map { "\($0.inode) \($0.size) \($0.modified)" }
            known.files[ExactString(file.id)] = file.isLinked ? linked["file:" + file.id]?.digest : stamp
        }
        return book.layoutTileKey(for: sheet, sources: known).map { (picker, $0) }
    }

    /// What a layout is called and whether it is for a `page` or a `spread`: the picker has one tile for a whole family. nil if the template has no such layout.
    public func layout(_ id: String) async -> (label: String, span: Span)? {
        guard let layout = try? await queue.book().0.layout(id) else { return nil }
        return (layout.label, layout.span)
    }

    // MARK: The Inspector

    public func inspector(of sheet: String, page: PageSide?, photo: PhotoPlace?) async throws -> PanelAnswer<InspectorForm>? {
        let (book, snapshot) = try await queue.book()
        let details = await pictures?.details() ?? [:]
        guard var form = await Self.inspector(of: ExactString(sheet), page, photo, book, snapshot, details, marks, template) else { return nil }
        if isReadOnly { form.readOnly = true }
        hold(&form)
        return PanelAnswer(state: form, revision: snapshot.revision)
    }
    /// The photo in a box, with its caption, and the layout that the box is of; nil if there is no such box.
    public func photo(in place: BoxPlace) async throws -> (form: InspectorForm.SelectedPhoto, layout: String)? {
        let (book, snapshot) = try await queue.book(), details = await pictures?.details() ?? [:]
        let form = await Self.inspector(of: place.sheet, place.page, PhotoPlace(page: place.page, box: place.box.text, attached: []), book, snapshot, details, marks, template)
        guard let form, let photo = form.selectedPhoto, let layout = form.layout else { return nil }
        return (photo, layout)
    }
    /// A layout that the page has not drawn yet may have settings that are edited there. Until that is known, a sheet that got such a layout keeps the settings it had, which
    /// nobody can change meanwhile, rather than showing some for a moment only.
    private func hold(_ form: inout InspectorForm) {
        let place = PageMarkMemory.Place(sheet: form.spreadId, page: form.page)
        if let layout = form.layout, form.notice == nil, let last, last.place == place, last.layout != nil, last.layout != layout, marks.marks(of: layout, template: template) == nil {
            let isNew = held?.layout != layout
            if isNew { held = (layout, .now) }
            if let held, .now - held.since < Self.patience {
                (form.sheet, form.isHeld) = (last.settings, true)
                if isNew {
                    Task { [weak self] in
                        try? await Task.sleep(for: Self.patience)
                        if let self, self.held?.layout == layout { self.onNews?(.marks) }
                    }
                }
                return
            }
        }
        held = nil
        last = (place, form.layout, form.sheet)
    }
    nonisolated private static func inspector(of sheet: ExactString, _ selected: PageSide?, _ photo: PhotoPlace?, _ book: LiveBook, _ snapshot: BookSnapshot, _ details: [String: PictureDetails],
                                              _ marks: PageMarkMemory, _ template: String) async -> InspectorForm? {
        guard let state = book.sheet(sheet) else { return nil }
        // A sheet shown as pages has settings for each; those of the photo, else of the page that is selected, as in the layout picker.
        let page = state.isSplit && sheet != coverID ? photo?.page ?? selected ?? .left : nil
        let facts = { (id: ExactString) in details[id.text].map { InspectorModel.PhotoFacts(title: $0.title, caption: $0.caption, isPending: $0.state == .pending) } }
        let layout = book.layout(of: sheet, page: page), known = layout.flatMap { marks.marks(of: $0.id, template: template) }
        let onPage = known.flatMap { layout?.layout.settings(markedBy: $0) } ?? []
        let owner = photo.map { ParameterAddress.Owner.box(ExactString($0.box)) } ?? .layout
        let model = book.inspector(of: InspectorSelection(sheet: sheet, page: page, owner: owner, edits: .all(and: photo?.attached ?? [])), onPage: onPage, photos: facts)

        let marked = layout.map { marks.texts(on: .init(sheet: sheet.text, page: page), layout: $0.id) } ?? []
        var texts: [InspectorContentItem] = []
        if !marked.isEmpty {
            let fields = book.inspector(of: InspectorSelection(sheet: sheet, page: page, edits: .only(marked.flatMap(\.edits)))).sections.filter { [.marked, .box, .element].contains($0.kind) }.flatMap(\.items.fields)
            texts = marked.compactMap { InspectorContentItem($0, fields: fields, page: page) }
        }
        return InspectorForm(model, readOnly: snapshot.bookID == nil, texts: texts, files: files(for: model.sections, of: book))
    }
    /// Only a setting that names a file asks for them.
    nonisolated private static func files(for sections: [InspectorModel.Section], of book: LiveBook) -> [InspectorForm.File] {
        guard sections.contains(where: { $0.items.fields.contains(where: \.parameter.namesFile) }) else { return [] }
        return book.sources().files.map { InspectorForm.File(id: $0.id, name: $0.fileName, path: $0.path ?? $0.fileName) }
    }

    /// What layout changes have set aside on a sheet.
    public func kept(of sheet: String) async throws -> PanelAnswer<KeptContent>? { try await queue.keptContent(of: sheet).map { PanelAnswer(state: $0.content, revision: $0.revision) } }

    // MARK: The settings of the book

    /// The settings of the whole book, for which it needs no sheet.
    public func bookSettings() async throws -> PanelAnswer<InspectorForm> {
        let (book, snapshot) = try await queue.book()
        return PanelAnswer(state: await Self.bookSettings(book, readOnly: isReadOnly || snapshot.bookID == nil), revision: snapshot.revision)
    }
    @concurrent nonisolated private static func bookSettings(_ book: LiveBook, readOnly: Bool) async -> InspectorForm {
        let model = book.bookSettings()
        return InspectorForm(model, readOnly: readOnly, files: files(for: model.sections, of: book))
    }
}

private extension Parameter {
    /// Whether it, or a field of its items, is a file of the book.
    var namesFile: Bool {
        switch kind {
        case .file: return true
        case .list(let fields, _, _): return fields.entries.contains { $0.value.namesFile }
        default: return false
        }
    }
}
