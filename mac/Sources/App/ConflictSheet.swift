import AppKit
import ImageFlowBookCore
import ImageFlowSync
import ImageFlowSyncSetup

/// Asks on the book's window what is to become of versions that do not join by themselves (src/SyncConflictDialog.tsx): a side for each conflict, one side for all, or both versions.
@MainActor
final class ConflictSheet: NSObject {
    private(set) var choices: ConflictChoices
    private var isNew: Bool
    private let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 540, height: 400), styleMask: [.titled], backing: .buffered, defer: true)
    private weak var parent: NSWindow?
    private var answer: CheckedContinuation<ConflictAnswer?, Never>?

    private let keepAll = NSButton(title: "Keep This Mac Everywhere", target: nil, action: nil), useOther = NSButton(title: "Use Other Mac Everywhere", target: nil, action: nil)
    private let backup = NSButton(checkboxWithTitle: "Also save a backup copy of this Mac’s version", target: nil, action: nil)
    private let versions = NSPopUpButton()
    private var rows: [(id: String, local: SideButton, remote: SideButton)] = []

    init(_ choices: ConflictChoices, isNew: Bool) {
        (self.choices, self.isNew) = (choices, isNew)
        super.init()
        for (button, action) in [(keepAll, #selector(chooseAll(_:))), (useOther, #selector(chooseAll(_:))), (backup, #selector(chooseBackup))] { (button.target, button.action) = (self, action) }
        for button in [keepAll, useOther] { button.setButtonType(.pushOnPushOff) }
        fill()
    }

    /// nil when the user cancels, or the sheet is taken down.
    func ask(on window: NSWindow) async -> ConflictAnswer? {
        parent = window
        return await withCheckedContinuation { continuation in
            answer = continuation
            window.beginSheet(sheet) { [self] _ in end(nil) }
        }
    }
    func dismiss() { end(nil) }
    private func end(_ given: ConflictAnswer?) {
        guard let answer else { return }
        self.answer = nil
        if let parent, sheet.sheetParent === parent { parent.endSheet(sheet) }
        answer.resume(returning: given)
    }

    /// The book or the remote has changed: what is chosen for a conflict that is still the same stays.
    func show(_ divergence: SyncDivergence) {
        guard divergence.id != choices.divergence.id else { return }
        isNew = isNew || !choices.decides(divergence)
        choices = choices.carried(to: divergence)
        fill()
    }

    // MARK: What is in it

    private func fill() {
        let words = ConflictWords(choices.divergence, isNew: isNew), content = NSView()
        let title = NSTextField(labelWithString: words.title), origin = NSTextField(labelWithString: words.origin), explanation = NSTextField(wrappingLabelWithString: words.explanation)
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        origin.font = .systemFont(ofSize: 11)
        explanation.font = .systemFont(ofSize: 12)
        for label in [origin, explanation] { label.textColor = .secondaryLabelColor }
        explanation.preferredMaxLayoutWidth = 500
        let heading = NSStackView(views: [title, NSView(), origin])
        heading.alignment = .firstBaseline
        var parts: [NSView] = [heading, explanation]

        if words.canMerge {
            let all = NSStackView(views: [keepAll, useOther])
            (all.distribution, all.spacing) = (.fillEqually, 6)
            parts += [all, list()]
        } else { rows = [] }

        versions.removeAllItems()
        for version in words.versions {
            // By hand: a menu leaves out a title it has already.
            let item = NSMenuItem(title: version.text, action: nil, keyEquivalent: "")
            item.representedObject = version.id
            versions.menu?.addItem(item)
        }
        if !words.versions.isEmpty {
            let row = NSStackView(views: [NSTextField(labelWithString: "Keep Both goes on with:"), versions])
            parts.append(row)
        }

        let line = NSBox()
        line.boxType = .separator
        let both = NSButton(title: "Keep Both", target: self, action: #selector(keepBoth)), cancel = NSButton(title: "Cancel", target: self, action: #selector(cancel))
        both.toolTip = "Saves this Mac’s version as a book of its own beside this one, and goes on with the other Mac’s version here."
        cancel.keyEquivalent = "\u{1b}"
        var buttons = [NSView(), cancel, both]
        parts.append(line)
        if words.canMerge {
            let merge = NSButton(title: "Merge & Sync", target: self, action: #selector(self.merge))
            merge.keyEquivalent = "\r"
            buttons = [both, NSView(), cancel, merge]
            parts.append(backup)
        } else { both.keyEquivalent = "\r" }
        parts.append(NSStackView(views: buttons))

        let all = NSStackView(views: parts)
        (all.orientation, all.alignment, all.spacing) = (.vertical, .leading, 12)
        all.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(all)
        NSLayoutConstraint.activate([
            all.topAnchor.constraint(equalTo: content.topAnchor, constant: 18), content.bottomAnchor.constraint(equalTo: all.bottomAnchor, constant: 16),
            all.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20), content.trailingAnchor.constraint(equalTo: all.trailingAnchor, constant: 20),
            content.widthAnchor.constraint(equalToConstant: 540),
        ] + parts.filter { $0 !== backup }.map { $0.widthAnchor.constraint(equalTo: all.widthAnchor) })
        sheet.contentView = content
        content.layoutSubtreeIfNeeded()
        sheet.setContentSize(content.fittingSize)
        refresh()
    }

    private func list() -> NSView {
        rows = []
        let stack = FlippedStack()
        (stack.orientation, stack.alignment, stack.spacing) = (.vertical, .leading, 8)
        stack.translatesAutoresizingMaskIntoConstraints = false
        for conflict in choices.divergence.conflicts {
            let place = NSTextField(labelWithString: conflict.location)
            place.font = .systemFont(ofSize: 12, weight: .medium)
            place.lineBreakMode = .byTruncatingTail
            place.toolTip = conflict.location
            place.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let head = NSStackView(views: [place, NSView()] + (conflict.badge.map { [BadgeLabel($0)] } ?? []))
            let local = SideButton("This Mac", conflict.localSummary, conflict, .local), remote = SideButton("Other Mac", conflict.remoteSummary, conflict, .remote)
            for button in [local, remote] { (button.target, button.action) = (self, #selector(choose(_:))) }
            // The two are one choice, also for the arrow keys: radio buttons of one view.
            let sides = NSStackView(views: [local, remote])
            (sides.distribution, sides.spacing) = (.fillEqually, 6)
            sides.setAccessibilityRole(.radioGroup)
            sides.setAccessibilityLabel(conflict.location)
            let row = RowView(head, sides)
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            rows.append((conflict.id, local, remote))
        }
        let scroll = NSScrollView()
        (scroll.documentView, scroll.hasVerticalScroller, scroll.drawsBackground, scroll.autohidesScrollers) = (stack, true, false, true)
        stack.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor).isActive = true
        // As high as the list, up to what a window of any size has room for.
        let height = scroll.heightAnchor.constraint(equalTo: stack.heightAnchor)
        height.priority = .defaultHigh
        NSLayoutConstraint.activate([height, scroll.heightAnchor.constraint(lessThanOrEqualToConstant: 330), stack.topAnchor.constraint(equalTo: scroll.contentView.topAnchor)])
        return scroll
    }
    private func refresh() {
        for row in rows {
            row.local.state = choices.sides[row.id] == .local ? .on : .off
            row.remote.state = choices.sides[row.id] == .remote ? .on : .off
        }
        keepAll.state = choices.everywhere == .local ? .on : .off
        useOther.state = choices.everywhere == .remote ? .on : .off
        backup.state = choices.keepsCopy ? .on : .off
    }

    // MARK: What the user does

    @objc private func choose(_ sender: SideButton) {
        choices.choose(sender.side, for: sender.conflict)
        refresh()
    }
    @objc private func chooseAll(_ sender: NSButton) {
        choices.choose(sender === keepAll ? .local : .remote)
        refresh()
    }
    @objc private func chooseBackup() { choices.keepsCopy = backup.state == .on }
    @objc private func merge() { end(.merge(choices)) }
    @objc private func keepBoth() { end(.keepBoth(goingOnWith: versions.selectedItem?.representedObject as? String)) }
    @objc private func cancel() { end(nil) }
}

/// One side of a conflict: whose it is, and what it has.
private final class SideButton: NSButton {
    let conflict: String, side: MergeSide
    private let whose: String, value: String

    init(_ whose: String, _ value: String, _ conflict: MergeConflict, _ side: MergeSide) {
        (self.whose, self.value, self.conflict, self.side) = (whose, value, conflict.id, side)
        super.init(frame: .zero)
        setButtonType(.radio)
        title = whose + ": " + value
        toolTip = value
        heightAnchor.constraint(equalToConstant: 44).isActive = true
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var state: NSControl.StateValue { didSet { needsDisplay = true } }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 44) }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill() }
    override func draw(_ dirtyRect: NSRect) {
        let isOn = state == .on, box = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 6, yRadius: 6)
        (isOn ? NSColor.controlAccentColor.withAlphaComponent(0.14) : NSColor.textBackgroundColor).setFill()
        box.fill()
        (isOn ? NSColor.controlAccentColor : NSColor.separatorColor).setStroke()
        box.lineWidth = isOn ? 2 : 1
        box.stroke()
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let small: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 10, weight: .semibold), .foregroundColor: isOn ? NSColor.controlAccentColor : NSColor.secondaryLabelColor, .paragraphStyle: style]
        let large: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.labelColor, .paragraphStyle: style]
        let width = bounds.width - 20
        whose.uppercased().draw(with: NSRect(x: 10, y: isFlipped ? 7 : bounds.height - 20, width: width, height: 13), options: .usesLineFragmentOrigin, attributes: small)
        // One line, whatever is in the text.
        value.replacingOccurrences(of: "\n", with: " ").draw(with: NSRect(x: 10, y: isFlipped ? 22 : 6, width: width, height: 16), options: .usesLineFragmentOrigin, attributes: large)
    }
}

