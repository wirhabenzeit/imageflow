import AppKit
import ImageFlowUI

/// `ExportQuestionView` as a sheet of the book window.
@MainActor
final class ExportQuestion {
    private(set) var state: ExportQuestionState?

    func ask(_ state: ExportQuestionState, in window: NSWindow) async -> Bool {
        dismiss()
        let sheet = SheetHost(ExportQuestionView(state: state), state: state, dismissed: false)
        state.onAnswer = { [weak sheet] in sheet?.end($0) }
        self.state = state
        defer { if self.state === state { self.state = nil } }
        return await sheet.ask(on: window)
    }
    /// The window is closing: nothing is exported.
    func dismiss() { state?.answer(false) }
}
