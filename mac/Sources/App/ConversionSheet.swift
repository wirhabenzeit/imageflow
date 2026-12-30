import AppKit
import ImageFlowBook
import ImageFlowUI

/// `ConversionQuestionView` as a sheet of the book window.
@MainActor
final class ConversionSheet {
    /// That of the sheet on show, or nil while there is none.
    private(set) var state: ConversionQuestionState?

    /// nil when it is taken down without an answer: the window is closing.
    func ask(_ book: BookToConvert, called name: String, in window: NSWindow) async -> ConversionAnswer? {
        dismiss?()
        let state = ConversionQuestionState(name: name, copy: book.copy.lastPathComponent, copySize: book.copySize, isConvertedElsewhere: book.isConvertedElsewhere)
        let sheet = SheetHost<ConversionQuestionState.Answer?>(ConversionQuestionView(state: state), state: state, dismissed: nil)
        state.onAnswer = { [weak sheet] in sheet?.end($0) }
        (self.state, dismiss) = (state, { [weak sheet] in sheet?.dismiss() })
        defer { if self.state === state { (self.state, dismiss) = (nil, nil) } }
        return switch await sheet.ask(on: window) {
        case .convert?: .convert
        case .keepCopy?: .keepCopy
        case .decline?: .decline
        case .notNow?, nil: nil
        }
    }
    private(set) var dismiss: (() -> Void)?
}
