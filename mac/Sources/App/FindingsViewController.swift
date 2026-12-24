import AppKit

/// The book check's findings in a popover: each finding with its places, and a click on a place goes to its spread
/// (src/BookCheck.tsx's panel, without the grouping rows). The popover has its own opaque background so the
/// window's text never shows through the glass, and ‹ › step through every place in the findings, showing each
/// one on the canvas.
@MainActor
final class FindingsViewController: NSViewController {
    private let findings: [CheckFinding]
    /// Called with a place and whether the popover should close before going there: the per-place links close it; the
    /// ‹ › stepper keeps it open so the next finding can be visited without opening the popover again.
    private let go: (FindingPlace, Bool) -> Void
    private static let width: CGFloat = 400
    /// The places a finding lists before the rest hide behind a count, as the Electron panel's `shownPlaces`.
    private static let shownPlaces = 6
    /// The findings the popover lists. A book with hundreds of unreadable pictures has over a thousand, and laying
    /// that many rows out froze the app for minutes; the ‹ › stepper still visits every one.
    private static let shownFindings = 50
    private var placeButtons: [(button: NSButton, place: FindingPlace)] = []
    /// Every place of every finding, in the order the popover lists them; a finding without places is one stop
    /// of its own (there is nowhere to go on the canvas for it).
    private var stops: [(finding: CheckFinding, place: FindingPlace?)] = []
    private var currentIndex = -1
    private let previousButton = NSButton(title: "‹", target: nil, action: nil)
    private let nextButton = NSButton(title: "›", target: nil, action: nil)
    private let positionLabel = NSTextField(labelWithString: "")

    init(findings: [CheckFinding], go: @escaping (FindingPlace, Bool) -> Void) {
        self.findings = findings
        self.go = go
        super.init(nibName: nil, bundle: nil)
        for finding in findings {
            if finding.places.isEmpty {
                stops.append((finding, nil))
            } else {
                for place in finding.places { stops.append((finding, place)) }
            }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func label(_ text: String, size: CGFloat, color: NSColor = .labelColor, weight: NSFont.Weight = .regular, width: CGFloat) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: text)
        field.font = .systemFont(ofSize: size, weight: weight)
        field.textColor = color
        field.translatesAutoresizingMaskIntoConstraints = false
        field.preferredMaxLayoutWidth = width
        field.widthAnchor.constraint(equalToConstant: width).isActive = true
        return field
    }

    private func configureStepButton(_ button: NSButton, title: String, label: String) {
        button.title = title
        button.target = self
        button.bezelStyle = .rounded
        button.controlSize = .small
        button.font = .systemFont(ofSize: 13, weight: .medium)
        button.setAccessibilityLabel(label)
        button.toolTip = label
        button.translatesAutoresizingMaskIntoConstraints = false
        button.widthAnchor.constraint(equalToConstant: 24).isActive = true
        button.heightAnchor.constraint(equalToConstant: 22).isActive = true
    }

    override func loadView() {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 14, bottom: 14, right: 14)
        let inner = Self.width - 28
        let errors = findings.filter { $0.severity == "error" }.reduce(0) { $0 + $1.count }
        let warnings = findings.filter { $0.severity == "warning" }.reduce(0) { $0 + $1.count }
        let summary = findings.isEmpty ? "No issues" : [errors > 0 ? "\(errors) error\(errors == 1 ? "" : "s")" : nil,
                                                      warnings > 0 ? "\(warnings) warning\(warnings == 1 ? "" : "s")" : nil]
            .compactMap { $0 }.joined(separator: " · ")

