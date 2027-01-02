import AppKit
import ImageFlowUI

/// `UnreachableCopiesView` as a sheet.
@MainActor
enum UnreachableCopiesSheet {
    static func ask(_ originals: UnreachableCopies, on window: NSWindow, _ ports: AppPorts) async -> UnreachableCopiesState.Answer {
        let state = UnreachableCopiesState(originals), sheet = SheetHost(UnreachableCopiesView(state: state), state: state, dismissed: UnreachableCopiesState.Answer.cancel)
        state.onAnswer = { [weak sheet] in sheet?.end($0) }
        state.onCopyList = { ports.copy($0) }
        return await sheet.ask(on: window)
    }
}
