import Foundation

/// The document transition state machine behind `BookWindowController`.
///
/// It owns which sheet the user asked for, which sheet the live editor holds, which command is awaiting the page's
/// answer, and whether the window is closing. It has no AppKit or browser dependency: each input returns the effects
/// the window controller must perform. An edit of the book does not go through here: it leaves the live sheet in the editor.
public struct DocumentCoordinator {
    public enum Operation: String, Equatable {
        case open
        case finish
    }

    public struct Command: Equatable {
        public let id: Int
        public let action: Operation
        public let sheet: Int

        public init(id: Int, action: Operation, sheet: Int) {
            self.id = id
            self.action = action
            self.sheet = sheet
        }
    }

    public enum Effect: Equatable {
        case report(String)
        case openSheet(Int)
        case finishSheet(Int)
    }

    /// The sheet the user selected last.
    public private(set) var requested: Int
    /// The sheet the editor shows, from its open request until it finishes. A capture keeps it active too.
    public private(set) var active: Int?
    /// The serial number of the command awaiting its reply.
    public private(set) var pending: Command?
    /// A finished sheet's preview is being captured; further commands wait for it.
    public private(set) var capturing = false
    public private(set) var serial = 0
    /// The window has the book: sheets can open.
    public private(set) var ready = false
    /// The window is closing: nothing opens any more.
    public private(set) var closing = false
    /// An open failed; wait for the next selection before trying again instead of looping on advance.
    private var awaitingSelection = false
    /// Whether the book has a sheet to open. Without one the editor finishes and stays empty.
    public var hasSheets = true
    /// The sheets that are not drawn yet. None of them opens before it is.
    public var undrawn: Set<Int> = []
    /// The live editor must finish and the requested sheet open again, although `active` may already name it: the
    /// sheets are others and what it shows is not known to be that sheet (`sheetsChanged`).
    private var reopen = false

    public init(requested: Int = 0) {
        self.requested = requested
    }

    public var isClosing: Bool { closing }
    /// The window takes an edit now: the book is open, and nothing is closing.
    public var acceptsEdits: Bool { ready && !closing }

    /// The value the window exposes as `pending` so previews, clicks and tests wait during a capture too.
    public var blockingID: Int? {
        pending?.id ?? (capturing ? serial : nil)
    }

    public mutating func setRequested(_ index: Int) {
        requested = index
    }

    public mutating func bookOpened() {
        ready = true
    }

    /// A selection from the canvas or sidebar. Further selections during a pending command only update `requested`.
    /// When `canOpen` is false (e.g., before the canvas has laid out its sheets), the selection is recorded without
    /// attempting to open the editor yet; the caller invokes `advance()` once sheets are ready.
    public mutating func select(_ index: Int, canOpen: Bool = true) -> [Effect] {
        guard !closing else { return [] }
        requested = index
        awaitingSelection = false
        return canOpen ? advance() : []
    }

    /// Takes the next step towards the requested state: finish the live sheet, or open the requested one. Does nothing
    /// while a command or capture is in flight; its reply calls this again.
    public mutating func advance() -> [Effect] {
        guard ready, !closing, pending == nil, !capturing else { return [] }
        // After a failed open or finish only a new selection tries again.
        if awaitingSelection { return [] }
        if reopen, let active { return [.finishSheet(active)] }
        guard active != requested else { return [] }
        if let active { return [.finishSheet(active)] }
        reopen = false
        guard hasSheets, !undrawn.contains(requested) else { return [] }
        active = requested
        return [.openSheet(requested)]
    }

    /// Allocates the serial number for a command the window is about to send to the page.
    public mutating func beginCommand(_ action: Operation, sheet: Int) -> Command? {
        guard ready, !closing, pending == nil, !capturing else { return nil }
        serial += 1
        let command = Command(id: serial, action: action, sheet: sheet)
        pending = command
        return command
    }

    /// Returns the command a reply answers, or nil for a stale or duplicate one.
    public mutating func acknowledgeReply(_ id: Int) -> Command? {
        guard let pending, pending.id == id else { return nil }
        self.pending = nil
        return pending
    }

    /// The page opened the sheet. If the selection changed meanwhile, finish it and advance to the latest.
    public mutating func openSucceeded(_ command: Command) -> [Effect] {
        reopen || requested != command.sheet || active != command.sheet ? advance() : []
    }

    /// The sheet that was to open is no longer in the book, which is no problem: what is selected now opens.
    public mutating func openOvertaken(_ command: Command) -> [Effect] {
        if pending?.id == command.id { pending = nil }
        (active, reopen) = (nil, false)
        return advance()
    }

    /// A failed command reports the problem, and drops the failed session so the next navigation can recover instead
    /// of retrying forever.
    public mutating func fail(_ command: Command, message: String) -> [Effect] {
        if pending?.id == command.id { pending = nil }
        awaitingSelection = true
        switch command.action {
        case .open:
            if active == command.sheet || reopen { active = nil }
        case .finish:
            // The page keeps what it could not save, so the editor stays.
            reopen = false
        }
        return [.report(message)]
    }

    /// Creating the embedded browser failed before an open command was sent.
    public mutating func openFailed(_ index: Int, message: String) -> [Effect] {
        if active == index { active = nil }
        awaitingSelection = true
        return [.report(message)]
    }

    /// The book's sheets are not where they were: `place` says where the sheet at an
    /// old index is now (nil: it is gone) and `selected` where the selection goes. A live editor whose sheet only
    /// moved stays. It finishes and the selection opens again when its sheet is gone (a draft it cannot save then
    /// keeps it open) or when an open in flight may have opened whatever sheet now has that index.
    public mutating func sheetsChanged(selected: Int, place: (Int) -> Int?) {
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

    /// The book was drawn again: an open that failed may work now.
    public mutating func bookLoaded() {
        if active == nil { awaitingSelection = false }
    }

    /// The live sheet was finished. Keeps `active` set while its preview is captured, blocking other commands.
    @discardableResult
    public mutating func beginCapture() -> Bool {
        guard !closing, pending == nil, !capturing, active != nil else { return false }
        capturing = true
        return true
    }

    public mutating func completeCapture() -> [Effect] {
        guard capturing else { return [] }
        capturing = false
        active = nil
        return advance()
    }

    /// The live sheet was finished and needs no preview capture.
    public mutating func finishSucceeded(_ command: Command) -> [Effect] {
        if active == command.sheet { active = nil }
        return advance()
    }

    /// The window is closing, with the book saved. No effect comes after this.
    public mutating func beginClosing() {
        closing = true
        if capturing {
            capturing = false
            active = nil
        }
    }
}
