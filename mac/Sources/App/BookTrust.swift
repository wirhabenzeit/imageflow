import AppKit
import ImageFlowUI

/// `BookTrustSheetView` as a sheet of the book window (ADR 0006).
/// The book stays open without those sites until the user answers, and only "Trust This Book" allows them.
@MainActor
final class BookTrustQuestion {
    /// That of the sheet on show, or nil while there is none.
    private(set) var state: BookTrustState?
    var isAsking: Bool { state != nil }

    /// Shows the sheet and waits for the user's choice. A question already on show is dismissed first, as not trusted.
    func ask(_ origins: [String], in window: NSWindow) async -> Bool {
        dismiss()
        let state = BookTrustState(origins: origins), sheet = SheetHost(BookTrustSheetView(state: state), state: state, dismissed: false)
        state.onAnswer = { [weak sheet] in sheet?.end($0) }
        self.state = state
        defer { if self.state === state { self.state = nil } }
        return await sheet.ask(on: window)
    }

    /// Takes the sheet down as not trusted: the window is closing.
    func dismiss() { state?.decline() }
}
