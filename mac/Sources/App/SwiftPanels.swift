import Foundation
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowEditing
import ImageFlowPictures

/// The panels of a book that the app edits itself, from the book and the declarations of its template: they show an edit as soon as the book has it. Only the pictures
/// of the sheets and of the layout picker's tiles come from the document service still, which `ServiceFollower` has the addresses of, and the names that a template gives its sheets.
@MainActor
final class SwiftPanels: BookPanels {
    var onDrawing: ((ShownDrawing) -> Void)?
    var drawing: ShownDrawing? { follower.drawing }
    var onNews: ((PanelNews) -> Void)?

    private let queue: EditQueue
    private let pictures: DocumentPictures?
    private let declarations: TemplatePages
    private let follower: ServiceFollower
    /// Tells the tiles of this open book from those of another: which sites its template may reach is asked for each.
    private let id = UUID().uuidString

    private var names = SheetNames()
    private var marks = PageMarkMemory()
    /// The settings of the sheet as they were shown last.
    private var last: (place: PageMarkMemory.Place, layout: String?, settings: InspectorForm.Settings)?
    /// Since when they stand in for those of another layout, which the page has not drawn yet.
    private var held: (layout: String, since: ContinuousClock.Instant)?
    /// A page that is not on show, or has no such layout, never says what is marked there.
    private static let patience = Duration.seconds(3)

    init(_ queue: EditQueue, _ pictures: DocumentPictures?, _ declarations: TemplatePages, _ follower: ServiceFollower) {
        (self.queue, self.pictures, self.declarations, self.follower) = (queue, pictures, declarations, follower)
        follower.onTiles = { [weak self] in self?.onNews?(.tiles) }
        follower.onDrawing = { [weak self] drawing in
            guard let self else { return }
            let isOther = names.take(drawing.names, number: drawing.number)
            onDrawing?(drawing)
            if isOther { onNews?(.names) }
        }
    }

    private var template: String { declarations.bundle?.lastPathComponent ?? "" }

    func templateChanged() { onNews?(.template) }
    /// What the live page has marked, now that it shows a sheet as it is.
    func take(_ marks: PageMarks) { if self.marks.take(marks, template: template) { onNews?(.marks) } }

    // MARK: The sheets

    func sheets() async throws -> ShownSheets {
        let (list, facts, number, revision) = try await queue.sheets()
        // The first drawing is there before anyone is told of one.
        if let drawing { _ = names.take(drawing.names, number: drawing.number) }
        let rows = list.rows.map { SheetNames.Row(id: $0.id.text, layout: $0.layout, label: $0.name) }
        return ShownSheets(number: number, revision: revision, state: SidebarState(list, names: names.names(of: rows, number: number)), info: BookInfo(facts))
    }

    // MARK: The layout picker

    func layouts(of sheet: String) async throws -> PanelAnswer<LayoutsState>? {
        let (book, snapshot) = try await queue.book()
        let details = await pictures?.details() ?? [:], linked = await pictures?.linked() ?? [:], template = template
        // The service has read again what the sites give when it says so.
        guard let (picker, key) = await Self.layouts(of: ExactString(sheet), book, snapshot, details, linked, template, network: "\(id) \(follower.loads)") else { return nil }
        let page = picker.page?.rawValue
        return PanelAnswer(state: LayoutsState(spreadId: sheet, page: page, current: picker.current, previewKey: key + (page.map { ":" + $0 } ?? ""),
                                               batchRenderURL: follower.tiles(of: sheet, page: page, in: snapshot.revision) ?? "", choices: picker.choices.map { choice in
            LayoutChoice(id: choice.id, label: choice.label, allowed: choice.isAllowed, span: choice.span.rawValue, consequence: choice.consequence, aspectRatio: choice.aspectRatio)
        }), revision: snapshot.revision)
    }
    /// Off the main thread: the key is made of the whole index of the book.
    nonisolated private static func layouts(of sheet: ExactString, _ book: LiveBook, _ snapshot: BookSnapshot, _ details: [String: PictureDetails], _ linked: [String: LinkedDocument],
                                            _ template: String, network: String) async -> (LayoutPicker, key: String)? {
        guard let picker = book.layoutPicker(for: sheet) else { return nil }
        let sources = book.sources(), sites = book.declaredSites
        var known = LayoutTileSources(folder: snapshot.folder.lastPathComponent, drawing: snapshot.revision.id, templateHash: template.isEmpty ? nil : template, network: sites.isEmpty ? [] : sites + [network])
        for (id, picture) in details {
            var size: (width: Double, height: Double)?
            if let width = picture.width, let height = picture.height { size = (Double(width), Double(height)) }
            known.photos[ExactString(id)] = .init(isReadable: picture.isDrawn, size: size, revision: picture.revision, state: picture.state.rawValue)
        }
        for text in sources.texts {
            guard let contents = text.isLinked ? linked["markdown:" + text.id]?.contents : snapshot.documents[text.path] else { continue }
            known.texts[ExactString(text.id)] = String(decoding: contents, as: UTF8.self)
        }
        for file in sources.files {
            let stamp = snapshot.resources[file.path].map { "\($0.inode) \($0.size) \($0.modified)" }
            known.files[ExactString(file.id)] = file.isLinked ? linked["file:" + file.id]?.digest : stamp
        }
        return book.layoutTileKey(for: sheet, sources: known).map { (picker, $0) }
    }

