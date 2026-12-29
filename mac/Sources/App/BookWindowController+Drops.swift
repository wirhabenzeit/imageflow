import AppKit
import ImageFlowBookCore
import ImageFlowEditing
import ImageFlowMacViews
import ImageFlowOpenBook
import ImageFlowPageChannel
import ImageFlowPhotosLibrary
import ImageFlowUI

/// A place on a sheet that a drop is on.
struct DropPlace {
    /// Its index in the canvas, for the outline.
    let sheet: Int
    let spread: String, half: PageSide
    /// None beside the boxes.
    let place: SheetPlace?

    /// The same for the book, which knows sheets by their IDs only.
    var destination: PlacementDestination {
        PlacementDestination(spread: spread, half: half, box: place.map { .init($0.id, $0.kind == "set" ? .set : $0.kind == "markdown" ? .text : .photo, page: $0.page.flatMap(PageSide.init)) })
    }
}

/// What is known while something is dragged over the canvas.
@MainActor
final class DropSession {
    /// The book as it was when the drag came in; what a drop does is worked out anew.
    private(set) var book: LiveBook?
    private var kept: [UUID: SheetPlaces?] = [:]

    init(_ editing: BookEditing) {
        Task { [weak self] in
            let book = try? await editing.queue.book().book
            self?.book = book
        }
    }
    func places(of item: SheetItem) -> SheetPlaces? {
        // The two pages are in each other's place.
        guard item.isReadable, !item.isExchanged else { return nil }
        if let known = kept[item.id] { return known }
        let read = SheetPlaces.kept(with: item.url)
        kept[item.id] = read
        return read
    }
}

/// What is dragged onto the canvas: tiles of the strip, files, or what a box of the live sheet has. Where the boxes are is known of every sheet (`SheetPlaces`), so
/// no page is asked, and a drop is one edit of the book, wherever it lands.
extension BookWindowController: CanvasDropTarget {
    var acceptedFileTypes: [String] { assets?.fileTypes ?? [] }

    func canvasDragged(_ drag: CanvasDrag, at point: NSPoint, _ info: NSDraggingInfo) -> (operation: NSDragOperation, count: Int) {
        guard acceptsEdits else { return refuseDrag() }
        let session = dropSession ?? DropSession(editing)
        dropSession = session
        // The sources of another book.
        if let other = (info.draggingSource as? NSView)?.window, other !== bookWindow { return refuseDrag() }
        switch drag {
        case .files(let files):
            // Beside the boxes, and on one that takes none of them, they are only imported.
            let place = dropPlace(point, for: files.kinds)
            let sources = place?.place.map { [DroppedSource("", isPhoto: $0.kind != "markdown")] } ?? []
            let takes = place.flatMap { session.book?.plan(placing: sources, in: $0.destination) } != nil
            outline(takes ? place : nil)
            return (files.operation(info.draggingSourceOperationMask, mode: DroppedFiles.mode(assets)), files.accepted)
        case .assets(let assets):
            let sources = placeable(assets)
            guard let place = dropPlace(point, for: kinds(sources)), let plan = session.book?.plan(dropping: sources, at: place.destination) else { return refuseDrag() }
            outline(place)
            return (.copy, plan.count)
        case .content(let content):
            guard let place = dropPlace(point, for: [content.isPhoto ? "photo" : "markdown"]), takes(content, at: place, session.book) else { return refuseDrag() }
            outline(place)
            return (.move, 1)
        }
    }

    func canvasDragLeft() {
        outline(nil)
        dropSession = nil
    }

