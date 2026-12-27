import AppKit
import ImageFlowBookCore
import ImageFlowSync
import ImageFlowSyncSetup
import ImageFlowUI
import SwiftUI

/// Hosts the cross-platform SwiftUI `ConflictSheetContentView` as a macOS sheet on the book's window.
@MainActor
final class ConflictSheet: NSObject {
    /// Active conflict sheets by their `NSWindow`, so `DocumentTestControl` can inspect and press them cleanly.
    private static var active: [ObjectIdentifier: ConflictSheet] = [:]
    static func of(_ window: NSWindow) -> ConflictSheet? { active[ObjectIdentifier(window)] }

    let state: ConflictSheetState
    var choices: ConflictChoices { state.choices }
    private let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 540, height: 400), styleMask: [.titled], backing: .buffered, defer: true)
    private let host: NSHostingView<ConflictSheetContentView>
    private weak var parent: NSWindow?
    private var answer: CheckedContinuation<ConflictAnswer?, Never>?

    init(_ choices: ConflictChoices, isNew: Bool, names: ConflictNames?) {
        state = ConflictSheetState(choices, isNew: isNew)
        state.names = names
        host = NSHostingView(rootView: ConflictSheetContentView(state: state))
        super.init()
        state.onFinish = { [weak self] given in self?.end(given) }
        sheet.contentView = host
        resizeSheet()
    }

    /// nil when the user cancels, or the sheet is taken down.
    func ask(on window: NSWindow) async -> ConflictAnswer? {
        parent = window
        Self.active[ObjectIdentifier(sheet)] = self
        return await withCheckedContinuation { continuation in
            answer = continuation
            window.beginSheet(sheet) { [self] _ in end(nil) }
        }
    }

    func dismiss() { end(nil) }

    private func end(_ given: ConflictAnswer?) {
        Self.active[ObjectIdentifier(sheet)] = nil
        guard let answer else { return }
        self.answer = nil
        if let parent { parent.endSheet(sheet) }
        if sheet.isVisible && sheet.sheetParent == nil { sheet.orderOut(nil) }
        answer.resume(returning: given)
    }

    /// The book or the remote has changed: what is chosen for a conflict that is still the same stays.
    func show(_ divergence: SyncDivergence, names: ConflictNames?) {
        state.names = names
        state.show(divergence)
        resizeSheet()
    }

    private func resizeSheet() {
        host.layoutSubtreeIfNeeded()
        sheet.setContentSize(host.fittingSize)
    }
}
