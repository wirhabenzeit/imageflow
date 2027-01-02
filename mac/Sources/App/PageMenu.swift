import AppKit
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowEditing
import ImageFlowMacViews
import ImageFlowOpenBook
import ImageFlowPageChannel
import ImageFlowUI

/// Shows the menus of the live sheet at the pointer. One is open at a time.
@MainActor
final class PageMenu {
    private(set) var menu: NSMenu?

    /// `at`: on the screen, where the click was.
    func show(_ menu: NSMenu, at point: NSPoint) {
        close()
        guard !menu.items.isEmpty else { return }
        self.menu = menu
        // A check chooses from it, without a menu over what the user is doing.
        guard !BookJobs.automated else { return }
        // From the run loop and not in a task: while a menu is open, the main queue then goes on, and with it the book and the page.
        onRunLoop { [weak self] in
            guard let self, self.menu === menu else { return }
            menu.popUp(positioning: nil, at: point, in: nil)
            if self.menu === menu { self.menu = nil }
        }
    }
    func close() {
        menu?.cancelTracking()
        menu = nil
    }
}

extension BookWindowController {
    /// The caption of the photo that is selected, for the Inspector and the edit bar.
    func editCaption() { if let box = inspector.selectedBox { caption.open(box) } else { QuietChecks.beep() } }
}

/// The menus of the live sheet: the page says what was clicked on, and the entries and what they do are the app's.
extension BookWindowController {
    func showMenu(_ ask: AppAsksContextMenu, at point: NSPoint) {
        let side = ask.page.flatMap(PageSide.init)
        if let box = ask.box { return showBoxMenu(box, .init(ExactString(box.id), of: ExactString(ask.spread), page: side), at: point) }
        guard let index = workspace.index(of: ask.spread) else { return }
        // On a sheet of two pages, the layouts are those of the page that was clicked on, which the list's menu does not know.
        guard let side, workspace.shownSheets?.split.contains(ask.spread) == true else {
            if let menu = canvasShows.menu(of: index, isEditing: ask.isEditing) { editorBridge.pageMenu.show(menu, at: point) }
            return
        }
        Task { [weak self, panels] in
            let layouts = try? await panels.layouts(of: ask.spread, page: side)
            // The menu is about what is there now.
            guard let self, let index = workspace.index(of: ask.spread), editorBridge.active == ask.spread else { return }
            let pick = layouts.map { layouts in
                SidebarModel.LayoutMenu(choices: layouts.state.choices, current: layouts.state.current) { [weak self] in self?.switchLayout(of: ask.spread, page: side, to: $0, shown: nil, ifStale: .applyBeside) }
            }
            if let menu = canvasShows.menu(of: index, isEditing: ask.isEditing, layouts: pick) { editorBridge.pageMenu.show(menu, at: point) }
        }
    }

    private func showBoxMenu(_ box: PageMenuBox, _ place: BoxPlace, at point: NSPoint) {
        Task { [weak self, editing] in
            guard let (book, snapshot) = try? await editing.queue.book(), let self, editorBridge.active == place.sheet.text else { return }
            guard let (layout, _) = book.boxContent(of: place.box, on: place.sheet, page: place.page) else { return }
            let isPhoto = box.kind == "photo", held = book.content(of: place.box, on: place.sheet, page: place.page)
            let asset = held.source.flatMap { self.assets?[AssetKey(isPhoto ? .photo : .text, $0.text)] }
            let content = held.source.map { id in asset.map { AssetSubject($0, hasFile: $0.shownPath != nil) } ?? AssetSubject(kind: isPhoto ? .photo : .text, id: id.text) }
            let menu = BoxMenu(isPhoto: isPhoto, content: content, canCrop: box.canCrop, program: asset.flatMap(assetOperations.program)?.name, context: AssetCommandContext(acceptsEdits: acceptsEdits))
            let clicked = ClickedBox(place: place, isPhoto: isPhoto, name: held.label ?? box.id, source: held.source, layout: layout, revision: snapshot.revision)
            editorBridge.pageMenu.show(NSMenu(isPhoto ? "Photo" : "Text", menu.entries { [weak self] in self?.perform($0, clicked) }), at: point)
        }
    }

    /// A box as it was when its menu was opened.
    private struct ClickedBox { let place: BoxPlace, isPhoto: Bool, name: String, source: ExactString?, layout: ExactString, revision: BookRevision }

    private func perform(_ command: BoxMenu.Command, _ box: ClickedBox) {
        /// A menu stays open as long as the user likes: the edit is of the box with what it had then, or is not made.
        func edit(_ operation: EditOperation, _ label: String) {
            let held: EditRequest.Expectation.Box = box.isPhoto ? .init(box.place.box, photo: box.source) : .init(box.place.box, text: box.source)
            let meant = EditRequest.Expectation(sheet: box.place.sheet, page: box.place.page, layout: box.layout, box: held)
            begin { [editing] in _ = await editing.edit([operation], label: label, basedOn: box.revision, ifStale: .applyIf(meant)) }
        }
        func act(_ action: String) {
            guard let source = box.source else { return }
            if let problem = performSourceAction(AppAsksSourceAction(action: action, kind: box.isPhoto ? "photo" : "text", id: source.text)) { show(notice: problem, isError: true) }
        }
        let sheet = box.place.sheet.text, page = box.place.page?.rawValue
        switch command {
        case .chooseFile: editorBridge.chooseFiles(AppAsksChooseFiles(kind: box.isPhoto ? "photo" : "text", spread: sheet, box: box.place.box.text, page: page))
        case .adjustCrop:
            // The page says itself why it cannot.
            editorBridge.pageToCommand()?.send(PageAsksSelectOwner(type: "photo", id: box.place.box.text, page: page), timeout: .seconds(60)) { _ in }
        case .resetCrop: edit(.setCrop(box.place, Crop(centerX: 0.5, centerY: 0.5, zoom: 1)), "Crop reset")
        case .turn(let turn): edit(.turnPhoto(box.place, turn), turn.label)
        case .remove: edit(.clearBox(box.place), (box.isPhoto ? "Photo" : "Text") + " removed from " + box.name)
        case .editCaption: caption.open(box.place)
        case .showInAssets: act("show-assets")
        case .asset(let command):
            switch command {
            case .edit: act("edit")
            case .quickLook: act("quick-look")
            case .showInLightroom: act("show-lightroom")
            case .showInPhotos: act("show-photos")
            case .openInApp: act("open-app")
            default: break
            }
        }
    }
}
