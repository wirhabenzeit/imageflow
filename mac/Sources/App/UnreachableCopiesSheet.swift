import AppKit
import ImageFlowUI

/// `UnreachableCopiesView` as a sheet.
@MainActor
enum UnreachableCopiesSheet {
    /// What Copy List has copied in a check: that one leaves the user's pasteboard alone.
    private(set) static var copiedList: String?

    static func ask(_ originals: UnreachableCopies, on window: NSWindow) async -> UnreachableCopiesState.Answer {
        let state = UnreachableCopiesState(originals), sheet = SheetHost(UnreachableCopiesView(state: state), state: state, dismissed: UnreachableCopiesState.Answer.cancel)
        state.onAnswer = { [weak sheet] in sheet?.end($0) }
        state.onCopyList = { list in
            if BookJobs.automated { return copiedList = list }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(list, forType: .string)
        }
        return await sheet.ask(on: window)
    }
}
