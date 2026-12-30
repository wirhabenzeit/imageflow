import Foundation
import Observation
import SwiftUI

/// The question before the first edit of a book in a format of ImageFlow 1.1 (docs/decisions/0019-book-format-8-source-locations.md, section 5), before File → Convert Book…, and before a sync
/// with a Mac that has converted the book (docs/decisions/0020-sync-format-3.md, section 6).
@MainActor @Observable
public final class ConversionQuestionState {
    public enum Answer: String, CaseIterable, Sendable {
        case convert = "Convert", keepCopy = "Keep a Copy and Convert", decline = "Don’t Edit", notNow = "Not Now"
    }
    public let name: String
    /// The name of the copy that Keep a Copy and Convert makes, and how large it is where it takes space of its own.
    public let copy: String, copySize: Int64?
    /// Another Mac has converted the book, and this one has changes of its own.
    public let isConvertedElsewhere: Bool
    @ObservationIgnored public var onAnswer: ((Answer) -> Void)?

    public init(name: String, copy: String, copySize: Int64?, isConvertedElsewhere: Bool = false) {
        (self.name, self.copy, self.copySize, self.isConvertedElsewhere) = (name, copy, copySize, isConvertedElsewhere)
    }

    public var message: String { isConvertedElsewhere ? "“\(name)” was converted on another Mac. Convert it here, too?" : "Edit “\(name)” with this version of ImageFlow?" }
    public var detail: String { isConvertedElsewhere ? Self.elsewhere : Self.edit }
    private static let elsewhere = "This Mac has changes that are not synced yet. To sync them, this book is saved in the new format as well. ImageFlow 1.1 and earlier can then no longer open it on this Mac."
    private static let edit = "To be edited, this book is saved in a new format. ImageFlow 1.1 and earlier can then no longer open it, on this or any other Mac, and no longer sync it."
    public var aboutCopy: String {
        "The copy, “\(copy)”, stays as the book is now and is put beside it." + (copySize.map { " It takes " + $0.formatted(.byteCount(style: .file)) + "." } ?? "")
    }
    public var texts: [String] { [message, detail, aboutCopy] }
    public var answers: [Answer] { [.convert, .keepCopy, refusal] }
    /// The one that leaves the book as it is.
    public var refusal: Answer { isConvertedElsewhere ? .notNow : .decline }
    public var buttonTitles: [String] { answers.map(\.rawValue) }

    public func answer(_ answer: Answer) { onAnswer?(answer) }
    @discardableResult
    public func press(title: String) -> Bool {
        guard let answer = Answer(rawValue: title), answers.contains(answer) else { return false }
        self.answer(answer)
        return true
    }
}

/// None of the answers is that of Return: the question can come up while the user types.
public struct ConversionQuestionView: View {
    public let state: ConversionQuestionState
    public init(state: ConversionQuestionState) { self.state = state }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "book.closed")
                    .font(.system(size: 28))
                    .foregroundStyle(.tint)
                    .padding(.top, 2)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 8) {
                    Text(state.message).font(.headline)
                    Text(state.detail).font(.subheadline)
                    Text(state.aboutCopy).font(.footnote).foregroundStyle(.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            HStack {
                button(state.refusal)
                Spacer()
                button(.keepCopy)
                button(.convert)
            }
        }
        .padding(20)
        .frame(width: 480)
    }

    private func button(_ answer: ConversionQuestionState.Answer) -> some View {
        Button(answer.rawValue) { state.answer(answer) }.buttonStyle(.bordered)
    }
}
