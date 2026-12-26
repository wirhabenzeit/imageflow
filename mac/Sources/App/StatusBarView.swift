import AppKit
import ImageFlowSyncSetup

/// The window's bottom bar, the Electron app's status bar (`<footer className="status-bar">`, src/App.tsx) as a
/// native bar across the bottom of the window, beside the sidebar: the toggle of the asset panel that opens above it, the status line with a spinner while work runs — or, while the print export
/// renders, its stage with a progress bar, count and a Cancel button (src/TaskStatus.tsx) — and at the trailing
/// edge the book check's badge, the selected spread's position and the notice of where edits go.
///
/// Transitions the window controller already names land through `refreshState(from:)`, which every report
/// calls. Work can also begin and end quietly (a preview pass), so the bar keeps taking a quarter-second
/// look at the book on its own, and the spinner follows those without each step having to be named.
@MainActor
final class StatusBarView: NSView {
    /// The bar's height.
    static let barHeight: CGFloat = 26

    /// The status text. The window controller's `report` writes it and the test control reads it back.
    let statusField = NSTextField(labelWithString: "Starting the editor…")
    /// The selected spread's position, as "Spread 3 of 17".
    private let positionField = NSTextField(labelWithString: "")
    /// The quiet notice at the trailing edge.
    private let noticeField = NSTextField(labelWithString: "Temporary copy of the starter book")

