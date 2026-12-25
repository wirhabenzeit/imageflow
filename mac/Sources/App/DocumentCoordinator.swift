import Foundation

/// The document transition state machine behind `BookWindowController`.
///
/// It owns which sheet the user asked for, which sheet the live editor holds, which command is awaiting a reply,
/// and whether the window is closing. It has no AppKit, browser or process dependency: each input returns the
/// effects the window controller must perform (send a command, fail the sidebar edit, stop the service).
///
/// A layout switch or a parameter change queues exactly like a sidebar edit (the "layout" flags below cover
/// both inspector edits): the live sheet finishes first, then the command runs, and while it is queued
/// further selections only update `requested`.
struct DocumentCoordinator {
    enum Operation: String, Equatable {
        case open
        case finish
        case sidebar
        /// Change a sheet's layout (the inspector's Page Template picker). Like a sidebar edit it mutates the
        /// book, so the live editor must finish before it runs.
        case layouts
        /// Change one parameter of a sheet or the book (the parameter inspector's edit). It queues exactly like
        /// a layout switch: the live editor finishes first.
        case inspector
        /// Import files or provider photos into the book (the strip's Import…, a drop, the Photos picker, the
        /// Lightroom selection). A book change, so the live editor finishes before it runs.
        case importCommand = "import"
        /// A source repair (locate, locate folder, retry, remove, rename, a new text): a book change like an import.
        case source
        /// The print export's start (the service renders in the background and reports on its own). Queued like
        /// a book change so the live editor saves first and the PDF prints what the canvas shows.
        case exportCommand = "export"
    }

    struct Command: Equatable {
        let id: Int
        let action: Operation
        let sheet: Int
    }

    enum Effect: Equatable {
        case report(String)
        case failSidebar(String)
        /// Drop the queued import or source repair after a failure, as `failSidebar` drops the sidebar's.
        case failBookChange(String)
        /// Drop the queued layout switch (the inspector's edit) after a failure, as `failSidebar` drops the
        /// sidebar's.
        case failLayoutSwitch(String)
        case openSheet(Int)
        case finishSheet(Int)
        case requestSidebarEdit
        /// Send the queued layout switch (the inspector's edit), as `requestSidebarEdit` sends the sidebar's.
        case requestLayoutSwitch
        /// Send the queued import or source repair, as `requestSidebarEdit` sends the sidebar's edit.
        case requestBookChange
        case cancelClose
        case stopService
    }

    /// The sheet the user selected last.
    private(set) var requested: Int
    /// The sheet the editor shows, from its open request until it finishes. A capture keeps it active too.
    private(set) var active: Int?
    /// The serial number of the command awaiting its reply.
    private(set) var pending: Command?
    /// A saved sheet's preview is being captured; further document commands wait for it.
    private(set) var capturing = false
    private(set) var serial = 0
    /// The document service's initial reply arrived and it can accept commands.
    private(set) var ready = false
    /// The document service stopped unexpectedly (or while draining an unexpected failure).
    private(set) var failed = false
    /// The service ended unexpectedly and the window is starting another and opening the book again: no sheet opens and
    /// no edit goes out until `resumeAfterReconnect`. Selections still only update `requested`, which the reopened book
    /// is shown at.
    private(set) var reconnecting = false
    /// The window is closing: finish active edits and drain queued edits, but never open another sheet.
    private(set) var closing = false
    /// The coordinator has drained edits and emitted `.stopService`.
    private(set) var closeServiceRequested = false
    /// An open failed; wait for the next selection before trying again instead of looping on advance.
    private var awaitingSelection = false
    /// An import or a source repair is waiting to run (BookWindowController.bookChanges): it queues exactly like a
    /// sidebar edit — the live sheet finishes first, then the command goes out — and while it waits, selections only
    /// update `requested`. The window controller owns the queue and sends the command itself (`.requestBookChange`).
    var bookChangeQueued = false
    /// The service is loading the book again after a change outside the app, its template with it (`bookChanged`).
    var bookLoading = false
    /// Whether the book has a sheet to open. Without one the editor finishes and stays empty.
    var hasSheets = true
    /// The sheets that the service does not know yet, in a book that the app edits. None of them opens before it does.
    var undrawn: Set<Int> = []
    /// The live editor must finish and the requested sheet open again, although `active` may already name it: the
    /// book changed outside the app and what it shows is not known to be that sheet (`sheetsChanged`).
    private var reopen = false

