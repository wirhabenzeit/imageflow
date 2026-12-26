import AppKit
import ImageFlowBookCore
import ImageFlowEditing
import ImageFlowUI

/// A place on a sheet that a drop is on.
struct DropPlace {
    /// Its index in the canvas, for the outline.
    let sheet: Int
    let spread: String, half: PageSide
    /// None beside the boxes.
    let place: SheetPlace?

    /// The page that the drop is about, of a sheet that is shown as two pages.
    func page(in book: LiveBook) -> PageSide? { book.sheet(ExactString(spread))?.isSplit == true ? place?.page.flatMap(PageSide.init) ?? half : nil }
}

extension LiveBook {
    /// What a drop puts where; nil if it would put nothing. Beside the boxes the sources fill those that are empty.
    func plan(dropping sources: [DroppedSource], at place: DropPlace) -> DropPlan? {
        let plan = plan(dropping: sources, on: ExactString(place.spread), page: place.page(in: self), box: place.place.map { ExactString($0.id) })
        return plan?.count ?? 0 > 0 ? plan : nil
    }
    /// Of files that are dropped on a box only the first that fits is placed; on a photo set all photos are.
    func plan(placing sources: [DroppedSource], in place: DropPlace) -> DropPlan? {
        guard let at = place.place else { return nil }
        let fitting = sources.filter { $0.isPhoto == (at.kind != "markdown") }
        guard let first = fitting.first, let one = plan(dropping: [first], at: place) else { return nil }
        return one.set == nil ? one : plan(dropping: fitting, at: place)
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
    /// Of a book that the document service has: a drop on a sheet that is not live waits for it, and the page places it.
    struct QueuedDrop {
        let kind: AssetKind
        let id: String
        let sheet: Int
        /// As parts of the sheet's size.
        let place: CGPoint
    }

    var acceptedFileTypes: [String] { assets?.fileTypes ?? [] }

    func canvasDragged(_ drag: CanvasDrag, at point: NSPoint, _ info: NSDraggingInfo) -> (operation: NSDragOperation, count: Int) {
        guard acceptsEdits else { return refuseDrag() }
        guard let editing else { return draggedOfService(drag, at: point, info) }
        let session = dropSession ?? DropSession(editing)
        dropSession = session
        // The sources of another book.
        if let other = (info.draggingSource as? NSView)?.window, other !== window { return refuseDrag() }
        switch drag {
        case .files(let files):
            // Beside the boxes, and on one that takes none of them, they are only imported.
            let place = dropPlace(point, for: files.kinds)
            let sources = place?.place.map { [DroppedSource("", isPhoto: $0.kind != "markdown")] } ?? []
            let takes = place.flatMap { session.book?.plan(placing: sources, in: $0) } != nil
            outline(takes ? place : nil)
            return (files.operation(info.draggingSourceOperationMask, mode: DroppedFiles.mode(assets)), files.accepted)
        case .assets(let assets):
            let sources = placeable(assets)
            guard let place = dropPlace(point, for: kinds(sources)), let plan = session.book?.plan(dropping: sources, at: place) else { return refuseDrag() }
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
        dragBridge.left()
    }

    func canvasDropped(_ drag: CanvasDrag, at point: NSPoint) -> Bool {
        defer { canvasDragLeft() }
        guard acceptsEdits else { return false }
        guard let editing else { return droppedOfService(drag, at: point) }
        let before = requested
        switch drag {
        case .files(let files):
            importDropped(files, mode: DroppedFiles.mode(assets), onto: dropPlace(point, for: files.kinds).flatMap { $0.place == nil ? nil : $0 })
        case .assets(let assets):
            let sources = placeable(assets)
            guard let place = dropPlace(point, for: kinds(sources)) else { return false }
            let title = assets.first.map(title) ?? ""
            placeDropped(place, from: before, editing) { book in
                guard let plan = book.plan(dropping: sources, at: place) else { return nil }
                let label = sources.count > 1 ? "Placed \(plan.count) of \(sources.count) assets" : title + " placed" + (plan.boxes.first?.label.map { " in " + $0 } ?? "")
                return (EditOperation.place(plan, on: ExactString(place.spread), page: place.page(in: book)), label)
            }
        case .content(let content):
            guard let place = dropPlace(point, for: [content.isPhoto ? "photo" : "markdown"]), let target = place.place, takes(content, at: place, nil) else { return false }
            let kind = content.isPhoto ? AssetKind.photo : .text, name = title(DraggedAsset(kind: kind, id: content.source))
            placeDropped(place, from: before, editing) { [weak self] book in
                let from = ExactString(content.spread), side = content.page.flatMap(PageSide.init), to = ExactString(place.spread), box = ExactString(target.id)
                // Something else may be there by now.
                guard book.content(of: ExactString(content.box), on: from, page: side).source?.text == content.source else { return nil }
                let page = place.page(in: book), there = book.content(of: box, on: to, page: page), isSet = target.kind == "set"
                let other = isSet ? nil : there.source.flatMap { self?.title(DraggedAsset(kind: kind, id: $0.text)) }
                return ([.drag(from: ExactString(content.box), of: from, page: side, to: box, isSet: isSet, of: to, page: page)],
                        other.map { name + " and " + $0 + " swapped" } ?? name + " moved to " + (there.label ?? target.id))
            }
        }
        return true
    }

    /// One edit, worked out with the book as it is once the page has entered what it had open. The window then goes to the sheet, unless the user went elsewhere meanwhile.
    private func placeDropped(_ place: DropPlace, from before: Int, _ editing: BookEditing, _ work: @escaping @MainActor (LiveBook) -> (operations: [EditOperation], label: String)?) {
        editing.begin { [weak self] in
            // The user has been told.
            if await editing.settlePage?() != nil { return }
            do {
                let (book, snapshot) = try await editing.queue.book()
                guard let (operations, label) = work(book) else { return editing.refuse("What you dropped was not placed: there is no room for it any more.") }
                guard await editing.edit(operations, label: label, basedOn: snapshot.revision) else { return }
                self?.report(label + ".")
                self?.show(place, unlessLeft: before)
            } catch { editing.refuse(error.localizedDescription) }
        }
    }
    private func show(_ place: DropPlace, unlessLeft before: Int) {
        guard requested == before, let sheet = sidebar.state?.ids.firstIndex(of: place.spread), sheet != before else { return }
        select(sheet)
    }

    /// Files from another app: imported and, if they were dropped on a box, placed there, in one step of Undo. They are copied off the main thread.
    func importDropped(_ dropped: DroppedFiles, mode: String, onto place: DropPlace? = nil) {
        guard acceptsEdits else { return NSSound.beep() }
        guard editing != nil else { return importFiles(paths: dropped.files.map(\.path), mode: mode) }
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
            let done = try await editing.importFiles(paths, mode: promised == nil ? mode : "copy", dragged: photos, onto: place)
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
        if assetStrip.activeTab != kind { assetStrip.setTab(kind) }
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
        return book?.plan(dropping: [DroppedSource(ExactString(content.source), isPhoto: content.isPhoto)], at: place) != nil || book == nil
    }

    private func placeable(_ assets: [DraggedAsset]) -> [DroppedSource] {
        // As the strip shows them: a drag need not keep the order.
        let shown = assetStrip.displayedIDs, order = { (asset: DraggedAsset) in shown.firstIndex(of: asset.id) ?? .max }
        return assets.filter { $0.kind != .file }.sorted { order($0) < order($1) }.map { DroppedSource(ExactString($0.id), isPhoto: $0.kind == .photo) }
    }
    /// The first one goes into the box under the pointer.
    private func kinds(_ sources: [DroppedSource]) -> Set<String> { Set(sources.prefix(1).map { $0.isPhoto ? "photo" : "markdown" }) }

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

    // MARK: Out of a box

    /// The page drags a photo or text out of its box itself while the drag stays on its sheet. Where it leaves the sheet, or comes to the edge that the canvas
    /// scrolls at, the drag becomes one of the system, which goes to any sheet.
    func carrying(_ report: PageCarrying) {
        guard editing != nil, report.active, let kind = report.kind, let source = report.source, let spread = report.spread, let box = report.box else { return carried = nil }
        carried = DraggedContent(isPhoto: kind == "photo", source: source, spread: spread, page: report.page, box: box)
        guard carryMonitor == nil else { return }
        carryMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDragged) { [weak self] event in
            guard let self, let content = self.carried, event.window === self.window, self.acceptsEdits,
                  self.pointInEditor(event.locationInWindow) == nil || self.canvas.dropEdge(at: event.locationInWindow) != 0 else { return event }
            self.carryOut(content, event)
            return nil
        }
    }

    private func carryOut(_ content: DraggedContent, _ event: NSEvent) {
        carried = nil
        isDraggingInList = true
        let item = NSDraggingItem(pasteboardWriter: content.pasteboardItem), at = canvas.convert(event.locationInWindow, from: nil), image = carriedImage(content)
        item.setDraggingFrame(NSRect(x: at.x - image.size.width / 2, y: at.y - image.size.height / 2, width: image.size.width, height: image.size.height), contents: image)
        canvas.beginDraggingSession(with: [item], event: event, source: canvas).animatesToStartingPositionsOnCancelOrFail = true
        endDragOfPage()
    }
    /// Let go far from its sheet, the page ends its own drag and changes nothing.
    func endDragOfPage() {
        guard let browser, let up = NSEvent.mouseEvent(with: .leftMouseUp, location: NSPoint(x: -10_000, y: -10_000), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                       windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0) else { return }
        browser.mouseUp(with: up)
    }

    private func carriedImage(_ content: DraggedContent) -> NSImage {
        let photo = content.isPhoto ? assets?.photos.first { $0.id == content.source } : nil
        guard let path = photo?.thumbnailPath, let image = AssetThumbnailCache.shared.cachedImage(for: path).map({ NSImage(cgImage: $0, size: .zero) }) ?? NSImage(contentsOfFile: path),
              image.size.width > 0, image.size.height > 0 else {
            return NSImage(systemSymbolName: content.isPhoto ? "photo" : "doc.text", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 40, weight: .regular)) ?? NSImage(size: NSSize(width: 40, height: 40))
        }
        let scale = 140 / max(image.size.width, image.size.height)
        image.size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
        return image
    }

