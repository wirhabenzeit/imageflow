import AppKit
import ImageFlowBookCore
import ImageFlowBookCore
import ImageFlowEditing
import ImageFlowMacViews
import ImageFlowUI

/// The Inspector's section for the one asset that is selected in the strip, in a window whose book the app edits itself.
@MainActor
final class InspectorAsset {
    private unowned let book: BookWindowController
    private let sections: InspectorSections
    private var model: AssetInspectorModel { sections.asset }
    /// The workspace has it.
    private var shown: AssetKey? { book.workspace.selectedAsset }
    private func show(_ asset: AssetKey?) {
        book.workspace.select(asset: asset)
        book.readUnsettledPanels()
    }
    /// An answer that a later question has overtaken is not shown.
    private var asked = 0

    init(_ book: BookWindowController, _ sections: InspectorSections) {
        (self.book, self.sections) = (book, sections)
        model.onGoTo = { [weak book] in book?.goToSheet($0) }
        model.onClose = { [weak self] in self?.hide() }
        model.onAction = { [weak self] in self?.act($0, on: $1) }
        model.onField = { [weak self] photo, field, value in
            self?.change(field.label + (value == nil ? " reverted" : " updated"), PhotoText.Field(rawValue: field.key).map { [.setPhotoMetadata(ExactString(photo), [PhotoText($0, value.map(ExactString.init))])] } ?? []) { field.discard() }
        }
        model.onDialect = { [weak self] text, dialect in self?.change("Syntax changed", [.setTextDialect(ExactString(text), dialect.map(ExactString.init))]) }
    }

    /// The user selected something in the strip. What is more than one asset has no settings.
    func strip(selected ids: [String], _ kind: AssetKind) {
        guard ids.count == 1 else { return hide() }
        show(AssetKey(kind, ids[0]))
        book.inspector.pane.scroll(to: 0)
        refresh()
    }
    /// A sheet or something on it is what the user is at now.
    func hide() {
        guard shown != nil else { return }
        model.commitPending()
        asked += 1
        show(nil)
        model.show(nil)
    }
    /// The assets are others, or the book can or cannot be edited now.
    func refresh() {
        guard let shown else { return }
        let assets = book.assetSource
        asked += 1
        let turn = asked
        Task { [weak self] in
            let answer = await assets.inspected(shown)
            guard let self, asked == turn else { return }
            guard let answer else { return hide() }
            model.show(answer.item, answer.details, enabled: book.acceptsEdits)
        }
    }

    private func change(_ label: String, _ operations: [EditOperation], ifRefused: @escaping () -> Void = {}) {
        let editing = book.editing
        guard book.acceptsEdits else {
            ifRefused()
            book.refuse(InspectorController.notTaken)
            return
        }
        book.begin { [weak self] in
            // It names its asset, and means the same whatever else is changed.
            if await !editing.edit(operations, label: label, basedOn: nil, ifStale: .apply) { ifRefused() }
            self?.refresh()
        }
    }
    private func act(_ action: AssetInspectorModel.Action, on item: AssetItem) {
        switch action {
        case .quickLook: if !book.assetStrip.quickLook(id: item.source) { QuietChecks.beep() }
        case .edit: book.assetOperations.editText(item.source)
        case .openInProgram:
            if let text = book.assets?[item.id], let problem = book.assetOperations.openText(text) { book.alertSheet(problem, detail: nil) }
        case .locate: book.assetOperations.locateAsset(kind: item.kind, id: item.source)
        case .copy: book.assetOperations.copyIntoBook([item.id.text])
        case .refresh: book.assetOperations.refreshFromLightroom([item.source])
        case .showInLibrary: if item.provider == .photos { book.assetOperations.showInPhotos([item.source]) } else { book.assetOperations.showInLightroom(photoIDs: [item.source]) }
        }
    }
}
