import AppKit
import ImageFlowBookCore
import ImageFlowSync
import ImageFlowSyncSetup
import ImageFlowUI

/// `ConflictSheetContentView` as a sheet of the book's window.
@MainActor
final class ConflictSheet: ConflictQuestion {
    private let window: NSWindow
    let state: ConflictSheetState
    var choices: ConflictChoices { state.choices }
    private let sheet: SheetHost<ConflictAnswer?>

    init(_ choices: ConflictChoices, isNew: Bool, on window: NSWindow) {
        self.window = window
        state = ConflictSheetState(choices, isNew: isNew)
        sheet = SheetHost(ConflictSheetContentView(state: state), state: state, dismissed: nil)
        state.onFinish = { [weak sheet] in sheet?.end($0) }
    }

    /// nil when the user cancels, or the sheet is taken down.
    func ask() async -> ConflictAnswer? { await sheet.ask(on: window) }
    func name(_ names: ConflictNames?) { state.names = names }
    func dismiss() { sheet.dismiss() }

    /// The book or the remote has changed: what is chosen for a conflict that is still the same stays.
    func show(_ divergence: SyncDivergence, names: ConflictNames?) {
        state.names = names
        state.show(divergence)
        sheet.fit()
    }
}