    func layout(_ id: String) async -> (label: String, span: String)? {
        guard let layout = try? await queue.book().0.layout(id) else { return nil }
        return (layout.label, layout.span.rawValue)
    }

    // MARK: The Inspector

    func inspector(of sheet: String, photo: PhotoPlace?) async throws -> PanelAnswer<InspectorForm>? {
        let (book, snapshot) = try await queue.book()
        let details = await pictures?.details() ?? [:]
        guard var form = await Self.inspector(of: ExactString(sheet), photo, book, snapshot, details, marks, template) else { return nil }
        hold(&form)
        return PanelAnswer(state: form, revision: snapshot.revision)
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
    nonisolated private static func inspector(of sheet: ExactString, _ photo: PhotoPlace?, _ book: LiveBook, _ snapshot: BookSnapshot, _ details: [String: PictureDetails],
                                              _ marks: PageMarkMemory, _ template: String) async -> InspectorForm? {
        guard let state = book.sheet(sheet) else { return nil }
        // A sheet shown as pages has settings for each; without a photo that says which, those of the left one, as in the layout picker.
        let page = state.isSplit && sheet != coverID ? photo?.page.flatMap(PageSide.init) ?? .left : nil
        let facts = { (id: ExactString) in details[id.text].map { InspectorModel.PhotoFacts(title: $0.title, caption: $0.caption, isPending: $0.state == .pending) } }
        let layout = book.layout(of: sheet, page: page), known = layout.flatMap { marks.marks(of: $0.id, template: template) }
        let onPage = known.flatMap { layout?.layout.settings(markedBy: $0) } ?? []
        let owner = photo.map { ParameterAddress.Owner.box(ExactString($0.box)) } ?? .layout
        let model = book.inspector(of: InspectorSelection(sheet: sheet, page: page, owner: owner, edits: .all(and: photo?.attached ?? [])), onPage: onPage, photos: facts)

        let marked = layout.map { marks.texts(on: .init(sheet: sheet.text, page: page?.rawValue), layout: $0.id) } ?? []
        var texts: [SpreadContentItem] = []
        if !marked.isEmpty {
            let fields = book.inspector(of: InspectorSelection(sheet: sheet, page: page, edits: .only(marked.flatMap(\.edits)))).sections.filter { [.marked, .box, .element].contains($0.kind) }.flatMap(\.items.fields)
            texts = marked.compactMap { SpreadContentItem($0, fields: fields, page: page?.rawValue) }
        }
        // Only a setting that names a file asks for them.
        let files = model.sections.contains { $0.items.fields.contains(where: \.parameter.namesFile) } ? book.sources().files.map { InspectorForm.File(id: $0.id, name: $0.fileName, path: $0.path) } : []
        return InspectorForm(model, readOnly: snapshot.bookID == nil, texts: texts, files: files)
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
