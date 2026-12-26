import AppKit
import ImageFlowUI
import SwiftUI

/// Hosts the cross-platform SwiftUI `BookTrustSheetView` as a macOS sheet on the book window (ADR 0006).
/// The book stays open without those sites until the user answers, and only "Trust This Book" allows them.
@MainActor
final class BookTrustQuestion {
    /// Active trust sheets by their `NSWindow`, so `DocumentTestControl` can inspect and press them cleanly.
    private static var active: [ObjectIdentifier: BookTrustQuestion] = [:]
    static func of(_ window: NSWindow) -> BookTrustQuestion? { active[ObjectIdentifier(window)] }

    static let message = BookTrustState.message
    static let trustButton = BookTrustState.trustButton
    static let declineButton = BookTrustState.declineButton
    static func detail(_ origins: [String]) -> String { BookTrustState.detail(origins) }

    private final class Pending {
        let state: BookTrustState
        let sheet: NSWindow
        weak var parent: NSWindow?
        var didEndSheet = false
        var continuation: CheckedContinuation<Bool, Never>?

        init(state: BookTrustState, sheet: NSWindow, parent: NSWindow) {
            self.state = state
            self.sheet = sheet
            self.parent = parent
        }

        func finish(_ trusted: Bool) {
            continuation?.resume(returning: trusted)
            continuation = nil
        }
    }

    private var pending: Pending?

    /// The state of the sheet currently on show, or nil while there is none.
    var state: BookTrustState? { pending?.state }
    /// The origins the sheet on show asks about, or nil while there is none.
    var origins: [String]? { pending?.state.origins }
    var isAsking: Bool { pending != nil }

    /// Shows the sheet and waits for the user's choice. A question already on show is dismissed first, as not trusted.
    func ask(_ origins: [String], in window: NSWindow) async -> Bool {
        dismiss()
        let state = BookTrustState(origins: origins)
        let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 220),
                             styleMask: [.titled], backing: .buffered, defer: true)
        let host = NSHostingView(rootView: BookTrustSheetView(state: state))
        sheet.contentView = host
        host.layoutSubtreeIfNeeded()
        sheet.setContentSize(host.fittingSize)

        let question = Pending(state: state, sheet: sheet, parent: window)
        pending = question
        Self.active[ObjectIdentifier(sheet)] = self

        state.onAnswer = { [weak self, weak question] trusted in
            guard let self, let question else { return }
            self.complete(question, trusted: trusted)
        }

        return await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            question.continuation = continuation
            window.beginSheet(sheet) { [weak self, weak question] _ in
                guard let self, let question else { return }
                self.complete(question, trusted: false)
            }
        }
    }

    /// Takes the sheet down as not trusted: the window is closing, or the service that asked is gone.
    func dismiss() {
        guard let question = pending else { return }
        complete(question, trusted: false)
    }

    /// Chooses a button as a click would (the test control).
    func choose(trust: Bool) {
        guard let question = pending else { return }
        complete(question, trusted: trust)
    }

    private func complete(_ question: Pending, trusted: Bool) {
        // Before the sheet ends: AppKit may call the end of `beginSheet` from within `endSheet`, and that one says no.
        question.finish(trusted)
        Self.active[ObjectIdentifier(question.sheet)] = nil
        if pending === question { pending = nil }
        // Before the sheet ends: that calls its handler at once, which answers for a sheet that was taken away.
        question.finish(trusted)
        if !question.didEndSheet {
            question.didEndSheet = true
            // Call `endSheet` unconditionally on `parent` (not only when `sheetParent === parent`)
            // so a trust sheet still queued behind another sheet is dequeued rather than appearing later with dead buttons.
            if let parent = question.parent {
                parent.endSheet(question.sheet)
            }
            if question.sheet.isVisible && question.sheet.sheetParent == nil {
                question.sheet.orderOut(nil)
            }
        }
    }
}
