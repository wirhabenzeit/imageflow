import AppKit
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowEditing

/// The two sections of the Inspector with what layout changes set aside on the sheet it shows, in a window whose book the app edits itself. The list comes from the
/// book, not from the document service. What Electron's Inspector does beyond it, dragging an item onto the page, is not here.
@MainActor
final class InspectorKept {
    private unowned let book: BookWindowController
    /// What no layout on show has a box for, and what other content replaced.
    let aside = KeptContentView(frame: .zero), replaced = KeptContentView(frame: .zero)
    /// What the sections show, of which sheet and which book.
    private(set) var shown: (sheet: String, content: KeptContent, revision: BookRevision)?
    /// Counts the questions: an answer that a later one has overtaken is not shown.
    private var asked = 0
    var suppressed = false { didSet { for view in [aside, replaced] { view.suppressed = suppressed } } }

    init(_ book: BookWindowController) {
        self.book = book
        for (view, key) in [(aside, "inspector.keptCollapsed"), (replaced, "inspector.replacedCollapsed")] {
            view.collapsed = PanelPreferences.flag(key)
            view.onCollapsedChange = { PanelPreferences.setFlag(key, $0) }
            view.thumbnailPath = { [weak book] photo in book?.assets?.photos.first { $0.id == photo }?.thumbnailPath }
            view.onPlace = { [weak self, weak view] row, target in if let self, let view { self.place(self.items(in: view)[row], target) } }
            view.onDiscard = { [weak self, weak view] row in if let self, let view { self.discard(self.items(in: view)[row]) } }
        }
    }
    func items(in view: KeptContentView) -> [KeptContent.Item] { shown?.content.items.filter { ($0.displaced != nil) == (view === replaced) } ?? [] }

    func show(_ sheet: String) {
        guard let editing = book.editing else { return }
        asked += 1
        let number = asked
        Task { [weak self] in
            let answer = try? await editing.queue.keptContent(of: ExactString(sheet))
            guard let self, number == self.asked else { return }
            self.shown = answer.map { (sheet, $0.content, $0.revision) }
            self.refresh()
        }
    }
    func clear() {
        asked += 1
        shown = nil
        refresh()
    }
    /// Also when the strip has other titles or thumbnails.
    func refresh() {
        let content = shown?.content, isBusy = isBusy
        for view in [aside, replaced] {
            view.apply(title: title(of: view), rows: items(in: view).map { row($0, content?.targets ?? []) })
            view.isEnabled = !isBusy
        }
    }
    private func title(of view: KeptContentView) -> String {
        let items = items(in: view)
        if view === replaced { return "Replaced · \(items.count)" }
        let photos = items.filter(\.isPhoto).reduce(0) { $0 + ($1.photosInSet ?? 1) }, texts = items.filter { !$0.isPhoto }.count
        return "Set aside · " + [(photos, "photo"), (texts, "text")].filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" + ($0.0 == 1 ? "" : "s") }.joined(separator: ", ")
    }
    private func title(of source: ExactString, isPhoto: Bool) -> String {
        (isPhoto ? book.assets?.photos.first { $0.id == source.text }?.title : book.assets?.texts.first { $0.id == source.text }?.title) ?? source.text
    }
    private func name(_ item: KeptContent.Item) -> String {
        item.photosInSet.map { (item.boxLabel ?? item.box.text) + " · \($0)" } ?? title(of: item.source, isPhoto: item.isPhoto)
    }
    private func row(_ item: KeptContent.Item, _ targets: [KeptContent.Target]) -> KeptContentRow {
        let from = item.photosInSet.map { $0 == 1 ? "1 photo" : "\($0) photos" } ?? item.boxLabel ?? "Box " + item.box.text
        let fitting = item.photosInSet != nil ? [] : targets.enumerated().filter { $0.element.isPhoto == item.isPhoto }.map { index, target in
            KeptContentRow.Target(index: index, title: (target.page.map { $0.rawValue + " page · " } ?? "") + target.label
                                  + (target.holds.map { " · swap with " + title(of: $0, isPhoto: target.isPhoto) } ?? ""))
        }
        return KeptContentRow(name: name(item), place: from + (item.location == "spread" ? " · on the spread" : " · on the " + item.location.text + " page"),
                              photo: item.isPhoto ? item.source.text : nil, targets: fitting,
                              noTarget: item.photosInSet != nil ? "Shows in a layout with this set" : "No " + (item.isPhoto ? "photo" : "text") + " box in this layout")
    }

    // MARK: Edits

    /// One choice at a time: the next one is for the list that the first leaves.
    private var isBusy = false

    /// The box has to hold what the menu said, whatever else has changed: one that was filled meanwhile is not overwritten.
    private func place(_ item: KeptContent.Item, _ index: Int) {
        guard let shown, shown.content.targets.indices.contains(index) else { return }
        let target = shown.content.targets[index], sheet = ExactString(shown.sheet)
        let label = name(item) + " placed in " + target.label + (target.holds.map { "; " + title(of: $0, isPhoto: target.isPhoto) + " is set aside" } ?? "")
        send(.placeKept(item, of: sheet, in: target, swapping: target.holds != nil), label, .applyIf(.init(target, of: sheet)))
    }
    /// It says which photo or text it is about, and is refused if that is gone.
    private func discard(_ item: KeptContent.Item) {
        guard let shown else { return }
        let from = shown.sheet == coverID.text ? "the cover" : "this spread", label = item.photosInSet == nil ? name(item) : item.boxLabel ?? item.box.text
        send(.discardKept(item, of: ExactString(shown.sheet)), label + (item.displaced != nil ? " discarded" : " removed from " + from), .apply)
    }
    private func send(_ operation: EditOperation, _ label: String, _ rule: EditRequest.StaleRule) {
        guard let editing = book.editing, let shown, !isBusy else { return }
        guard book.acceptsEdits else { return editing.refuse(InspectorController.notTaken) }
        isBusy = true
        refresh()
        editing.begin { [self] in
            await editing.edit([operation], label: label, basedOn: shown.revision, ifStale: rule)
            isBusy = false
            // The book has it, or the list was out of date.
            if self.shown?.sheet == shown.sheet { show(shown.sheet) } else { refresh() }
        }
    }
}
