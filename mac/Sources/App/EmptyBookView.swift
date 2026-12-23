import AppKit
import ImageFlowEditing

/// What a book without spreads shows (the editor's `EmptyBook`): the template's opening spreads as one choice, and a menu of the layouts that can start a book.
/// In the middle of the canvas, or as a card below the cover if there is one.
@MainActor
final class EmptyBookView: NSView {
    var onOpening: (() -> Void)?
    var onLayout: ((Int) -> Void)?
    /// Follows whether the window takes edits; the choices stay in place meanwhile.
    var isEnabled = true { didSet { for control in [opening, layouts] { control.isEnabled = isEnabled } } }

    private let title = NSTextField(labelWithString: "This book has no spreads yet")
    private let opening = NSButton(title: "", target: nil, action: nil)
    private let layouts = NSPopUpButton(frame: .zero, pullsDown: true)
    private let problem = NSTextField(wrappingLabelWithString: "")
    private var centred: NSLayoutConstraint?, below: NSLayoutConstraint?
    private var isCard = false

    /// For the checks.
    var choices: [String] { isHidden ? [] : (opening.isHidden ? [] : [opening.title]) + (layouts.isHidden ? [] : layouts.itemTitles.dropFirst()) }
    var text: String { isHidden ? "" : [title.stringValue, problem.isHidden ? "" : problem.stringValue].filter { !$0.isEmpty }.joined(separator: " ") }
    func press(_ choice: String) -> Bool {
        guard isEnabled, choices.contains(choice) else { return false }
        if !opening.isHidden, choice == opening.title { opening.performClick(nil) } else {
            layouts.selectItem(withTitle: choice)
            layoutChosen()
        }
        return true
    }

    init() {
        super.init(frame: .zero)
        isHidden = true
        wantsLayer = true
        layer?.cornerRadius = 10
        setAccessibilityIdentifier("empty-book")
        title.font = .systemFont(ofSize: 20, weight: .medium)
        opening.bezelStyle = .rounded
        opening.controlSize = .large
        opening.keyEquivalent = "\r"
        opening.target = self
        opening.action = #selector(openingPressed)
        layouts.controlSize = .large
        layouts.target = self
        layouts.action = #selector(layoutChosen)
        problem.alignment = .center
        problem.textColor = .secondaryLabelColor
        let stack = NSStackView(views: [title, opening, layouts, problem])
        stack.orientation = .vertical
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 24, bottom: 18, right: 24)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor), stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor), stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            problem.widthAnchor.constraint(lessThanOrEqualToConstant: 420),
        ])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func place(over canvas: NSView, in column: NSView) {
        translatesAutoresizingMaskIntoConstraints = false
        column.addSubview(self, positioned: .above, relativeTo: canvas)
        centred = centerYAnchor.constraint(equalTo: canvas.centerYAnchor)
        below = bottomAnchor.constraint(equalTo: canvas.bottomAnchor, constant: -20)
        NSLayoutConstraint.activate([
            centerXAnchor.constraint(equalTo: canvas.centerXAnchor), centred!,
            leadingAnchor.constraint(greaterThanOrEqualTo: canvas.leadingAnchor, constant: 12),
        ])
    }

    /// Hidden without choices, unless there is a problem to tell of.
    func show(_ choices: FirstSpreads?, problem reason: String? = nil, belowCover: Bool = false) {
        isHidden = choices == nil && reason == nil
        guard !isHidden else { return }
        let count = choices?.opening.count ?? 0, first = choices?.layouts ?? []
        opening.isHidden = count == 0
        opening.title = count == 1 ? "Add the Opening Spread" : "Add the \(count) Opening Spreads"
        layouts.isHidden = first.isEmpty
        layouts.removeAllItems()
        layouts.addItem(withTitle: "Start with a Layout")
        // Not `addItems(withTitles:)`, which leaves out a second layout of the same name.
        for choice in first { layouts.menu?.addItem(withTitle: choice.label, action: nil, keyEquivalent: "") }
        problem.stringValue = reason ?? "This template has no layout that can start a book."
        problem.isHidden = reason == nil && !first.isEmpty
        (belowCover ? centred : below)?.isActive = false
        (belowCover ? below : centred)?.isActive = true
        isCard = belowCover
        updateColors()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }
    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = isCard ? NSColor.windowBackgroundColor.withAlphaComponent(0.96).cgColor : nil
        }
    }

    @objc private func openingPressed() { onOpening?() }
    @objc private func layoutChosen() {
        guard layouts.indexOfSelectedItem > 0 else { return }
        onLayout?(layouts.indexOfSelectedItem - 1)
    }
}
