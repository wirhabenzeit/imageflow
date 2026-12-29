import AppKit
import ImageFlowUI
import SwiftUI

/// `SidebarView` in the window of a book, with what AppKit does better: the keys of the list, and the menu of a sheet, as a right click selects it first and the canvas has the same menu.
public final class ThumbnailSidebar: NSHostingView<SidebarView> {
    public let model = SidebarModel()
    private var list: SheetListModel { model.list }
    /// A sheet is being dragged, or not any more.
    public var onDragging: ((Bool) -> Void)?
    private var dragKeys: Any?

    public init(frame: NSRect) {
        super.init(rootView: SidebarView(model))
        self.frame = frame
        sizingOptions = []
        // The pane has placed the sidebar below the toolbar already.
        safeAreaRegions = []
        list.widthChanges(to: frame.width)
        list.onDragging = { [weak self] in self?.dragging($0) }
    }
    required init(rootView: SidebarView) { fatalError("init(rootView:) has not been implemented") }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func setFrameSize(_ size: NSSize) {
        list.widthChanges(to: size.width)
        super.setFrameSize(size)
    }
    public override func viewWillMove(toWindow window: NSWindow?) {
        if window == nil { list.cancelDrag() }
        super.viewWillMove(toWindow: window)
    }

    /// While a sheet is dragged Escape ends it and no other key does anything, wherever the keys go: a drag does not take them from the page.
    private func dragging(_ isDragging: Bool) {
        if let dragKeys { NSEvent.removeMonitor(dragKeys) }
        dragKeys = isDragging ? NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 { self?.list.cancelDrag() }
            return nil
        } : nil
        onDragging?(isDragging)
    }

    /// From the upper left corner.
    private func place(of event: NSEvent) -> CGPoint {
        let point = convert(event.locationInWindow, from: nil)
        return CGPoint(x: point.x, y: isFlipped ? point.y : bounds.height - point.y)
    }
    private func rect(_ rect: CGRect) -> NSRect { isFlipped ? rect : NSRect(x: rect.minX, y: bounds.height - rect.maxY, width: rect.width, height: rect.height) }

    // MARK: - Keys

    /// The window gives the list the keys as a sheet is chosen (`focusList`); a click on what is above it does not.
    public override var acceptsFirstResponder: Bool { true }
    public override func becomeFirstResponder() -> Bool {
        list.hasKeys = true
        return super.becomeFirstResponder()
    }
    public override func resignFirstResponder() -> Bool {
        list.hasKeys = false
        return super.resignFirstResponder()
    }
    public func focusList() {
        layoutSubtreeIfNeeded()
        if list.isCurrentOutOfSight, let row = list.currentIndex { list.reveal(row) }
        if let window { window.makeFirstResponder(self) } else { Task { [weak self] in self?.window?.makeFirstResponder(self) } }
    }
    /// Whether the keys go to the list while the one sheet that is selected is scrolled out of it.
    public var hasKeysForUnseenTile: Bool { window?.firstResponder === self && list.isCurrentOutOfSight }

    public override func selectAll(_ sender: Any?) { list.selectAll() }
    public override func keyDown(with event: NSEvent) { if !takes(event) { super.keyDown(with: event) } }

    private func takes(_ event: NSEvent) -> Bool {
        // Letters by what they are on this keyboard, so ⌘Z is where it is written.
        let letter = event.charactersIgnoringModifiers?.lowercased(), key = event.specialKey
        switch event.modifierFlags.intersection([.command, .option, .control, .shift]) {
        case [.command, .option]:
            switch key {
            case .upArrow: if !model.moveSelection(by: -1) { NSSound.beep() }
            case .downArrow: if !model.moveSelection(by: 1) { NSSound.beep() }
            case .leftArrow, .rightArrow: model.swapPages()
            default:
                guard letter == "s" else { return false }
                model.swapPages()
            }
            return true
        case [.command] where letter == "z": model.undo(); return true
        case [.command, .shift] where letter == "z": model.redo(); return true
        case []:
            if [.delete, .backspace, .deleteForward].contains(key) { return model.deleteSelection() }
            return list.takes(key, extending: false)
        case [.shift]: return list.takes(key, extending: true)
        default: return false
        }
    }

    // MARK: - The menu of a sheet

    public override func menu(for event: NSEvent) -> NSMenu? { list.row(at: place(of: event)).map(contextMenu) ?? super.menu(for: event) }
    public func contextMenu(forRow row: Int) -> NSMenu? { model.menu(for: row).map { NSMenu("Spread", $0) } }

    // MARK: - For checks

    /// Where the picture of the first sheet is in the window.
    public var firstTile: NSRect { list.art(of: 0).map { convert(rect($0), to: nil) } ?? .zero }
    /// The picture of a sheet in global top-left screen points, scrolled into view first.
    public func artworkScreenRect(row: Int) -> [Double]? {
        list.reveal(row)
        layoutSubtreeIfNeeded()
        guard let window, let art = list.art(of: row) else { return nil }
        let place = window.convertToScreen(convert(rect(art), to: nil)), height = NSScreen.screens.first?.frame.height ?? 0
        return [place.minX, height - place.maxY, place.width, place.height].map(Double.init)
    }
    /// A key, as the window sends it to the list. ⌘A is the Edit menu's.
    public func press(code: UInt16, characters: String, modifiers: NSEvent.ModifierFlags) {
        focusList()
        if modifiers.contains(.command), characters == "a" { return selectAll(nil) }
        guard let window, let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                       context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code) else { return }
        keyDown(with: event)
    }
}

private extension SheetListModel {
    func takes(_ key: NSEvent.SpecialKey?, extending: Bool) -> Bool {
        switch key {
        case .upArrow, .leftArrow: move(.by(-1), extending: extending)
        case .downArrow, .rightArrow: move(.by(1), extending: extending)
        case .home: move(.first, extending: extending)
        case .end: move(.last, extending: extending)
        case .pageUp: move(.by(-page), extending: extending)
        case .pageDown: move(.by(page), extending: extending)
        default: return false
        }
        return true
    }
}

private extension NSMenu {
    @MainActor convenience init(_ title: String, _ entries: [SidebarModel.MenuEntry]) {
        self.init(title: title)
        autoenablesItems = false
        for entry in entries {
            switch entry {
            case .separator: addItem(.separator())
            case .item(let title, let isEnabled, let isChecked, let run):
                let item = ActionItem(title, run)
                item.isEnabled = isEnabled
                item.state = isChecked ? .on : .off
                addItem(item)
            case .submenu(let title, let entries): addItem(withTitle: title, action: nil, keyEquivalent: "").submenu = NSMenu(title, entries)
            }
        }
    }
}

private final class ActionItem: NSMenuItem {
    private let run: @MainActor () -> Void
    init(_ title: String, _ run: @escaping @MainActor () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(choose), keyEquivalent: "")
        target = self
    }
    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    @MainActor @objc private func choose() { run() }
}
