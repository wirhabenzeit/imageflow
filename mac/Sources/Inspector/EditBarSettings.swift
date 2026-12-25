import AppKit
import ImageFlowBookCore

/// What the edit bar shows for an element's editor or a popover, from the page's description: its title, the menu of its content, the settings that fit in the row, the
/// others behind a button, and its other actions. The controls are those of the Inspector. They are kept as long as the bar has the same ones.
@MainActor
final class EditBarSettings: NSObject, NSPopoverDelegate {
    let row = NSStackView()
    var onAction: ((String, [String: ParameterValue]?) -> Void)?
    var onChooseFile: SettingsBox.FileChooser?
    /// The files of the book, for a setting that names one.
    var files: () -> [InspectorForm.File] = { [] }
    /// The row's content has another size.
    var onResize: (() -> Void)?

    private var bar: EditBarDescription?
    private var plan: Plan?
    private var measured: (Plan, CGFloat)?
    private var inRow: [(id: String, control: FieldControl, box: SettingsBox)] = []
    private var more: SettingsBox?
    private var moreButton: NSButton?
    private var labels: [NSTextField] = [], buttons: [(id: String, button: NSButton)] = [], menus: [(id: String, button: NSPopUpButton)] = []
    private var popover: NSPopover?

    /// Which controls there are.
    private struct Plan: Equatable {
        let owner: String, kinds: [String], fields: [SettingsBox.Plan], more: [SettingsBox.Plan]
    }

    override init() {
        super.init()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 12
    }

    /// Shows the bar in `width` points at most, or nothing. What does not fit goes behind the button, from the end.
    func show(_ next: EditBarDescription?, width: CGFloat) {
        guard let next else {
            popover?.close()
            (bar, plan, measured) = (nil, nil, nil)
            clear()
            return
        }
        if next.owner != bar?.owner { popover?.close() }
        // How many fit is found once for the same controls and the same room: what is typed in one must not be lost to a new count.
        let all = Plan(owner: next.owner, kinds: next.items.compactMap(Self.kind), fields: next.items.flatMap(\.settings).map(SettingsBox.Plan.init), more: [])
        let isMeasured = measured.map { $0 == (all, width) } ?? false
        measured = (all, width)
        var inside = isMeasured ? inRow.count : next.items.filter { $0.row != nil }.count
        while true {
            let rowItems = next.items.filter { $0.row != nil }.prefix(inside), moreItems = next.items.filter { $0.row != nil }.dropFirst(inside) + next.items.filter { $0.row == nil && !$0.settings.isEmpty }
            let wanted = Plan(owner: next.owner, kinds: next.items.compactMap(Self.kind), fields: rowItems.flatMap(\.settings).map(SettingsBox.Plan.init), more: moreItems.flatMap(\.settings).map(SettingsBox.Plan.init))
            bar = next
            if wanted != plan { build(next, rowItems.compactMap(\.row), moreItems.flatMap(\.settings), wanted) }
            update(next)
            if isMeasured || row.fittingSize.width <= width || inside == 0 { return }
            inside -= 1
        }
    }
    private static func kind(_ item: EditBarDescription.Item) -> String? {
        switch item {
        case .label(let id, _, _, _): "label " + id
        case .button(let id, let label, _, _): "button " + id + label
        case .menu(let id, _, _, _, _): "menu " + id
        default: nil
        }
    }

    private func clear() {
        for view in row.arrangedSubviews { view.removeFromSuperview() }
        (inRow, more, moreButton, labels, buttons, menus) = ([], nil, nil, [], [], [])
    }