    init(requested: Int = 0) {
        self.requested = requested
    }

    var isClosing: Bool { closing }
    var isFailed: Bool { failed }
    /// The window takes an edit now: the service is up with the book open, and nothing is closing or starting over.
    /// Everything that begins an edit asks this first, so none is accepted that no service can answer.
    var acceptsEdits: Bool { ready && !failed && !closing && !reconnecting }
    var isDrained: Bool { closeServiceRequested }

    /// The value the window exposes as `pending` so previews, clicks and tests wait during a capture too.
    var blockingID: Int? {
        pending?.id ?? (capturing ? serial : nil)
    }

    mutating func setRequested(_ index: Int) {
        requested = index
    }

    mutating func serviceReady() {
        ready = true
        failed = false
    }

    /// A selection from the canvas or sidebar. Further selections during a pending command only update `requested`.
    /// A queued edit — sidebar or layout switch — keeps its sheet: the selection waits for the edit to land.
    mutating func select(_ index: Int, sidebarBusy: Bool, layoutBusy: Bool = false) -> [Effect] {
        guard !closing else { return [] }
        if sidebarBusy || layoutBusy { return [] }
        requested = index
        awaitingSelection = false
        if failed { return [] }
        return advance(sidebarBusy: sidebarBusy)
    }

    /// Takes the next step towards the requested state: finish the live sheet, run a queued edit (sidebar or
    /// layout switch), or open the requested sheet. Does nothing while a command or capture is in flight; its
    /// reply calls this again.
    mutating func advance(sidebarBusy: Bool, layoutBusy: Bool = false) -> [Effect] {
        if closing { return closingEffects(sidebarBusy: sidebarBusy, layoutBusy: layoutBusy) }
        guard ready, !failed, pending == nil, !capturing, !reconnecting else { return [] }
        // After a failed open wait for a new selection; after a failed finish only a new selection or a new
        // edit (sidebar or layout switch) retries the save.
        if awaitingSelection && !sidebarBusy && !layoutBusy && !bookChangeQueued { return [] }
        if sidebarBusy {
            if let active { return [.finishSheet(active)] }
            return [.requestSidebarEdit]
        }
        if layoutBusy {
            if let active { return [.finishSheet(active)] }
            return [.requestLayoutSwitch]
        }
        if bookChangeQueued {
            if let active { return [.finishSheet(active)] }
            return [.requestBookChange]
        }
        if reopen, let active { return [.finishSheet(active)] }
        guard active != requested else { return [] }
        if let active { return [.finishSheet(active)] }
        reopen = false
        guard hasSheets, !undrawn.contains(requested) else { return [] }
        active = requested
        return [.openSheet(requested)]
    }

    /// Allocates the serial number for a command the window is about to write to the document service.
    mutating func beginCommand(_ action: Operation, sheet: Int) -> Command? {
        guard ready, !failed, pending == nil, !capturing else { return nil }
        if closing && action == .open { return nil }
        serial += 1
        let command = Command(id: serial, action: action, sheet: sheet)
        pending = command
        return command
    }

    /// Returns the command a reply answers, or nil for a stale or duplicate line.
    mutating func acknowledgeReply(_ id: Int) -> Command? {
        guard let pending, pending.id == id else { return nil }
        self.pending = nil
        return pending
    }

    /// The service opened the sheet. If the selection changed meanwhile, finish it and advance to the latest.
    mutating func openSucceeded(_ command: Command, sidebarBusy: Bool, layoutBusy: Bool = false) -> [Effect] {
        if closing { return advance(sidebarBusy: sidebarBusy, layoutBusy: layoutBusy) }
        if sidebarBusy || layoutBusy || bookChangeQueued || reopen || requested != command.sheet || active != command.sheet {
            return advance(sidebarBusy: sidebarBusy, layoutBusy: layoutBusy)
        }
        return []
    }

