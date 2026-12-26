import AppKit
import ImageFlowUI
import SwiftUI

/// Hosts `ExportQuestionView` as a sheet of the book window.
@MainActor
final class ExportQuestion {
    private(set) var state: ExportQuestionState?
    private var sheet: NSWindow?

    func ask(_ state: ExportQuestionState, in window: NSWindow) async -> Bool {
        dismiss()
        let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 200), styleMask: [.titled], backing: .buffered, defer: true)
        let host = NSHostingView(rootView: ExportQuestionView(state: state))
        sheet.contentView = host
        host.layoutSubtreeIfNeeded()
        sheet.setContentSize(host.fittingSize)
        (self.state, self.sheet) = (state, sheet)
        defer { (self.state, self.sheet) = (nil, nil) }
        state.onAnswer = { [weak window, weak sheet] exports in
            guard let window, let sheet else { return }
            window.endSheet(sheet, returnCode: exports ? .OK : .cancel)
        }
        return await window.beginSheet(sheet) == .OK
    }
    /// The window is closing: nothing is exported.
    func dismiss() { state?.answer(false) }
}