    func canvasDropped(_ drag: CanvasDrag, at point: NSPoint) -> Bool {
        defer { canvasDragLeft() }
        guard acceptsEdits else { return false }
        let before = requested
        switch drag {
        case .files(let files):
            importDropped(files, mode: DroppedFiles.mode(assets), onto: dropPlace(point, for: files.kinds).flatMap { $0.place == nil ? nil : $0 })
        case .assets(let assets):
            let sources = placeable(assets)
            guard let place = dropPlace(point, for: kinds(sources)) else { return false }
            let expected = dropSession?.book?.destinationSnapshot(at: place.destination, sourceCount: sources.count)
            placeDropped(place, from: before) { [weak self] in try await $0.planPlacement(of: sources, at: place.destination, expecting: expected) { self?.title($0) ?? "" } }
        case .content(let content):
            guard let place = dropPlace(point, for: [content.isPhoto ? "photo" : "markdown"]), takes(content, at: place, nil) else { return false }
            let source = DroppedSource(ExactString(content.source), isPhoto: content.isPhoto)
            let expected = dropSession?.book?.destinationSnapshot(at: place.destination, sourceCount: 1)
            placeDropped(place, from: before) { [weak self] in
                try await $0.planMove(of: source, from: content.box, on: content.spread, page: content.page.flatMap(PageSide.init), to: place.destination, expecting: expected) { self?.title($0) ?? "" }
            }
        }
        return true
    }

    /// The asset menu's Place on Current Spread: into the empty boxes of the selected sheet, or of its selected page, and what is left over into a photo set with
    /// room (`LiveBook.plan(dropping:)`), as one edit. Worked out on the book as it is when the edit has its turn.
    func placeAssets(kind: AssetKind, ids: [String]) {
        guard acceptsEdits, let spread = selectedSpread, !ids.isEmpty else {
            QuietChecks.beep()
            return
        }
        revealSelection()
        let sources = ids.map { DroppedSource(ExactString($0), isPhoto: kind == .photo) }, destination = PlacementDestination(spread: spread, half: selectedPage ?? .left), editing = editing
        editing.begin { [weak self] in
            do {
                guard let planned = try await editing.planPlacement(of: sources, at: destination), await editing.commit(planned) else { return }
                self?.report(planned.label + ".")
            } catch PlacementProblem.noPlace { QuietChecks.beep() } catch let problem as PlacementProblem { self?.report(problem.localizedDescription) } catch { editing.refuse(error.localizedDescription) }
        }
    }

    /// One edit, planned and carried out as `ImageFlowOpenBook` does for every host. The window then goes to the sheet, unless the user went elsewhere meanwhile.
    private func placeDropped(_ place: DropPlace, from before: Int, _ plan: @escaping @MainActor (BookEditing) async throws -> PlannedPlacement?) {
        let editing = editing
        editing.begin { [weak self] in
            do {
                guard let planned = try await plan(editing), await editing.commit(planned) else { return }
                self?.report(planned.label + ".")
                self?.show(place, unlessLeft: before)
            } catch is PlacementProblem { editing.refuse("What you dropped was not placed: there is no room for it any more.") } catch { editing.refuse(error.localizedDescription) }
        }
    }
    private func show(_ place: DropPlace, unlessLeft before: Int) {
        guard requested == before, let sheet = sidebar.state?.ids.firstIndex(of: place.spread), sheet != before else { return }
        select(sheet)
    }

    /// Files from another app: imported and, if they were dropped on a box, placed there, in one step of Undo. They are copied off the main thread.
    func importDropped(_ dropped: DroppedFiles, mode: String, onto place: DropPlace? = nil) {
        guard acceptsEdits else { return QuietChecks.beep() }
        let paths = dropped.files.map(\.path), before = requested, promised = dropped.receive()
        // Read before anything else is dragged.
        let photos = paths.contains(where: PhotosDrop.isInLibrary) ? PhotosLibraries.shared.dragged() : []
        report(promised == nil ? "Importing files…" : "Receiving files…")
        changeSources { [weak self] editing in
            defer { if let promised { try? FileManager.default.removeItem(at: promised.folder) } }
            var paths = paths
            if let promised {
                paths = await promised.files.value.map(\.path)
                guard !paths.isEmpty else { throw BookEditing.SourceFailure(errorDescription: "The other app did not hand over the files.") }
            }
            // The original of a promised file is only here for a moment.
            let done = try await editing.importFiles(paths, mode: promised == nil ? mode : "copy", dragged: photos, onto: place?.destination)
            if done.isPlaced, let place { self?.show(place, unlessLeft: before) } else { self?.importedSources = done.sources }
            return done.words
        }
    }