    /// The sheet that was to open is no longer in the book, which is no problem: what is selected now opens.
    mutating func openOvertaken(_ command: Command, sidebarBusy: Bool, layoutBusy: Bool = false) -> [Effect] {
        if pending?.id == command.id { pending = nil }
        (active, reopen) = (nil, false)
        return advance(sidebarBusy: sidebarBusy, layoutBusy: layoutBusy)
    }

    /// A failed command (service error, rejected save or a failed write) reports the problem, fails a waiting
    /// edit (sidebar or layout switch), and drops the failed session so the next navigation can recover instead
    /// of retrying forever.
    mutating func fail(_ command: Command, message: String, sidebarBusy: Bool, layoutBusy: Bool = false) -> [Effect] {
        if pending?.id == command.id { pending = nil }
        var effects: [Effect] = [.report(message)]
        var busy = sidebarBusy
        if busy {
            effects.append(.failSidebar(message))
            busy = false
        }
        if layoutBusy {
            effects.append(.failLayoutSwitch(message))
        }
        switch command.action {
        case .sidebar:
            effects += advance(sidebarBusy: busy)
        case .layouts, .inspector:
            // The inspector's edit is dropped above; the requested sheet reopens as after any failed edit.
            effects += advance(sidebarBusy: busy)
        case .importCommand, .source, .exportCommand:
            // The command's own entry left the queue when it was sent; anything still queued runs next.
            effects += advance(sidebarBusy: busy)
        case .open:
            if active == command.sheet || reopen { active = nil }
            awaitingSelection = true
            if closing { effects += advance(sidebarBusy: busy) }
        case .finish:
            // A rejected save must leave the editor alive, including when quitting. A queued book change would
            // only ask for the same finish again, so it is dropped with its own report.
            awaitingSelection = true
            reopen = false
            if bookChangeQueued {
                bookChangeQueued = false
                effects.append(.failBookChange(message))
            }
            if closing {
                closing = false
                effects.append(.cancelClose)
            }
        }
        return effects
    }

    /// Creating the embedded browser failed before an open command was sent.
    mutating func openFailed(_ index: Int, message: String, sidebarBusy: Bool, layoutBusy: Bool = false) -> [Effect] {
        if active == index { active = nil }
        awaitingSelection = true
        var effects: [Effect] = [.report(message)]
        var busy = sidebarBusy
        if busy {
            effects.append(.failSidebar(message))
            busy = false
        }
        if layoutBusy {
            effects.append(.failLayoutSwitch(message))
        }
        if closing { effects += advance(sidebarBusy: busy) }
        return effects
    }

    /// The book changed outside the app and its sheets are not where they were: `place` says where the sheet at an
    /// old index is now (nil: it is gone) and `selected` where the selection goes. A live editor whose sheet only
    /// moved stays. It finishes and the selection opens again when its sheet is gone (a draft it cannot save then
    /// keeps it open) or when an open in flight may have opened whatever sheet now has that index.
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

    /// The book loaded again after a change outside the app: an open that failed may work now.
    mutating func bookLoaded() {
        if active == nil { awaitingSelection = false }
    }

    /// The live sheet was saved. Keeps `active` set while its preview is captured, blocking other commands.
    @discardableResult
    mutating func beginCapture() -> Bool {
        guard !closing, pending == nil, !capturing, active != nil else { return false }
        capturing = true
        return true
    }

    mutating func completeCapture(sidebarBusy: Bool, layoutBusy: Bool = false) -> [Effect] {
        guard capturing else { return [] }
        capturing = false
        active = nil
        return advance(sidebarBusy: sidebarBusy, layoutBusy: layoutBusy)
    }

    /// The live sheet was saved and needs no preview capture.
    mutating func finishSucceeded(_ command: Command, sidebarBusy: Bool, layoutBusy: Bool = false) -> [Effect] {
        if active == command.sheet { active = nil }
        return advance(sidebarBusy: sidebarBusy, layoutBusy: layoutBusy)
    }

