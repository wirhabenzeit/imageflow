import Foundation

/// The state machine behind the live editor: which sheet the editor holds, which command is awaiting the page's answer, and whether the window is closing.
///
/// It knows sheets by their IDs, so another order of the book is nothing to it. Which sheet is selected it does not keep: that is the workspace's, and is handed to `advance(to:)`,
/// which says the one step towards it. Every answer of the page changes the state and is followed by an `advance`. It has no AppKit or browser dependency.
/// An edit of the book does not go through here: it leaves the live sheet in the editor.
public struct DocumentCoordinator {
    public enum Operation: String, Equatable {
        case open
        case finish
    }

    public struct Command: Equatable {
        public let id: Int
        public let action: Operation
        public let sheet: String

        public init(id: Int, action: Operation, sheet: String) {
            self.id = id
            self.action = action
            self.sheet = sheet
        }
    }

    /// What the window is to do next.
    public enum Step: Equatable {
        case open(String)
        case finish(String)
    }

    /// The sheet the editor holds, from its open request until it finishes, also while it is captured and after the book has lost it.
    public private(set) var active: String?
    /// The serial number of the command awaiting its reply.
    public private(set) var pending: Command?
    /// A finished sheet's preview is being captured; further commands wait for it.
    public private(set) var capturing = false
    public private(set) var serial = 0
    /// The window has the book: sheets can open.
    public private(set) var ready = false
    /// The window is closing: nothing opens any more.
    public private(set) var closing = false
    /// An open or a finish failed; wait for the next selection before trying again instead of looping on advance.
    private var awaitingSelection = false
    /// The sheets that are not drawn yet. None of them opens before it is.
    public var undrawn: Set<String> = []

    public init() {}

    public var isClosing: Bool { closing }
    /// The window takes an edit now: the book is open, and nothing is closing.
    public var acceptsEdits: Bool { ready && !closing }

    /// The value the window exposes as `pending` so previews, clicks and tests wait during a capture too.
    public var blockingID: Int? {
        pending?.id ?? (capturing ? serial : nil)
    }

    public mutating func bookOpened() {
        ready = true
    }

    /// The user has selected a sheet, if only the same one again: what failed before is tried again.
    public mutating func selected() {
        awaitingSelection = false
    }

    /// The next step towards the selected sheet: finish the live one, or open this one. nil if there is nothing to do, and while a command or capture is in flight; its end is followed by
    /// another `advance`, so of several selections meanwhile only the last one opens. `selected`: nil in a book without any sheet, whose editor finishes and stays empty.
    public mutating func advance(to selected: String?) -> Step? {
        // After a failed open or finish only a new selection tries again.
        guard ready, !closing, pending == nil, !capturing, !awaitingSelection, active != selected else { return nil }
        if let active { return .finish(active) }
        guard let selected, !undrawn.contains(selected) else { return nil }
        active = selected
        return .open(selected)
    }

    /// Allocates the serial number for a command the window is about to send to the page.
    public mutating func beginCommand(_ action: Operation, sheet: String) -> Command? {
        guard ready, !closing, pending == nil, !capturing else { return nil }
        serial += 1
        let command = Command(id: serial, action: action, sheet: sheet)
        pending = command
        return command
    }

    /// Returns the command a reply answers, or nil for a stale or duplicate one. An open that succeeded needs nothing else.
    public mutating func acknowledgeReply(_ id: Int) -> Command? {
        guard let pending, pending.id == id else { return nil }
        self.pending = nil
        return pending
    }

    /// The sheet that was to open is no longer in the book, which is no problem: what is selected now opens.
    public mutating func openOvertaken(_ command: Command) {
        if active == command.sheet { active = nil }
    }

    /// A failed command drops the failed session, so the next selection can recover instead of retrying forever.
    public mutating func fail(_ command: Command) {
        awaitingSelection = true
        // After a failed finish the page keeps what it could not save, so the editor stays.
        if command.action == .open, active == command.sheet { active = nil }
    }

    /// Creating the embedded browser failed before an open command was sent.
    public mutating func openFailed(_ sheet: String) {
        if active == sheet { active = nil }
        awaitingSelection = true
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

    public mutating func completeCapture() {
        guard capturing else { return }
        capturing = false
        active = nil
    }

    /// The live sheet was finished and needs no preview capture.
    public mutating func finishSucceeded(_ command: Command) {
        if active == command.sheet { active = nil }
    }

    /// The window is closing, with the book saved. No step comes after this.
    public mutating func beginClosing() {
        closing = true
        completeCapture()
    }
}
