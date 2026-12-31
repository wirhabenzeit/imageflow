import AppKit
import SwiftUI

/// A SwiftUI view as a sheet of a window. It is answered once: by the view, or as `dismissed` when it is taken down or its window closes.
@MainActor
final class SheetHost<Answer: Sendable> {
    private let sheet: SheetWindow, content: NSView, dismissed: Answer
    private weak var parent: NSWindow?
    private var answer: CheckedContinuation<Answer, Never>?

    /// `state`: that of the view, for `DocumentTestControl`.
    init(_ view: some View, state: AnyObject, dismissed: Answer) {
        (content, self.dismissed) = (NSHostingView(rootView: view), dismissed)
        sheet = SheetWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        sheet.isReleasedWhenClosed = false
        sheet.state = state
        sheet.contentView = content
        fit()
    }

    /// The sheet is as large as its view, also after the view shows something else.
    func fit() {
        content.layoutSubtreeIfNeeded()
        sheet.setContentSize(content.fittingSize)
    }

    func ask(on window: NSWindow) async -> Answer {
        parent = window
        return await withCheckedContinuation { continuation in
            answer = continuation
            window.beginSheet(sheet) { [self] _ in end(dismissed) }
        }
    }

    func end(_ given: Answer) {
        // Before the sheet ends: AppKit may call the end of `beginSheet` from within `endSheet`, and that one says `dismissed`.
        guard let answer else { return }
        self.answer = nil
        sheet.state = nil
        answer.resume(returning: given)
        // Also one that still waits behind another sheet, or it would appear later with dead buttons.
        parent?.endSheet(sheet)
        if sheet.isVisible && sheet.sheetParent == nil { sheet.orderOut(nil) }
    }
    func dismiss() { end(dismissed) }
}

final class SheetWindow: NSWindow {
    /// That of the view, until it is answered.
    fileprivate(set) var state: AnyObject?
}

extension NSWindow {
    /// What the sheet that this is asks, if it is of that kind and not answered yet.
    func sheetState<State: AnyObject>(_ kind: State.Type) -> State? { (self as? SheetWindow)?.state as? State }
}
