import AppKit
import ImageFlowSync
import ImageFlowSyncSetup

/// Synced Books (src/SyncWindow.tsx): the books of this Mac and of the storage, how each stands, and what they take up.
@MainActor
final class SyncedBooksWindow: NSWindowController, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate {
    let books: SyncedBooks
    private let table = NSTableView(), empty = NSTextField(wrappingLabelWithString: ""), place = NSTextField(labelWithString: ""), summary = NSTextField(labelWithString: "")
    private let storage = NSTextField(wrappingLabelWithString: ""), cleanUp = NSButton(title: "Clean Up…", target: nil, action: nil)
    private var shown: [SyncedBookRow] = []
    private var timer: Timer?
    private static let columns: [(id: String, title: String, width: CGFloat)] = [("cover", "", 52), ("book", "Book", 210), ("storage", "Storage", 80), ("status", "Status", 170), ("sync", "Sync", 50), ("more", "", 34)]

    init(_ books: SyncedBooks) {
        self.books = books
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 460), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: true)
        super.init(window: window)
        window.title = "Synced Books"
        (window.isReleasedWhenClosed, window.isRestorable, window.minSize) = (false, false, NSSize(width: 620, height: 280))
        window.delegate = self
        window.contentView = content()
        window.center()
        books.onChange = { [weak self] in self?.show() }
        books.app.onChange { [weak self] in if self?.window?.isVisible == true { self?.books.refresh() } }
    }
    required init?(coder: NSCoder) { fatalError() }

    override func showWindow(_ sender: Any?) {
        if window?.isVisible != true { books.forgetCleanUp() }
        super.showWindow(sender)
        window?.makeKeyAndOrderFront(sender)
        show()
        books.look()
        timer?.invalidate()
        // As the scheduler looks at a book that is not in front.
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.books.look() } }
    }
    func windowWillClose(_ notification: Notification) {
        timer?.invalidate()
        timer = nil
    }
    func windowDidBecomeKey(_ notification: Notification) { books.look() }

    private func content() -> NSView {
        place.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        for label in [summary, storage, empty] {
            label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            label.textColor = .secondaryLabelColor
        }
        empty.alignment = .center
        let settings = NSButton(title: "Sync Settings…", target: nil, action: #selector(DocumentAppDelegate.showSettings(_:)))
        let names = NSStackView(views: [place, summary])
        (names.orientation, names.alignment, names.spacing) = (.vertical, .leading, 2)
        let top = NSStackView(views: [names, NSView(), settings])
        (cleanUp.target, cleanUp.action) = (self, #selector(clean))
        let bottom = NSStackView(views: [storage, NSView(), cleanUp])
        storage.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        for (id, title, width) in Self.columns {
            let column = NSTableColumn(identifier: .init(id))
            (column.title, column.width, column.minWidth) = (title, width, min(width, 120))
            column.resizingMask = ["book", "status"].contains(id) ? .autoresizingMask : []
            table.addTableColumn(column)
        }
        (table.rowHeight, table.usesAlternatingRowBackgroundColors, table.allowsEmptySelection, table.style) = (44, false, true, .inset)
        (table.dataSource, table.delegate, table.target, table.doubleAction) = (self, self, self, #selector(openRow))
        table.setAccessibilityLabel("Synced books")
        let scroll = NSScrollView()
        (scroll.documentView, scroll.hasVerticalScroller, scroll.autohidesScrollers, scroll.borderType) = (table, true, true, .noBorder)
        let content = NSView()
        for view in [top, scroll, bottom, empty] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: content.topAnchor, constant: 12), top.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16), top.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            scroll.topAnchor.constraint(equalTo: top.bottomAnchor, constant: 10), scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            bottom.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 10), bottom.leadingAnchor.constraint(equalTo: top.leadingAnchor), bottom.trailingAnchor.constraint(equalTo: top.trailingAnchor),
            bottom.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -12),
            empty.centerXAnchor.constraint(equalTo: scroll.centerXAnchor), empty.centerYAnchor.constraint(equalTo: scroll.centerYAnchor), empty.widthAnchor.constraint(lessThanOrEqualTo: scroll.widthAnchor, constant: -60),
        ])
        return content
    }

    // MARK: Showing

    private func show() {
        let app = books.app, hasStorage = app.place != nil
        place.stringValue = app.setting?.name ?? "Sync is off"
        summary.stringValue = hasStorage && books.remote != nil ? BookList.summary(books.rows) : ""
        let words: String
        if app.setting == nil { words = "Sync is off on this Mac. Choose what books sync through in Settings." } else if let problem = app.problem ?? books.problem { words = "Couldn’t load the book list. " + problem }
        else if books.remote == nil { words = "Looking for books…" } else { words = "No books on this Mac or in “\(app.place ?? "")”." }
        (empty.stringValue, empty.isHidden) = (words, !books.rows.isEmpty)
        // The list says what is on this Mac also when the storage does not answer.
        let total = books.total.map { StorageWords.size($0) + " in “\(app.place ?? "")”" } ?? ""
        storage.stringValue = books.cleaning ?? (books.rows.isEmpty ? "" : books.problem ?? total)
        cleanUp.isEnabled = hasStorage && !books.isCleaning && books.remote != nil
        let (before, selected) = (shown, table.selectedRow)
        shown = books.rows
        if before.map(\.id) != shown.map(\.id) {
            table.reloadData()
            if before.indices.contains(selected), let row = shown.firstIndex(where: { $0.id == before[selected].id }) { table.selectRowIndexes([row], byExtendingSelection: false) }
        } else { table.reloadData(forRowIndexes: IndexSet(shown.indices), columnIndexes: IndexSet(Self.columns.indices)) }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { shown.count }
    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row index: Int) -> NSView? {
        guard shown.indices.contains(index) else { return nil }
        let row = shown[index]
        switch column?.identifier.rawValue {
        case "cover":
            let image = NSImageView()
            image.image = row.bookID.flatMap { books.covers[$0]?.image } ?? NSImage(systemSymbolName: "book.closed", accessibilityDescription: nil)
            (image.imageScaling, image.contentTintColor) = (.scaleProportionallyUpOrDown, .tertiaryLabelColor)
            return cell(image, height: 36)
        case "book":
            let title = label(row.title, .systemFont(ofSize: NSFont.systemFontSize)), whereItIs = label(row.place, .systemFont(ofSize: NSFont.smallSystemFontSize), .secondaryLabelColor)
            title.toolTip = row.folder?.path
            let both = NSStackView(views: [title, whereItIs])
            (both.orientation, both.alignment, both.spacing) = (.vertical, .leading, 1)
            return cell(both)
        case "storage":
            // What is no longer stored takes up nothing.
            let usage = row.listing?.book.state == .synced ? row.bookID.flatMap { books.usage[$0]?.usage } : nil, size = label(usage.map { StorageWords.size($0.bytes) } ?? "", .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular), .secondaryLabelColor)
            size.toolTip = usage.map(StorageWords.parts)
            return cell(size)
        case "status":
            let status = label(row.status, .systemFont(ofSize: NSFont.smallSystemFontSize), row.needsUser ? .systemOrange : .secondaryLabelColor)
            var parts: [NSView] = [status, NSView()]
            // What a row is mostly there for has a button of its own.
            if let first = row.actions.first, [.download, .cancelDownload, .resolve, .syncAgain].contains(first) {
                let button = ActionButton(title: first == .cancelDownload ? "Cancel" : first == .resolve ? "Resolve…" : first.rawValue, target: self, action: #selector(act(_:)))
                (button.act, button.row, button.controlSize) = (first, row.id, .small)
                button.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
                parts.append(button)
            }
            return cell(NSStackView(views: parts))
        case "sync":
            guard let isOn = row.isOn else { return nil }
            let toggle = NSSwitch()
            (toggle.controlSize, toggle.state, toggle.target, toggle.action, toggle.tag) = (.mini, isOn ? .on : .off, self, #selector(toggle(_:)), index)
            toggle.setAccessibilityLabel("Sync “\(row.title)” on this Mac")
            return cell(toggle)
        case "more":
            guard !row.actions.isEmpty else { return nil }
            let more = NSPopUpButton(frame: .zero, pullsDown: true), menu = NSMenu()
            menu.addItem(NSMenuItem(title: "", action: nil, keyEquivalent: ""))
            menu.items[0].image = NSImage(systemSymbolName: "ellipsis.circle", accessibilityDescription: "More actions")
            for action in row.actions {
                if action == .delete || action == .open { menu.addItem(.separator()) }
                let item = NSMenuItem(title: action.rawValue, action: #selector(choose(_:)), keyEquivalent: "")
                (item.target, item.representedObject) = (self, [row.id, action.rawValue])
                menu.addItem(item)
            }
            (more.menu, more.isBordered) = (menu, false)
            (more.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
            more.setAccessibilityLabel("More actions for “\(row.title)”")
            return cell(more)
        default: return nil
        }
    }
    private func label(_ text: String, _ font: NSFont, _ color: NSColor = .labelColor) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        (label.font, label.textColor, label.lineBreakMode) = (font, color, .byTruncatingTail)
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }
    private func cell(_ view: NSView, height: CGFloat? = nil) -> NSView {
        let cell = NSTableCellView()
        view.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(view)
        NSLayoutConstraint.activate([view.leadingAnchor.constraint(equalTo: cell.leadingAnchor), view.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor), view.centerYAnchor.constraint(equalTo: cell.centerYAnchor)])
        if view is NSStackView || view is NSImageView { view.trailingAnchor.constraint(equalTo: cell.trailingAnchor).isActive = true }
        if let height { view.heightAnchor.constraint(equalToConstant: height).isActive = true }
        return cell
    }

    // MARK: Doing

    private final class ActionButton: NSButton {
        var act = SyncedBookRow.Action.open, row = ""
    }
    /// For checks, too: does what a button or a menu item of the row does. False when the row does not offer it.
    @discardableResult func perform(_ action: SyncedBookRow.Action, _ id: String) -> Bool {
        guard let window, let row = shown.first(where: { $0.id == id }), row.actions.contains(action) else { return false }
        books.perform(action, on: row, window)
        return true
    }
    @objc private func act(_ sender: ActionButton) { perform(sender.act, sender.row) }
    @objc private func choose(_ sender: NSMenuItem) {
        guard let chosen = sender.representedObject as? [String], let action = SyncedBookRow.Action(rawValue: chosen[1]) else { return }
        perform(action, chosen[0])
    }
    @objc private func toggle(_ sender: NSSwitch) {
        guard shown.indices.contains(sender.tag) else { return }
        let row = shown[sender.tag]
        // It moves once it is so.
        sender.state = row.isOn == true ? .on : .off
        for action in row.isOn == true ? [SyncedBookRow.Action.stop] : [.start, .syncAgain] where perform(action, row.id) { return }
    }
    @objc private func openRow() { if shown.indices.contains(table.clickedRow) { perform(.open, shown[table.clickedRow].id) } }
    @objc private func clean() { if let window { books.cleanUp(window) } }
    func clickCleanUp() { cleanUp.performClick(nil) }
    var words: [String: Any] {
        ["place": place.stringValue, "summary": summary.stringValue, "storage": storage.stringValue, "empty": empty.isHidden ? "" : empty.stringValue,
         "rows": shown.map { ["id": $0.id, "title": $0.title, "place": $0.place, "status": $0.status, "isOn": $0.isOn.map { $0 as Any } ?? NSNull(), "actions": $0.actions.map(\.rawValue)] as [String: Any] }]
    }
}