    /// The document service stopped. Before closing this is a fatal error for the window unless `restarting`: the window
    /// then waits for a new service (`reconnecting`) and the selection stays; during an expected orderly stop (after
    /// `.stopService`) it is silent.
    mutating func serviceStopped(message: String, sidebarBusy: Bool, layoutBusy: Bool = false,
                                 restarting: Bool = false) -> [Effect] {
        let expectedStop = closing && closeServiceRequested
        failed = true
        ready = false
        pending = nil
        capturing = false
        active = nil
        bookChangeQueued = false
        bookLoading = false
        reconnecting = restarting && !closing
        if expectedStop { return [] }
        var effects: [Effect] = [.report(message)]
        if sidebarBusy { effects.append(.failSidebar(message)) }
        if layoutBusy { effects.append(.failLayoutSwitch(message)) }
        if closing {
            effects += advance(sidebarBusy: false)
        }
        return effects
    }

    /// The book is open again after a restart and the window is rebuilt from it: sheets open and edits go out again,
    /// starting with the sheet the user had selected.
    mutating func resumeAfterReconnect(sidebarBusy: Bool, layoutBusy: Bool = false) -> [Effect] {
        reconnecting = false
        awaitingSelection = false
        return advance(sidebarBusy: sidebarBusy, layoutBusy: layoutBusy)
    }

    /// The window gives up on a new service: it stays as it is, with the service failed, until it is told to try again.
    mutating func reconnectAbandoned() {
        reconnecting = false
        ready = false
        failed = true
    }

    /// "Try Again": the window waits for another new service.
    mutating func reconnectResumed() {
        reconnecting = true
        ready = false
        failed = true
    }

    /// Starts an orderly close: finish the live editor, drain a queued edit (sidebar or layout switch), then
    /// stop the service. The coordinator never emits another open while closing.
    mutating func beginClosing(sidebarBusy: Bool, layoutBusy: Bool = false) -> [Effect] {
        guard !closing else { return [] }
        closing = true
        if capturing {
            capturing = false
            active = nil
        }
        return advance(sidebarBusy: sidebarBusy, layoutBusy: layoutBusy)
    }

    private mutating func closingEffects(sidebarBusy: Bool, layoutBusy: Bool) -> [Effect] {
        // While the book loads, a sheet opens only once its template has, however long that takes. It holds nothing
        // to save, since the sheet before it finished first, so closing does not wait for it. An edit that waits is
        // different: sent now it would meet the sheet still opening and be refused, and so lost; it waits as before.
        if bookLoading && pending?.action == .open && !sidebarBusy && !layoutBusy {
            pending = nil
            active = nil
        }
        guard pending == nil, !capturing else { return [] }
        if !failed {
            if sidebarBusy {
                if let active { return [.finishSheet(active)] }
                return [.requestSidebarEdit]
            }
            if layoutBusy {
                if let active { return [.finishSheet(active)] }
                return [.requestLayoutSwitch]
            }
            if let active { return [.finishSheet(active)] }
        }
        guard !closeServiceRequested else { return [] }
        closeServiceRequested = true
        return [.stopService]
    }
}

/// Races a task against a deadline without waiting for the task to honour cancellation.
///
/// A structured task group cannot bound this wait: cancelling a child that is awaiting `task.value` does not
/// cancel that task, and the group still waits for every child before returning.
enum TaskTimeout {
    /// Returns true if `task` finished before `timeout`, false if the deadline won.
    static func wait(_ task: Task<Void, Never>, timeout: Duration) async -> Bool {
        let gate = CompletionGate()
        let waiter = Task {
            await task.value
            gate.finish(true)
        }
        let timer = Task {
            do { try await Task.sleep(for: timeout) } catch { return }
            gate.finish(false)
        }
        let result = await gate.wait()
        waiter.cancel()
        timer.cancel()
        return result
    }
}

private final class CompletionGate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Bool, Never>?
    private var result: Bool?

    func wait() async -> Bool {
        await withCheckedContinuation { continuation in
            lock.lock()
            if let result {
                lock.unlock()
                continuation.resume(returning: result)
            } else {
                self.continuation = continuation
                lock.unlock()
            }
        }
    }

    func finish(_ value: Bool) {
        lock.lock()
        guard result == nil else {
            lock.unlock()
            return
        }
        result = value
        let continuation = self.continuation
        self.continuation = nil
        lock.unlock()
        continuation?.resume(returning: value)
    }
}
