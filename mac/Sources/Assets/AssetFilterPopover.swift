import AppKit

// The Filter control's popover (C-8): placement, the Source pills and one section per mark the photos'
// providers declare, with Clear Filters at the bottom and no Done button — the Electron strip's
// `.photo-filter-popover` (src/PhotoFilter.tsx). The popover is no menu: it stays open while filters are
// combined, and every control runs the strip's own filter change, so the list behind it filters live.

/// The Filter popover, owned by the strip and rebuilt from its state on each open. While it is open, a
/// chip removed outside reaches it through `refresh`, so its controls never disagree with the filter.
@MainActor
final class AssetFilterPopover: NSPopover {
    /// What a control changed the filter to; the strip relists and refreshes the chips.
    var onFilter: ((AssetFilter) -> Void)?

    private var kind: AssetKind = .photo
    private var filter = AssetFilter.all
    private var sources: [String] = []
    private var showsSources = false
    private var showsRating = false
    private var showsFlag = false
    private var showsColors = false
    private var showsFavorites = false

    private var placementControl: NSSegmentedControl?
    private var sourceButtons: [NSButton] = []
    private var starButtons: [NSButton] = []
    private var flagControl: NSSegmentedControl?
    private var colorButtons: [NSButton] = []
    private var favoritesButton: NSButton?
    private var clearButton: NSButton?
    private var ratingRestLabel: NSTextField?

