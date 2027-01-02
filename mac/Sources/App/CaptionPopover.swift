import AppKit
import ImageFlowBookCore
import ImageFlowMacViews
import ImageFlowOpenBook
import ImageFlowPageChannel
import ImageFlowUI
import SwiftUI

/// The caption of a photo in a popover at its box, for all that is not typed where it is printed: the menu of the box, the Inspector, the edit bar, and a caption that is too small on the sheet.
///
/// What is typed is saved however the popover goes: with Done, a click elsewhere, another caption, or before the book is saved, closed or printed (`BookWindowController.settle`). Only Cancel leaves the book without it.
/// If the book does not take it, the popover stays and says why; and as what is typed on a sheet, it has a backup (`BookDrafts`).
@MainActor
final class CaptionPopover: NSObject, NSPopoverDelegate {
    private unowned let book: BookWindowController
    private(set) var editor: CaptionEditor?
    private var popover: NSPopover?
    /// The last one that was asked for, which takes a moment to read.
    private var asked = 0

    init(_ book: BookWindowController) { self.book = book }

    /// What is typed is not in the book.
    var isChanged: Bool { editor?.isChanged == true }

    func open(_ place: BoxPlace) {
        guard book.acceptsEdits else { return book.refuseUnsupported() }
        asked += 1
        let number = asked
        Task { [weak self, book] in
            guard await self?.finish() == nil else { return book.ports.beep() }
            // The page may have the caption open, or the photo's crop.
            guard await book.settlePage() == nil else { return }
            let found = try? await book.panels.photo(in: place)
            guard let self, number == asked, !book.editorBridge.coordinator.isClosing else { return }
            guard let found, let photo = found.form.photo else { return book.show(notice: "This box has no photo to give a caption.", isError: true) }
            show(found.form, photo, found.layout, at: place)
        }
    }

    private func show(_ form: InspectorForm.SelectedPhoto, _ photo: InspectorForm.SelectedPhoto.Photo, _ layout: String, at place: BoxPlace) {
        let before = form.caption?.text ?? "", sheet = place.sheet.text
        let others = book.assets?[AssetKey(.photo, photo.id)]?.places.filter { $0.sheet != nil && $0.sheet != sheet && !$0.isAside }.map { $0.sheet == coverID.text ? "the cover" : $0.label.replacingOccurrences(of: "Pages ", with: "pp. ").replacingOccurrences(of: "Page ", with: "p. ") } ?? []
        let (editing, observation) = (book.editing, book.observation!), drafts = editing.drafts
        let field = "caption:" + photo.id, session = UUID().uuidString
        let next = CaptionEditor(photo: photo.name, text: before, isPrinted: form.caption?.printed == true, elsewhere: CaptionEditor.elsewhere(others)) { text in
            let saved = drafts.onSave(EditedDraft(field: field, session: session), text: text)
            let problem = await editing.save(TypedCaption(photo: photo.id, text: text, before: before, sheet: sheet, page: place.page, layout: layout, box: place.box.text), for: observation)
            if problem == nil { saved() }
            return problem
        }
        if let draft = drafts.recoverable(field, current: before) {
            next.offer(RecoveredText(session: draft.session, text: draft.text, typedAt: Date(timeIntervalSince1970: draft.at / 1000), isOutdated: draft.before != before)) { drafts.forget(draft, of: field) }
        }
        next.onType = { drafts.typed(EditBarDraft(field: field, session: session, text: $0, before: before), in: self) }
        next.onEnd = { [weak self, weak next] in
            if let next, self?.editor === next { self?.close() }
        }
        editor = next
        present(next, at: place)
    }

    private func present(_ editor: CaptionEditor, at place: BoxPlace) {
        let document = book.canvas.document
        guard let index = book.workspace.index(of: place.sheet.text), document.sheetFrames.indices.contains(index), document.window != nil else { return }
        let sheet = document.sheetFrames[index]
        var rect = sheet
        // An item beyond what its set shows is nowhere on the sheet.
        if let box = book.editorBridge.livePlaces[place.sheet.text]?.places.last(where: { $0.kind == "photo" && $0.id == place.box.text && $0.page == place.page?.rawValue }) {
            rect = CGRect(x: sheet.minX + box.x * sheet.width, y: sheet.minY + box.y * sheet.height, width: box.width * sheet.width, height: box.height * sheet.height)
        }
        rect = rect.intersection(document.visibleRect)
        if rect.isEmpty { rect = CGRect(x: document.visibleRect.midX, y: document.visibleRect.midY, width: 1, height: 1) }
        let next = NSPopover()
        next.behavior = .transient
        next.animates = book.ports.isAttended
        next.delegate = self
        next.contentViewController = NSHostingController(rootView: CaptionEditorView(model: editor))
        popover = next
        next.show(relativeTo: rect, of: document, preferredEdge: .maxX)
    }

    /// Has the book take what is typed. Says why if it does not; the popover stays then.
    func finish() async -> String? { await editor?.finish() }

    /// The window goes. What is typed has a backup.
    func close() {
        let open = popover
        (popover, editor) = (nil, nil)
        book.editing.drafts.closed(in: self)
        open?.close()
    }

    /// The user goes elsewhere: what is typed is saved, and the popover is gone once it is.
    func leave() {
        guard let editor else { return }
        Task { if await editor.finish() != nil { book.ports.beep() } }
    }
    /// A click elsewhere, or Escape.
    func popoverShouldClose(_ popover: NSPopover) -> Bool {
        guard popover === self.popover, editor != nil else { return true }
        leave()
        return false
    }
    func popoverDidClose(_ notification: Notification) {
        guard notification.object as? NSPopover === popover, popover != nil else { return }
        close()
    }
}
