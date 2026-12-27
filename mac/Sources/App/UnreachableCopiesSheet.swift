import AppKit
import ImageFlowUI
import SwiftUI

/// Hosts `UnreachableCopiesView` as a sheet.
@MainActor
final class UnreachableCopiesSheet {
    /// Those on show by their window, for `DocumentTestControl`.
    private static var active: [ObjectIdentifier: UnreachableCopiesSheet] = [:]
    static func of(_ window: NSWindow) -> UnreachableCopiesSheet? { active[ObjectIdentifier(window)] }

    let state: UnreachableCopiesState
    /// What Copy List has copied in a check: that one leaves the user's pasteboard alone.
    private(set) static var copiedList: String?

    init(_ originals: UnreachableCopies) { state = UnreachableCopiesState(originals) }

    func ask(on window: NSWindow) async -> UnreachableCopiesState.Answer {
        let host = NSHostingView(rootView: UnreachableCopiesView(state: state))
        let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 300), styleMask: [.titled], backing: .buffered, defer: true)
        sheet.contentView = host
        host.layoutSubtreeIfNeeded()
        sheet.setContentSize(host.fittingSize)
        Self.active[ObjectIdentifier(sheet)] = self
        defer { Self.active[ObjectIdentifier(sheet)] = nil }
        var answer = UnreachableCopiesState.Answer.cancel
        state.onAnswer = { [weak window, weak sheet] in
            answer = $0
            if let window, let sheet { window.endSheet(sheet) }
        }
        state.onCopyList = { list in
            if BookJobs.automated { return Self.copiedList = list }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(list, forType: .string)
        }
        // Also when the window closes under it.
        _ = await window.beginSheet(sheet)
        return answer
    }
}