    // MARK: A book of the document service

    private func draggedOfService(_ drag: CanvasDrag, at point: NSPoint, _ info: NSDraggingInfo) -> (NSDragOperation, Int) {
        if case .files(let files) = drag { return files.files.isEmpty ? ([], 0) : (files.operation(info.draggingSourceOperationMask, mode: DroppedFiles.mode(assets)), files.accepted) }
        guard case .assets(let assets) = drag, let asset = assets.first, asset.kind != .file else { return refuseDrag() }
        if let inPage = pointInEditor(point) {
            outline(nil)
            return (dragBridge.moved(kind: asset.kind, id: asset.id, to: inPage) ? .copy : [], 1)
        }
        dragBridge.left()
        guard let (sheet, _) = sheetPlace(point) else { return refuseDrag() }
        canvas.document.drop = .init(sheet: sheet, box: nil)
        return (.copy, 1)
    }

    private func droppedOfService(_ drag: CanvasDrag, at point: NSPoint) -> Bool {
        if case .files(let files) = drag {
            importDropped(files, mode: DroppedFiles.mode(assets))
            return true
        }
        guard case .assets(let assets) = drag, let asset = assets.first, asset.kind != .file else { return false }
        if let inPage = pointInEditor(point) {
            dragBridge.drop(kind: asset.kind, id: asset.id, at: inPage) { _ in }
            return true
        }
        guard let (sheet, place) = sheetPlace(point) else { return false }
        select(sheet)
        guard coordinator.requested == sheet else {
            NSSound.beep()
            return false
        }
        queuedDrop = QueuedDrop(kind: asset.kind, id: asset.id, sheet: sheet, place: place)
        deliverDropIfReady()
        return true
    }

    func deliverDropIfReady() {
        guard let drop = queuedDrop, editorShowsSheet, pending == nil, requested == drop.sheet, let browser else { return }
        queuedDrop = nil
        let point = NSPoint(x: drop.place.x * browser.bounds.width, y: drop.place.y * browser.bounds.height)
        dragBridge.drop(kind: drop.kind, id: drop.id, at: point) { _ in }
    }

    /// The sheet that a click or a drop waits for does not become live, or another one is wanted.
    func forgetQueued() {
        queuedClick = nil
        guard queuedDrop != nil else { return }
        queuedDrop = nil
        report("What you dropped was not placed.")
        NSSound.beep()
    }
}