/// What kind of a conflict it is, or how a book stands: a word on a grey ground.
private final class BadgeLabel: NSTextField {
    convenience init(_ text: String) {
        self.init(labelWithString: text)
        font = .systemFont(ofSize: 10, weight: .medium)
        textColor = .secondaryLabelColor
        setContentHuggingPriority(.required, for: .horizontal)
    }
    override var intrinsicContentSize: NSSize {
        let size = super.intrinsicContentSize
        return NSSize(width: size.width + 12, height: size.height + 2)
    }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.quaternaryLabelColor.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 4, yRadius: 4).fill()
        (stringValue as NSString).draw(at: NSPoint(x: 6, y: 1), withAttributes: [.font: font!, .foregroundColor: textColor!])
    }
}

private final class FlippedStack: NSStackView { override var isFlipped: Bool { true } }

/// The ground of one conflict.
private final class RowView: NSView {
    init(_ views: NSView...) {
        super.init(frame: .zero)
        let stack = NSStackView(views: views)
        (stack.orientation, stack.alignment, stack.spacing) = (.vertical, .leading, 6)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 10), bottomAnchor.constraint(equalTo: stack.bottomAnchor, constant: 10),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12), trailingAnchor.constraint(equalTo: stack.trailingAnchor, constant: 12),
        ] + views.map { $0.widthAnchor.constraint(equalTo: stack.widthAnchor) })
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) {
        let box = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 8, yRadius: 8)
        NSColor.controlBackgroundColor.withAlphaComponent(0.5).setFill()
        box.fill()
        NSColor.separatorColor.setStroke()
        box.stroke()
    }
}