    /// Shows and hides the asset panel, at the same place whether that is open or not. Its modes are in the menu of a right click.
    private let assetsButton = NSButton(title: "Assets", target: nil, action: nil)
    private let backgroundView = NSBox()
    private let topBorder = NSBox()
    private let spinner = NSProgressIndicator()
    private let taskBar = NSProgressIndicator()
    private let taskCount = NSTextField(labelWithString: "")
    private let cancelButton = NSButton()
    private let badge = NSButton()
    /// How the book syncs; hidden for one that does not. With the progress of its originals beside it.
    private let syncButton = NSButton(), syncSpinner = NSProgressIndicator()
    private let transferField = NSTextField(labelWithString: ""), transferCancel = NSButton()
    private var popover: NSPopover?
    /// The book the poll re-reads; set when the bar is pinned into its window.
    private weak var book: BookWindowController?
    /// The text of the last report, shown whenever no task is.
    private var reported = "Starting the editor…"
    private var taskText: String?
    /// What the user has to know as long as it is so: it stands in front of every report.
    var problem: String? { didSet { showText() } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configure()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func small(_ field: NSTextField, secondary: Bool) {
        field.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        if secondary { field.textColor = .secondaryLabelColor }
        field.lineBreakMode = .byTruncatingTail
        field.cell?.wraps = false
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.translatesAutoresizingMaskIntoConstraints = false
    }

    private func configure() {
        backgroundView.translatesAutoresizingMaskIntoConstraints = false
        // As the toolbar at the other end of the window.
        (backgroundView.boxType, backgroundView.borderWidth, backgroundView.cornerRadius, backgroundView.fillColor) = (.custom, 0, 0, .windowBackgroundColor)
        addSubview(backgroundView)

        topBorder.translatesAutoresizingMaskIntoConstraints = false
        topBorder.boxType = .separator
        addSubview(topBorder)

        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false

        taskBar.style = .bar
        taskBar.controlSize = .small
        taskBar.isIndeterminate = true
        taskBar.translatesAutoresizingMaskIntoConstraints = false
        taskBar.widthAnchor.constraint(equalToConstant: 90).isActive = true

        small(statusField, secondary: false)
        small(taskCount, secondary: true)
        taskCount.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        taskCount.setContentCompressionResistancePriority(.required, for: .horizontal)

        cancelButton.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Cancel")
        cancelButton.isBordered = false
        cancelButton.imagePosition = .imageOnly
        cancelButton.contentTintColor = .secondaryLabelColor
        cancelButton.toolTip = "Cancel export"
        cancelButton.target = self
        cancelButton.action = #selector(cancelTask)

        assetsButton.image = NSImage(systemSymbolName: "rectangle.bottomthird.inset.filled", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .regular))
        assetsButton.imagePosition = .imageLeading
        assetsButton.isBordered = false
        assetsButton.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        assetsButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        let separator = NSBox()
        separator.boxType = .separator
        // The longer side decides which way the line goes.
        separator.widthAnchor.constraint(equalToConstant: 1).isActive = true
        separator.heightAnchor.constraint(equalToConstant: 14).isActive = true

        let leading = NSStackView(views: [assetsButton, separator, spinner, taskBar, taskCount, statusField, cancelButton])
        leading.orientation = .horizontal
        leading.spacing = 6
        for view in [assetsButton, separator] { leading.setCustomSpacing(10, after: view) }
        leading.translatesAutoresizingMaskIntoConstraints = false
        addSubview(leading)

        small(positionField, secondary: true)
        positionField.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        small(noticeField, secondary: true)

        badge.isBordered = false
        badge.imagePosition = .imageLeading
        badge.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        badge.target = self
        badge.action = #selector(showFindings)
        badge.isHidden = true
        badge.setContentCompressionResistancePriority(.required, for: .horizontal)

        syncButton.isBordered = false
        syncButton.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        syncButton.target = self
        syncButton.action = #selector(clickSync)
        syncButton.menu = syncMenu()
        syncButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        syncSpinner.style = .spinning
        syncSpinner.controlSize = .small
        small(transferField, secondary: true)
        transferField.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        transferCancel.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Cancel")
        (transferCancel.isBordered, transferCancel.imagePosition, transferCancel.contentTintColor) = (false, .imageOnly, .secondaryLabelColor)
        (transferCancel.toolTip, transferCancel.target, transferCancel.action, transferCancel.isHidden) = ("Cancel the download of originals", self, #selector(cancelTransfer), true)
        let sync = NSStackView(views: [transferField, transferCancel, syncSpinner, syncButton])
        (sync.orientation, sync.spacing) = (.horizontal, 6)
        for view in sync.views { view.isHidden = true }

        // Last, as in the Electron app.
        let trailing = NSStackView(views: [badge, positionField, noticeField, sync])
        trailing.orientation = .horizontal
        trailing.spacing = 14
        trailing.translatesAutoresizingMaskIntoConstraints = false
        addSubview(trailing)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Self.barHeight),

            backgroundView.leadingAnchor.constraint(equalTo: leadingAnchor),
            backgroundView.trailingAnchor.constraint(equalTo: trailingAnchor),
            backgroundView.topAnchor.constraint(equalTo: topAnchor),
            backgroundView.bottomAnchor.constraint(equalTo: bottomAnchor),

            topBorder.leadingAnchor.constraint(equalTo: leadingAnchor),
            topBorder.trailingAnchor.constraint(equalTo: trailingAnchor),
            topBorder.topAnchor.constraint(equalTo: topAnchor),

            leading.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            leading.centerYAnchor.constraint(equalTo: centerYAnchor),
            leading.trailingAnchor.constraint(lessThanOrEqualTo: trailing.leadingAnchor, constant: -12),

            trailing.centerYAnchor.constraint(equalTo: centerYAnchor),
            trailing.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
        ])
        taskBar.isHidden = true
        taskCount.isHidden = true
        cancelButton.isHidden = true
    }

    /// The bar is in its window.
    func begin(of book: BookWindowController) {
        self.book = book
        assetsButton.target = book
        assetsButton.action = #selector(BookWindowController.toggleAssetStrip)
        assetsButton.menu = PanelPreferences.modeMenu("Assets", target: book, action: #selector(BookWindowController.chooseAssetsMode(_:)), compactKey: "a")
        book.chromeChanged()
    }

    /// Sets the status text; the window controller's `report` calls this.
    func report(_ message: String) {
        reported = message
        showText()
    }

    private func showText() {
        statusField.stringValue = problem ?? taskText ?? reported
        statusField.textColor = problem == nil ? .labelColor : .systemRed
        // The bar may be too short for all of it.
        statusField.toolTip = problem
    }

    /// The editing hint, only while nothing is selected: "Click a photo or text to edit" shows when the
    /// status line holds nothing else and goes when a selection (or any other report) takes its place.
    static let selectionHint = "Click a photo or text to edit"
    func setSelectionHint(_ visible: Bool) {
        if visible, reported.isEmpty || reported == Self.selectionHint || reported.hasPrefix("Preparing spread")
            || reported.hasPrefix("Rendering") { report(Self.selectionHint) }
        else if !visible, reported == Self.selectionHint { report("") }
    }

    /// The asset panel's toggle, for the test control.
    var assetsToggleState: [String: Any] {
        let place = assetsButton.convert(assetsButton.bounds, to: nil)
        return ["tip": assetsButton.toolTip ?? "", "visible": !assetsButton.isHiddenOrHasHiddenAncestor && assetsButton.frame.width > 0,
                "rect": [place.minX, place.minY, place.width, place.height].map(Double.init), "menu": assetsButton.menu?.items.map(\.title) ?? []]
    }
    func clickAssetsToggle() { assetsButton.performClick(nil) }
    /// The spread position the bar shows, for the test control.
    var positionText: String { positionField.stringValue }
    /// The badge's text and level, for the test control.
    var badgeText: String { badge.isHidden ? "" : badge.title }
    var popoverShown: Bool { popover?.isShown ?? false }
    /// Where the bar's pieces sit, for the test control.
    var fieldRect: NSRect { statusField.frame }
    var spinnerRect: NSRect { spinner.frame }
    var badgeRect: NSRect { badge.convert(badge.bounds, to: nil) }
    var taskVisible: Bool { !taskBar.isHidden }
    var cancelVisible: Bool { !cancelButton.isHidden }

    /// The work the spinner stands for: a command at the document service (a handoff or a capture), a
    /// preview pass or a layout batch in flight, or a queued sidebar or inspector edit.
    static func workInProgress(_ book: BookWindowController) -> Bool {
        book.pending != nil || book.previewTask != nil || book.renderingLayoutKey != nil
            || book.sidebar.busy || book.inspector.busy
    }

    /// Reads the book into the bar: the spinner while work runs, the export's task, the check badge and the
    /// selected spread's position.
    func refreshState(from book: BookWindowController) {
        assetsButton.contentTintColor = book.assetsVisible ? .controlAccentColor : .secondaryLabelColor
        assetsButton.toolTip = (book.assetsVisible ? "Hide" : "Show") + " the photos, texts and files of the book (⌃⌘A)"
        assetsButton.setAccessibilityLabel("Assets")
        assetsButton.setAccessibilityValue(book.assetsMode.title)
        let jobs = book.jobs
        let task = jobs.progress ?? jobs.previewsLoading
        let busy = Self.workInProgress(book) || (jobs.exporting && task == nil)
        // The animation state and the visibility are set together: a stopped indicator would otherwise
        // keep drawing its last frame on some systems.
        spinner.isHidden = !busy || task != nil
        if spinner.isHidden { spinner.stopAnimation(nil) } else { spinner.startAnimation(nil) }

        taskText = task?.text
        showText()
        if let task {
            let counted = (task.total ?? 0) > 0
            taskBar.isHidden = false
            taskBar.isIndeterminate = !counted
            if counted {
                taskBar.maxValue = Double(task.total!)
                taskBar.doubleValue = Double(min(task.done ?? 0, task.total!))
                taskBar.stopAnimation(nil)
                taskCount.stringValue = "\(task.done ?? 0)/\(task.total!)"
            } else {
                taskBar.startAnimation(nil)
            }
            taskCount.isHidden = !counted
            cancelButton.isHidden = task.cancel != true
        } else {
            taskBar.stopAnimation(nil)
            taskBar.isHidden = true
            taskCount.isHidden = true
            cancelButton.isHidden = true
        }

        noticeField.stringValue = book.editing?.isCopy == true ? "Temporary copy of the book" : book.editing != nil ? "Editing the book in place"
            : jobs.info?.editsInPlace == true ? "Editing the book in place" : "Temporary copy of the starter book"
        updateBadge(jobs)
        update(sync: book.sync?.words)
        let sheets = book.canvas.document.sheets.count
        positionField.stringValue = sheets > 0 ? "Spread \(min(book.requested, sheets - 1) + 1) of \(sheets)" : ""
    }

    /// The status is told whole by the button: its label, and in the tooltip what that means and what a click does.
    private func update(sync words: SyncWords?) {
        guard words != shownSync else { return }
        shownSync = words
        syncButton.isHidden = words == nil
        syncSpinner.isHidden = words?.isBusy != true
        if syncSpinner.isHidden { syncSpinner.stopAnimation(nil) } else { syncSpinner.startAnimation(nil) }
        transferField.isHidden = words?.transfer == nil
        transferCancel.isHidden = words?.transfer?.canCancel != true
        transferField.stringValue = words?.transfer.map { "\($0.text) \($0.done)/\($0.total)" } ?? ""
        guard let words else { return }
        syncButton.attributedTitle = NSAttributedString(string: words.label, attributes: [
            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize), .foregroundColor: words.tone == .attention ? NSColor.systemOrange : NSColor.secondaryLabelColor])
        syncButton.toolTip = words.detail
        syncButton.setAccessibilityLabel(words.label + ". " + words.detail)
    }
    private(set) var shownSync: SyncWords?
    /// For checks, a picture of it among them.
    var syncTitle: String { syncButton.isHidden ? "" : syncButton.title }
    @objc private func cancelTransfer() { book?.sync?.cancelOriginals() }
    @objc func clickSync() { book?.sync?.click() }
    /// The right-click menu: the items ask the document, as those of File → Sync.
    private func syncMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(withTitle: "Manage Synced Books…", action: #selector(DocumentAppDelegate.showSyncedBooks(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "Sync Settings…", action: #selector(DocumentAppDelegate.showSettings(_:)), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Stop Syncing on This Mac…", action: #selector(BookDocument.stopSyncing(_:)), keyEquivalent: "")
        return menu
    }

    private func updateBadge(_ jobs: BookJobs) {
        guard jobs.report != nil || jobs.checking else { badge.isHidden = true; return }
        badge.isHidden = false
        let errors = jobs.errorCount, warnings = jobs.warningCount
        let symbol: String, tint: NSColor
        if jobs.report == nil {
            symbol = "ellipsis.circle"; tint = .secondaryLabelColor
        } else if errors > 0 {
            symbol = "xmark.octagon.fill"; tint = .systemRed
        } else if warnings > 0 || jobs.report?.state == "error" {
            symbol = "exclamationmark.triangle.fill"; tint = .systemOrange
        } else {
            symbol = "checkmark.circle"; tint = .secondaryLabelColor
        }
        let text = jobs.badgeText
        if badge.title != text {
            badge.title = text
            badge.attributedTitle = NSAttributedString(string: text, attributes: [
                .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
                .foregroundColor: errors > 0 || warnings > 0 ? NSColor.labelColor : NSColor.secondaryLabelColor])
            badge.title = text
        }
        badge.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .regular))
        badge.contentTintColor = tint
        badge.toolTip = jobs.checking ? "Checking the book…" : "Book check: click to see the findings"
        badge.isEnabled = jobs.report != nil
    }

    @objc private func cancelTask() { book?.jobs.cancelExport() }

    /// Opens (or closes) the findings popover above the badge.
    @objc func showFindings() {
        if let popover, popover.isShown { popover.close(); return }
        guard let book, book.jobs.report != nil else { return }
        let next = NSPopover()
        next.behavior = .transient
        let controller = FindingsViewController(findings: book.jobs.findings) { [weak self, weak book] place, close in
            // A per-place link closes the popover before navigating, as before; the ‹ › stepper keeps it open so the
            // findings can be visited one after another.
            if close { self?.closeFindings() }
            book?.jobs.go(to: place)
        }
        next.contentViewController = controller
        next.show(relativeTo: badge.bounds, of: badge, preferredEdge: .maxY)
        popover = next
    }

    func closeFindings() {
        popover?.performClose(nil)
        popover?.close()
        popover = nil
    }
    /// A stand-in for a pointer in checks: the first place of the shown findings.
    func clickFirstFinding() { (popover?.contentViewController as? FindingsViewController)?.clickFirstPlace() }
    /// The shown findings' stepper position, for checks.
    var findingsPosition: String { (popover?.contentViewController as? FindingsViewController)?.positionText ?? "" }
    var findingsStepCount: Int { (popover?.contentViewController as? FindingsViewController)?.stepCount ?? 0 }
    /// A stand-in for a pointer on ‹ or ›, for checks.
    func stepFinding(forward: Bool) {
        (popover?.contentViewController as? FindingsViewController)?.clickStep(forward: forward)
    }

    /// The open findings popover's own view, drawn into a PNG for visual checks (the popover is a separate
    /// window, so the app window's capture does not include it; this draws its view tree even when the screen
    /// is asleep).
    func captureFindingsPopover(to path: String) -> Bool {
        guard let view = popover?.contentViewController?.view,
              let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return false }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        guard let data = bitmap.representation(using: .png, properties: [:]) else { return false }
        return (try? data.write(to: URL(fileURLWithPath: path), options: .atomic)) != nil
    }
}