    /// What was imported is selected in the strip, as in Electron.
    func showImported() {
        guard let first = importedSources.first, let assets else { return }
        let kind: AssetKind? = assets.photos.contains { $0.id == first } ? .photo : assets.texts.contains { $0.id == first } ? .text : assets.fileList.contains { $0.id == first } ? .file : nil
        guard let kind else { return }
        let ids = importedSources
        importedSources = []
        if assetStrip.model.activeTab != kind { assetStrip.model.setTab(kind) }
        assetStrip.select(ids: ids)
    }

    // MARK: Where

    /// The sheet under a point of the window, and what of it takes a source of one of these kinds.
    private func dropPlace(_ point: NSPoint, for kinds: Set<String>) -> DropPlace? {
        guard let (sheet, at) = sheetPlace(point), let ids = sidebar.state?.ids, ids.indices.contains(sheet), canvas.document.sheets.indices.contains(sheet) else { return nil }
        let id = ids[sheet], live = editorShowsSheet && active == sheet ? livePlaces[id] : nil
        let place = (live ?? dropSession?.places(of: canvas.document.sheets[sheet]))?.place(at: at, for: kinds)
        return DropPlace(sheet: sheet, spread: id, half: at.x < 0.5 ? .left : .right, place: place)
    }

    private func sheetPlace(_ point: NSPoint) -> (sheet: Int, place: CGPoint)? {
        let document = canvas.document, inside = document.convert(point, from: nil)
        guard let sheet = document.sheetFrames.firstIndex(where: { $0.contains(inside) }) else { return nil }
        let frame = document.sheetFrames[sheet]
        return (sheet, CGPoint(x: (inside.x - frame.minX) / frame.width, y: (inside.y - frame.minY) / frame.height))
    }

    /// Whether a box takes what is in another one. Without `book` only what needs none is looked at: the edit looks at the rest.
    private func takes(_ content: DraggedContent, at place: DropPlace, _ book: LiveBook?) -> Bool {
        guard let target = place.place else { return false }
        let isSameState = place.spread == content.spread && place.place?.page == content.page
        if isSameState { return target.id != content.box }
        return book?.plan(dropping: [DroppedSource(ExactString(content.source), isPhoto: content.isPhoto)], at: place.destination) != nil || book == nil
    }

    private func placeable(_ assets: [DraggedAsset]) -> [DroppedSource] {
        // As the strip shows them: a drag need not keep the order.
        let shown = assetStrip.displayedIDs, order = { (asset: DraggedAsset) in shown.firstIndex(of: asset.id) ?? .max }
        return assets.filter { $0.kind != .file }.sorted { order($0) < order($1) }.map { DroppedSource(ExactString($0.id), isPhoto: $0.kind == .photo) }
    }
    /// The first one goes into the box under the pointer.
    private func kinds(_ sources: [DroppedSource]) -> Set<String> { Set(sources.prefix(1).map { $0.isPhoto ? "photo" : "markdown" }) }

    private func title(_ source: DroppedSource) -> String { title(DraggedAsset(kind: source.isPhoto ? .photo : .text, id: source.id.text)) }
    private func title(_ asset: DraggedAsset) -> String {
        switch asset.kind {
        case .photo: assets?.photos.first { $0.id == asset.id }?.title ?? "Photo"
        case .text: assets?.texts.first { $0.id == asset.id }.map { $0.title.isEmpty ? $0.fileName : $0.title } ?? "Text"
        case .file: "File"
        }
    }

    private func outline(_ place: DropPlace?) {
        let next = place.map { SheetDocumentView.DropHighlight(sheet: $0.sheet, box: $0.place?.rect) }
        if canvas.document.drop != next { canvas.document.drop = next }
    }
    private func refuseDrag() -> (NSDragOperation, Int) {
        outline(nil)
        return ([], 0)
    }
}
