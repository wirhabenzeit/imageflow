import Foundation

/// The document transition state machine behind `BookWindowController`.
///
/// It owns which sheet the user asked for, which sheet the live editor holds, which command is awaiting a reply,
/// and whether the window is closing. It has no AppKit, browser or book dependency: each input returns the
/// effects the window controller must perform (open or finish a sheet, report a problem).
struct DocumentCoordinator {
    enum Operation: String, Equatable {
        case open
        case finish
    }

    struct Command: Equatable {
        let id: Int
        let action: Operation
        let sheet: Int
    }

    enum Effect: Equatable {
        case report(String)
        case openSheet(Int)
        case finishSheet(Int)
    }

    /// The sheet the user selected last.
    private(set) var requested: Int
    /// The sheet the editor shows, from its open request until it finishes. A capture keeps it active too.
    private(set) var active: Int?
    /// The serial number of the command awaiting its reply.
    private(set) var pending: Command?
    /// A finished sheet's preview is being captured; further commands wait for it.
    private(set) var capturing = false
    private(set) var serial = 0
    /// The book is open: the window shows its sheets, and takes edits.
    private(set) var ready = false
    /// The window is closing: nothing opens or finishes any more.
    private(set) var isClosing = false
    /// An open failed; wait for the next selection before trying again instead of looping on advance.
    private var awaitingSelection = false
    /// Whether the book has a sheet to open. Without one the editor finishes and stays empty.
    var hasSheets = true
    /// The sheets that are not drawn yet. None of them opens before it is.
    var undrawn: Set<Int> = []
    /// The live editor must finish and the requested sheet open again, although `active` may already name it: the
    /// sheets changed and what it shows is not known to be that sheet (`sheetsChanged`).
    private var reopen = false

    init(requested: Int = 0) {
        self.requested = requested
    }

    /// The book is open, and its window stays.
    var isOpen: Bool { ready && !isClosing }

    /// The value the window exposes as `pending` so previews, clicks and tests wait during a capture too.
    var blockingID: Int? {
        pending?.id ?? (capturing ? serial : nil)
    }

    mutating func setRequested(_ index: Int) {
        requested = index
    }

    mutating func bookOpened() {
        ready = true
    }

    /// A selection from the canvas or sidebar. Further selections during a pending command only update `requested`.
    mutating func select(_ index: Int) -> [Effect] {
        guard !isClosing else { return [] }
        requested = index
        awaitingSelection = false
        return advance()
    }

    /// Takes the next step towards the requested state: finish the live sheet, or open the requested one. Does nothing
    /// while a command or capture is in flight; its reply calls this again.
    mutating func advance() -> [Effect] {
        guard isOpen, pending == nil, !capturing, !awaitingSelection else { return [] }
        if reopen, let active { return [.finishSheet(active)] }
        guard active != requested else { return [] }
        if let active { return [.finishSheet(active)] }
        reopen = false
        guard hasSheets, !undrawn.contains(requested) else { return [] }
        active = requested
        return [.openSheet(requested)]
    }

    /// Allocates the serial number for a command the window is about to give the page.
    mutating func beginCommand(_ action: Operation, sheet: Int) -> Command? {
        guard isOpen, pending == nil, !capturing else { return nil }
        serial += 1
        let command = Command(id: serial, action: action, sheet: sheet)
        pending = command
        return command
    }

    /// Returns the command a reply answers, or nil for a stale or duplicate one.
    mutating func acknowledgeReply(_ id: Int) -> Command? {
        guard let pending, pending.id == id else { return nil }
        self.pending = nil
        return pending
    }

    /// The page opened the sheet. If the selection changed meanwhile, finish it and advance to the latest.
    mutating func openSucceeded(_ command: Command) -> [Effect] {
        isClosing || reopen || requested != command.sheet || active != command.sheet ? advance() : []
    }

    /// The sheet that was to open is no longer in the book, which is no problem: what is selected now opens.
    mutating func openOvertaken(_ command: Command) -> [Effect] {
        if pending?.id == command.id { pending = nil }
        (active, reopen) = (nil, false)
        return advance()
    }

    /// A failed command reports the problem. A sheet that did not open is dropped, so the next navigation can recover instead
    /// of retrying forever; one that the page could not finish stays live, with what was typed there.
    mutating func fail(_ command: Command, message: String) -> [Effect] {
        if pending?.id == command.id { pending = nil }
        switch command.action {
        case .open: if active == command.sheet || reopen { active = nil }
        case .finish: reopen = false
        }
        awaitingSelection = true
        return [.report(message)]
    }

    /// Creating the embedded browser failed before an open command was sent.
    mutating func openFailed(_ index: Int, message: String) -> [Effect] {
        if active == index { active = nil }
        awaitingSelection = true
        return [.report(message)]
    }

    /// The book's sheets are not where they were: `place` says where the sheet at an old index is now (nil: it is gone)
    /// and `selected` where the selection goes. A live editor whose sheet only moved stays. It finishes and the selection
    /// opens again when its sheet is gone (a draft it cannot save then keeps it open) or when an open in flight may have
    /// opened whatever sheet now has that index.
    mutating func sheetsChanged(selected: Int, place: (Int) -> Int?) {
        if capturing {
            capturing = false
            active = nil
        }
        requested = selected
        if let live = active {
            let next = place(live)
            active = next ?? selected
            if next == nil || pending?.action == .open { reopen = true }
        }
        if let command = pending {
            pending = Command(id: command.id, action: command.action, sheet: place(command.sheet) ?? selected)
        }
    }

    /// The book was drawn again after a change: an open that failed may work now.
    mutating func bookLoaded() {
        if active == nil { awaitingSelection = false }
    }

    /// The live sheet was finished. Keeps `active` set while its preview is captured, blocking other commands.
    @discardableResult
    mutating func beginCapture() -> Bool {
        guard !isClosing, pending == nil, !capturing, active != nil else { return false }
        capturing = true
        return true
    }

    mutating func completeCapture() -> [Effect] {
        guard capturing else { return [] }
        capturing = false
        active = nil
        return advance()
    }

    /// The live sheet was finished and needs no preview capture.
    mutating func finishSucceeded(_ command: Command) -> [Effect] {
        if active == command.sheet { active = nil }
        return advance()
    }

    /// The window closes: its document has saved the book, with what was typed in the page.
    mutating func close() {
        isClosing = true
        if capturing {
            capturing = false
            active = nil
        }
    }
}