    override init() {
        super.init()
        behavior = .transient
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - Building the popover for the strip's tab

    /// Rebuilds the popover's content for the tab: which sections show and every control's state. Called
    /// on each open, so the popover always reads the book as it is.
    func configure(kind: AssetKind, filter: AssetFilter, sources: [String], declared: (String) -> Bool) {
        self.kind = kind
        self.filter = filter
        self.sources = sources
        showsSources = sources.count > 1
        showsRating = kind == .photo && (declared("stars") || filter.minRating > 0)
        showsFlag = kind == .photo && (declared("flag") || filter.flag != .any)
        showsColors = kind == .photo && (declared("color") || !filter.colors.isEmpty)
        showsFavorites = kind == .photo && (declared("heart") || filter.favoritesOnly)

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 0, bottom: 12, right: 0)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let noun = kind.nounPlural.capitalized

        // Placement: a segmented choice of one value (PhotoFilter.tsx `Choice`).
        let placement = NSSegmentedControl(labels: ["All \(noun)", "Unused", "Used"],
                                            trackingMode: .selectOne, target: self,
                                            action: #selector(placementChanged))
        placement.segmentStyle = .texturedRounded
        placement.controlSize = .small
        placement.selectedSegment = [AssetFilter.Placement.all, .unused, .placed].firstIndex(of: filter.placement) ?? 0
        placementControl = placement
        stack.addArrangedSubview(sectionStack("Placement", [placement]))

        // Source pills from two sources on, as the Electron popover shows only those present.
        if showsSources {
            let pills = NSStackView()
            pills.orientation = .horizontal
            pills.spacing = 6
            sourceButtons = sources.enumerated().map { index, source in
                let button = NSButton(title: AssetFilter.sourceTitle(source), target: self, action: #selector(sourcePressed))
                button.controlSize = .small
                button.bezelStyle = .recessed
                button.image = AssetSourceBadge.image(for: source)
                button.imagePosition = .imageLeading
                button.setButtonType(.pushOnPushOff)
                button.state = filter.sources.contains(source) ? .on : .off
                button.tag = index
                button.translatesAutoresizingMaskIntoConstraints = false
                pills.addArrangedSubview(button)
                return button
            }
            stack.addArrangedSubview(sectionStack("Source", [pills]))
        } else {
            sourceButtons = []
        }

        // Rating: a star a click sets as the minimum, the same star again any rating (clickStar).
        if showsRating {
            let stars = NSStackView()
            stars.orientation = .horizontal
            stars.spacing = 2
            starButtons = (1...5).map { value in
                let button = NSButton(title: "★", target: self, action: #selector(starPressed))
                button.controlSize = .small
                button.font = NSFont.systemFont(ofSize: 13, weight: .regular)
                button.isBordered = false
                button.setButtonType(.momentaryChange)
                button.tag = value
                let text = value == 1 ? "1 Star or More" : "\(value) Stars or More"
                button.toolTip = text + " · click again for any rating"
                button.setAccessibilityLabel(text)
                setStar(button, value: value)
                button.translatesAutoresizingMaskIntoConstraints = false
                stars.addArrangedSubview(button)
                return button
            }
            let rest = NSTextField(labelWithString: filter.minRating == 0 ? "Any rating" : "")
            rest.font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
            rest.textColor = .tertiaryLabelColor
            rest.translatesAutoresizingMaskIntoConstraints = false
            stars.addArrangedSubview(rest)
            ratingRestLabel = rest
            stack.addArrangedSubview(sectionStack("Rating", [stars]))
        } else {
            starButtons = []
            ratingRestLabel = nil
        }

        // Flag: one choice of Any, Picked, Not Rejected or Rejected.
        if showsFlag {
            let flag = NSSegmentedControl(labels: ["Any", "Picked", "Not Rejected", "Rejected"],
                                           trackingMode: .selectOne, target: self, action: #selector(flagChanged))
            flag.segmentStyle = .texturedRounded
            flag.controlSize = .small
            flag.selectedSegment = [AssetFilter.Flag.any, .picked, .notRejected, .rejected].firstIndex(of: filter.flag) ?? 0
            flagControl = flag
            stack.addArrangedSubview(sectionStack("Flag", [flag]))
        } else {
            flagControl = nil
        }

        // Color Label: one swatch per Lightroom colour, a pressed one ringed (toggleColor).
        if showsColors {
            let swatches = NSStackView()
            swatches.orientation = .horizontal
            swatches.spacing = 4
            colorButtons = AssetColorLabel.allCases.enumerated().map { index, label in
                let button = NSButton(title: "", target: self, action: #selector(colorPressed))
                button.controlSize = .small
                button.isBordered = false
                button.setButtonType(.momentaryChange)
                button.image = swatchImage(for: label, ringed: filter.colors.contains(label))
                button.toolTip = "\(label.title) label"
                button.setAccessibilityLabel("\(label.title) label")
                button.tag = index
                NSLayoutConstraint.activate([
                    button.widthAnchor.constraint(equalToConstant: 20),
                    button.heightAnchor.constraint(equalToConstant: 20)
                ])
                button.translatesAutoresizingMaskIntoConstraints = false
                swatches.addArrangedSubview(button)
                return button
            }
            stack.addArrangedSubview(sectionStack("Color Label", [swatches]))
        } else {
            colorButtons = []
        }

        // Favorites only, the heart Apple Photos reports (setProperty).
        if showsFavorites {
            let favorites = NSButton(checkboxWithTitle: "Favorites Only", target: self, action: #selector(favoritesChanged))
            favorites.controlSize = .small
            favorites.state = filter.favoritesOnly ? .on : .off
            favoritesButton = favorites
            stack.addArrangedSubview(favorites)
        } else {
            favoritesButton = nil
        }

        // Clear Filters at the bottom, no Done button (C-8).
        let clear = NSButton(title: "Clear Filters", target: self, action: #selector(clearPressed))
        clear.controlSize = .small
        clear.bezelStyle = .push
        clear.isEnabled = filter.isActive
        clearButton = clear
        let footer = NSStackView(views: [clear])
        footer.orientation = .horizontal
        footer.alignment = .centerX
        stack.addArrangedSubview(footer)

        // Opaque, like the book check: the glass popover let the photos behind it show through the controls.
        let content = OpaquePopoverBackgroundView(frame: NSRect(x: 0, y: 0, width: 292, height: 100))
        content.addSubview(stack)
        // The margins at the sides are constraints: a row wider than the others runs over a stack's own insets.
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor)
        ])
        contentViewController = NSViewController()
        contentViewController?.view = content
        contentViewController?.view.layoutSubtreeIfNeeded()
        let fitting = content.fittingSize
        // Four sources with their names are wider than the rest.
        contentSize = NSSize(width: max(292, ceil(fitting.width)), height: ceil(fitting.height))
        setAccessibilityLabel("Filter \(kind.nounPlural)")
    }

    /// One popover section: a small heading above its controls.
    private func sectionStack(_ title: String, _ controls: [NSView]) -> NSStackView {
        let heading = NSTextField(labelWithString: title)
        heading.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        heading.textColor = .secondaryLabelColor
        let stack = NSStackView(views: [heading] + controls)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        return stack
    }

    /// Refreshes every control from `filter`, as a chip outside changed it while the popover was open.
    func refresh(_ filter: AssetFilter) {
        self.filter = filter
        if let placement = placementControl {
            placement.selectedSegment = [AssetFilter.Placement.all, .unused, .placed].firstIndex(of: filter.placement) ?? 0
        }
        for button in sourceButtons where sources.indices.contains(button.tag) {
            button.state = filter.sources.contains(sources[button.tag]) ? .on : .off
        }
        for button in starButtons { setStar(button, value: button.tag) }
        if let flag = flagControl {
            flag.selectedSegment = [AssetFilter.Flag.any, .picked, .notRejected, .rejected].firstIndex(of: filter.flag) ?? 0
        }
        for button in colorButtons {
            let label = AssetColorLabel.allCases.indices.contains(button.tag) ? AssetColorLabel.allCases[button.tag] : .red
            button.image = swatchImage(for: label, ringed: filter.colors.contains(label))
        }
        favoritesButton?.state = filter.favoritesOnly ? .on : .off
        clearButton?.isEnabled = filter.isActive
    }

    private func setStar(_ button: NSButton, value: Int) {
        let filled = value <= filter.minRating
        let current = value == filter.minRating
        let color: NSColor = current ? .controlAccentColor : filled ? .systemYellow : .secondaryLabelColor
        let configuration = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
            .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
        button.image = NSImage(systemSymbolName: filled ? "star.fill" : "star", accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration)
        button.contentTintColor = color
    }

    private func swatchImage(for label: AssetColorLabel, ringed: Bool) -> NSImage {
        let color = assetLabelColor(label)
        return NSImage(size: NSSize(width: 20, height: 20), flipped: false) { rect in
            color.setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 5.5, dy: 5.5)).fill()
            if ringed {
                color.setStroke()
                let ring = NSBezierPath(ovalIn: rect.insetBy(dx: 2, dy: 2))
                ring.lineWidth = 1.5
                ring.stroke()
            }
            return true
        }
    }

    // MARK: - Actions, each one change of the filter

    @objc private func placementChanged() {
        let placement: AssetFilter.Placement = placementControl?.selectedSegment == 1 ? .unused
            : placementControl?.selectedSegment == 2 ? .placed : .all
        apply { $0.placement = placement }
    }

    @objc private func sourcePressed(_ sender: NSButton) {
        let source = sources.indices.contains(sender.tag) ? sources[sender.tag] : ""
        apply { $0.sources.formSymmetricDifference([source]) }
    }

    @objc private func starPressed(_ sender: NSButton) {
        let stars = sender.tag
        apply { $0.minRating = $0.minRating == stars ? 0 : stars }
    }

    @objc private func flagChanged() {
        let flags: [AssetFilter.Flag] = [.any, .picked, .notRejected, .rejected]
        let index = flagControl?.selectedSegment ?? 0
        apply { $0.flag = flags.indices.contains(index) ? flags[index] : .any }
    }

    @objc private func colorPressed(_ sender: NSButton) {
        let label = AssetColorLabel.allCases.indices.contains(sender.tag) ? AssetColorLabel.allCases[sender.tag] : .red
        apply { $0.colors.formSymmetricDifference([label]) }
    }

    @objc private func favoritesChanged() {
        apply { $0.favoritesOnly.toggle() }
    }

    @objc private func clearPressed() {
        onFilter?(.all)
    }

    private func apply(_ change: (inout AssetFilter) -> Void) {
        var filter = self.filter
        change(&filter)
        onFilter?(filter)
    }

    // MARK: - For checks and shots

    /// Every control's title in popover order, a state-checked one with a leading "✓ ", a disabled one in
    /// brackets — what a check reads back, and what `choose(titled:)` runs.
    func controlTitles() -> [String] {
        var titles: [String] = []
        let all = "All \(kind.nounPlural.capitalized)"
        titles.append((filter.placement == .all ? "✓ " : "") + all)
        titles.append((filter.placement == .unused ? "✓ " : "") + "Unused")
        titles.append((filter.placement == .placed ? "✓ " : "") + "Used")
        if showsSources {
            for (index, source) in sources.enumerated() where index < sourceButtons.count {
                titles.append((sourceButtons[index].state == .on ? "✓ " : "") + AssetFilter.sourceTitle(source))
            }
        }
        if showsRating {
            titles.append("Rating")
            for stars in 1...5 {
                let text = stars == 1 ? "1 Star or More" : "\(stars) Stars or More"
                titles.append((filter.minRating == stars ? "✓ " : "") + text)
            }
        }
        if showsFlag {
            titles.append("Flag")
            let flags: [AssetFilter.Flag] = [.any, .picked, .notRejected, .rejected]
            for (index, name) in ["Any", "Picked", "Not Rejected", "Rejected"].enumerated() {
                titles.append((filter.flag == flags[index] ? "✓ " : "") + name)
            }
        }
        if showsColors {
            titles.append("Color Label")
            for label in AssetColorLabel.allCases {
                titles.append((filter.colors.contains(label) ? "✓ " : "") + "\(label.title) Label")
            }
        }
        if showsFavorites {
            titles.append((favoritesButton?.state == .on ? "✓ " : "") + "Favorites Only")
        }
        titles.append((clearButton?.isEnabled ?? false) ? "Clear Filters" : "[Clear Filters]")
        return titles
    }

    /// Runs the control whose title `controlTitles` lists, as a click on it would.
    func choose(titled wanted: String) -> Bool {
        let title = wanted.hasPrefix("✓ ") ? String(wanted.dropFirst(2)) : wanted
        let noun = kind.nounPlural.capitalized
        if title == "All \(noun)" { apply { $0.placement = .all }; return true }
        if title == "Unused" { apply { $0.placement = .unused }; return true }
        if title == "Used" { apply { $0.placement = .placed }; return true }
        if let index = sources.firstIndex(where: { AssetFilter.sourceTitle($0) == title }) {
            apply { $0.sources.formSymmetricDifference([sources[index]]) }
            return true
        }
        if let stars = Int(title.prefix(1)), title.contains("Star") {
            apply { $0.minRating = $0.minRating == stars ? 0 : stars }
            return true
        }
        if let index = ["Any", "Picked", "Not Rejected", "Rejected"].firstIndex(of: title) {
            let flags: [AssetFilter.Flag] = [.any, .picked, .notRejected, .rejected]
            apply { $0.flag = flags[index] }
            return true
        }
        if let label = AssetColorLabel.allCases.first(where: { title == "\($0.title) Label" }) {
            apply { $0.colors.formSymmetricDifference([label]) }
            return true
        }
        if title == "Favorites Only" { apply { $0.favoritesOnly.toggle() }; return true }
        if title == "Clear Filters" { onFilter?(.all); return true }
        return false
    }
}