        // Header: title, the ‹ › stepper (each finding's places, in order) and its position.
        configureStepButton(previousButton, title: "‹", label: "Previous finding")
        configureStepButton(nextButton, title: "›", label: "Next finding")
        previousButton.target = self
        previousButton.action = #selector(previousFinding)
        nextButton.target = self
        nextButton.action = #selector(nextFinding)
        positionLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        positionLabel.textColor = .secondaryLabelColor
        positionLabel.alignment = .center
        positionLabel.translatesAutoresizingMaskIntoConstraints = false
        positionLabel.widthAnchor.constraint(equalToConstant: 38).isActive = true
        let titleLabel = NSTextField(labelWithString: "Book check")
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let header = NSStackView(views: [titleLabel, spacer, previousButton, positionLabel, nextButton])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 4
        header.translatesAutoresizingMaskIntoConstraints = false
        header.widthAnchor.constraint(equalToConstant: inner).isActive = true
        stack.addArrangedSubview(header)
        stack.addArrangedSubview(label(summary, size: 11, color: .secondaryLabelColor, width: inner))
        if findings.isEmpty {
            stack.addArrangedSubview(label("Nothing to fix: the book is ready to export.", size: 12, width: inner))
        }
        for finding in findings.prefix(Self.shownFindings) {
            let group = NSStackView()
            group.orientation = .vertical
            group.alignment = .leading
            group.spacing = 3
            let head = NSStackView()
            head.orientation = .horizontal
            head.alignment = .firstBaseline
            head.spacing = 6
            let isError = finding.severity == "error"
            let icon = NSImageView(image: NSImage(systemSymbolName: isError ? "xmark.octagon.fill" : "exclamationmark.triangle.fill",
                                                  accessibilityDescription: isError ? "Error" : "Warning") ?? NSImage())
            icon.contentTintColor = isError ? .systemRed : .systemOrange
            icon.setContentHuggingPriority(.required, for: .horizontal)
            head.addArrangedSubview(icon)
            head.addArrangedSubview(label(finding.message, size: 12, weight: .medium, width: inner - 22))
            group.addArrangedSubview(head)
            for text in [finding.fileText, finding.suggestion].compactMap({ $0 }) where !text.isEmpty {
                let note = label(text, size: 11, color: .secondaryLabelColor, width: inner - 22)
                let row = NSStackView(views: [note])
                row.edgeInsets = NSEdgeInsets(top: 0, left: 22, bottom: 0, right: 0)
                group.addArrangedSubview(row)
            }
            let places = finding.places.filter { !$0.text.isEmpty }
            for place in places.prefix(Self.shownPlaces) {
                let button = NSButton(title: place.text, target: self, action: #selector(placeClicked(_:)))
                button.isBordered = false
                button.alignment = .left
                button.font = .systemFont(ofSize: 11)
                button.contentTintColor = .linkColor
                button.lineBreakMode = .byTruncatingTail
                placeButtons.append((button, place))
                let row = NSStackView(views: [button])
                row.edgeInsets = NSEdgeInsets(top: 0, left: 22, bottom: 0, right: 0)
                group.addArrangedSubview(row)
            }
            if places.count > Self.shownPlaces {
                let more = label("and \(places.count - Self.shownPlaces) more places", size: 11, color: .secondaryLabelColor, width: inner - 22)
                let row = NSStackView(views: [more])
                row.edgeInsets = NSEdgeInsets(top: 0, left: 22, bottom: 0, right: 0)
                group.addArrangedSubview(row)
            }
            stack.addArrangedSubview(group)
        }
        if findings.count > Self.shownFindings {
            stack.addArrangedSubview(label("and \(findings.count - Self.shownFindings) more findings; step through all of them with ‹ ›.",
                                           size: 11, color: .secondaryLabelColor, width: inner))
        }
        stack.layoutSubtreeIfNeeded()
        let height = min(max(stack.fittingSize.height, 60), 420)
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: Self.width, height: height))
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false
        let document = FlippedView(frame: NSRect(x: 0, y: 0, width: Self.width, height: stack.fittingSize.height))
        stack.frame = document.bounds
        document.addSubview(stack)
        scroll.documentView = document
        // Opaque popover body: the glass NSPopover background would let the inspector and canvas text show through.
        let background = OpaquePopoverBackgroundView(frame: NSRect(x: 0, y: 0, width: Self.width, height: height))
        scroll.translatesAutoresizingMaskIntoConstraints = false
        background.addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: background.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: background.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: background.trailingAnchor),
        ])
        view = background
        preferredContentSize = NSSize(width: Self.width, height: height)
        updateNavigation()
    }

    private func updateNavigation() {
        previousButton.isEnabled = !stops.isEmpty && currentIndex != 0
        nextButton.isEnabled = !stops.isEmpty && currentIndex != stops.count - 1
        positionLabel.stringValue = currentIndex >= 0 && !stops.isEmpty ? "\(currentIndex + 1) of \(stops.count)" : ""
    }

    private func step(by offset: Int) {
        guard !stops.isEmpty else { return }
        let next: Int
        if currentIndex < 0 {
            next = offset >= 0 ? 0 : stops.count - 1
        } else {
            next = min(max(currentIndex + (offset >= 0 ? 1 : -1), 0), stops.count - 1)
        }
        guard next != currentIndex else { return }
        currentIndex = next
        updateNavigation()
        if let place = stops[next].place { go(place, false) }
    }

    @objc private func previousFinding() { step(by: -1) }
    @objc private func nextFinding() { step(by: 1) }

    @objc private func placeClicked(_ sender: NSButton) {
        guard let entry = placeButtons.first(where: { $0.button === sender }) else { return }
        go(entry.place, true)
    }

    /// The row-button titles, for the test control.
    var placeTitles: [String] { placeButtons.map(\.place.text) }
    /// The stepper's position text, for the test control.
    var positionText: String { positionLabel.stringValue }
    /// How many places the stepper visits, for the test control.
    var stepCount: Int { stops.count }

    /// Clicks the first listed place, as a checks' stand-in for a pointer.
    func clickFirstPlace() { placeButtons.first.map { placeClicked($0.button) } }
    /// Clicks ‹ or ›, as a checks' stand-in for a pointer.
    func clickStep(forward: Bool) {
        if forward { nextFinding() } else { previousFinding() }
    }
}

private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}