    private func build(_ next: EditBarDescription, _ fields: [EditBarDescription.Field], _ others: [InspectorModel.Item], _ wanted: Plan) {
        // What is being typed in a control that goes is meant.
        commitPending()
        let wasOpen = popover?.isShown == true
        clear()
        plan = wanted
        for item in next.items {
            switch item {
            case .label(_, _, let tone, _):
                let label = makeLabel("", font: .systemFont(ofSize: 12, weight: tone == "title" ? .semibold : .regular), color: tone == "error" ? .systemRed : tone == "title" ? .labelColor : .secondaryLabelColor)
                label.lineBreakMode = .byTruncatingTail
                label.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
                label.widthAnchor.constraint(lessThanOrEqualToConstant: 220).isActive = true
                labels.append(label)
                row.addArrangedSubview(label)
            case .menu(let id, _, _, _, _):
                let button = NSPopUpButton(frame: .zero, pullsDown: true)
                button.controlSize = .small
                button.widthAnchor.constraint(lessThanOrEqualToConstant: 220).isActive = true
                menus.append((id, button))
                row.addArrangedSubview(button)
            default: break
            }
        }
        for field in fields {
            let box = SettingsBox([.field(field.field)])
            guard let control = box.controls.first else { continue }
            control.layInRow()
            wire(box)
            inRow.append((field.id, control, box))
            row.addArrangedSubview(box.stack)
        }
        if !others.isEmpty {
            let box = SettingsBox(others)
            wire(box)
            box.onResize = { [weak self] in self?.fitPopover() }
            more = box
            let button = NSButton(title: fields.isEmpty ? "Settings" : "More", target: self, action: #selector(showMore(_:)))
            button.image = NSImage(systemSymbolName: "slider.horizontal.3", accessibilityDescription: nil)
            button.imagePosition = .imageLeading
            button.bezelStyle = .rounded
            button.controlSize = .small
            button.toolTip = fields.isEmpty ? nil : "More settings"
            moreButton = button
            row.addArrangedSubview(button)
        }
        for case .button(let id, let label, _, _) in next.items where id != "done" {
            let button = NSButton(title: label, target: self, action: #selector(press(_:)))
            button.bezelStyle = .rounded
            button.controlSize = .small
            button.identifier = NSUserInterfaceItemIdentifier(id)
            buttons.append((id, button))
            row.addArrangedSubview(button)
        }
        if wasOpen { if let moreButton { DispatchQueue.main.async { [weak self] in self?.showMore(moreButton) } } else { popover?.close() } }
    }
    private func wire(_ box: SettingsBox) {
        box.onCommit = { [weak self] control, value in self?.commit(control.field.target, value) }
        box.onChooseFile = { [weak self] types in await self?.onChooseFile?(types) }
        box.onResize = { [weak self] in self?.onResize?() }
    }

    private func update(_ next: EditBarDescription) {
        let fields = next.items.flatMap(\.fields), files = files()
        var texts: [(String, String?)] = []
        for item in next.items {
            switch item {
            case .label(_, let text, _, let hint): texts.append((text, hint))
            case .button(let id, _, let isEnabled, let hint):
                guard let button = buttons.first(where: { $0.id == id })?.button else { break }
                button.isEnabled = isEnabled
                button.toolTip = hint
            case .menu(let id, let label, let isEnabled, let hint, let options):
                guard let button = menus.first(where: { $0.id == id })?.button else { break }
                let menu = NSMenu()
                menu.autoenablesItems = false
                let title = NSMenuItem(title: label, action: nil, keyEquivalent: "")
                title.image = NSImage(systemSymbolName: "doc.text", accessibilityDescription: nil)
                menu.addItem(title)
                fill(menu, options, of: id)
                button.menu = menu
                button.isEnabled = isEnabled
                button.toolTip = hint
                button.setAccessibilityLabel(label)
            default: break
            }
        }
        for (label, (text, hint)) in zip(labels, texts) { (label.stringValue, label.toolTip) = (text, hint) }
        for (id, control, _) in inRow { if let field = fields.first(where: { $0.id == id }) { control.show(field.field, files: files, enabled: field.isEnabled, basis: nil) } }
        if let more {
            let inside = Set(inRow.map(\.id)), items = next.items.filter { $0.row.map { !inside.contains($0.id) } ?? !$0.settings.isEmpty }
            // Those with one line first, as they were built.
            let ordered = items.filter { $0.row != nil } + items.filter { $0.row == nil }
            more.show(.init(items: ordered.flatMap(\.settings)), files: files, enabled: ordered.flatMap(\.fields).contains(where: \.isEnabled), basis: nil)
        }
    }
    private func fill(_ menu: NSMenu, _ options: [EditBarDescription.Option], of id: String) {
        for option in options {
            if option.startsGroup { menu.addItem(.separator()) }
            let item = NSMenuItem(title: option.label, action: option.options == nil ? #selector(choose(_:)) : nil, keyEquivalent: "")
            item.target = self
            item.isEnabled = option.isEnabled
            item.toolTip = option.hint
            item.representedObject = [id, option.id]
            if let inside = option.options {
                let submenu = NSMenu()
                submenu.autoenablesItems = false
                fill(submenu, inside, of: id)
                item.submenu = submenu
            }
            menu.addItem(item)
        }
    }

    // MARK: Actions

    private func send(_ id: String, _ value: Value?) {
        guard let bar else { return }
        var payload: [String: ParameterValue] = ["itemId": .string(id), "revision": .number(Double(bar.revision))]
        if let value { payload["value"] = .string(String(decoding: JSONText.compact(value), as: UTF8.self)) }
        onAction?("item", payload)
    }
    private func commit(_ target: ParameterAddress, _ value: Value) {
        guard let field = bar?.items.flatMap(\.fields).first(where: { $0.field.target == target }) else { return }
        send(field.id, value)
    }
    /// Sends what was typed and not entered.
    func commitPending() {
        for one in inRow { one.box.commitPending() }
        more?.commitPending()
    }
    @objc private func press(_ sender: NSButton) {
        commitPending()
        if let id = sender.identifier?.rawValue { send(id, nil) }
    }
    @objc private func choose(_ sender: NSMenuItem) {
        guard let choice = sender.representedObject as? [String], choice.count == 2 else { return }
        commitPending()
        send(choice[0], .text(ExactString(choice[1])))
    }

    // MARK: The other settings

    @objc private func showMore(_ sender: NSButton) {
        if let popover, popover.isShown, popover.contentViewController?.view === more?.stack.enclosingScrollView?.superview { return popover.close() }
        guard let more, sender.window != nil else { return }
        let popover = self.popover ?? NSPopover()
        popover.behavior = .transient
        popover.delegate = self
        let scroll = NSScrollView(), document = TopView(), content = NSView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = document
        for view in [scroll, document, more.stack] { view.translatesAutoresizingMaskIntoConstraints = false }
        document.addSubview(more.stack)
        content.addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: content.topAnchor), scroll.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            document.topAnchor.constraint(equalTo: scroll.contentView.topAnchor), document.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            more.stack.topAnchor.constraint(equalTo: document.topAnchor, constant: 16), more.stack.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -16),
            more.stack.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: 16), more.stack.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -16),
        ])
        let controller = NSViewController()
        controller.view = content
        popover.contentViewController = controller
        self.popover = popover
        fitPopover()
        popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .maxY)
    }
    private static let popoverWidth: CGFloat = 280
    private func fitPopover() {
        guard let popover, let more, let content = popover.contentViewController?.view else { return }
        content.setFrameSize(NSSize(width: Self.popoverWidth, height: content.frame.height))
        content.layoutSubtreeIfNeeded()
        popover.contentSize = NSSize(width: Self.popoverWidth, height: min(more.stack.fittingSize.height + 32, 440))
    }
    func popoverWillClose(_ notification: Notification) { more?.commitPending() }

    // MARK: For checks

    var titles: [String] { menus.map { $0.button.itemTitle(at: 0) } + inRow.map { $0.control.field.label } + (moreButton.map { [$0.title] } ?? []) + buttons.map(\.button.title) }
    var controls: [FieldControl] { inRow.map(\.control) + (more?.controls ?? []) }
    func openMore() -> Bool { moreButton.map { showMore($0); return popover?.isShown == true } ?? false }
}

private final class TopView: NSView { override var isFlipped: Bool { true } }
