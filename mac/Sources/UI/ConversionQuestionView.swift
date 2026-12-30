import Foundation
import Observation
import SwiftUI

/// The question before the first edit of a book in a format of ImageFlow 1.1 (docs/decisions/0019-book-format-8-source-locations.md, section 5), and before File → Convert Book….
@MainActor @Observable
public final class ConversionQuestionState {
    public enum Answer: String, CaseIterable, Sendable {
        case convert = "Convert", keepCopy = "Keep a Copy and Convert", decline = "Don’t Edit"
    }
    public let name: String
    /// The name of the copy that Keep a Copy and Convert makes, and how large it is where it takes space of its own.
    public let copy: String, copySize: Int64?
    @ObservationIgnored public var onAnswer: ((Answer) -> Void)?

    public init(name: String, copy: String, copySize: Int64?) { (self.name, self.copy, self.copySize) = (name, copy, copySize) }

    public var message: String { "Edit “\(name)” with this version of ImageFlow?" }
    public static let detail = "To be edited, this book is saved in a new format. ImageFlow 1.1 and earlier can then no longer open it, on this or any other Mac, and no longer sync it."
    public var aboutCopy: String {
        "The copy, “\(copy)”, stays as the book is now and is put beside it." + (copySize.map { " It takes " + $0.formatted(.byteCount(style: .file)) + "." } ?? "")
    }
    public var texts: [String] { [message, Self.detail, aboutCopy] }
    public var buttonTitles: [String] { Answer.allCases.map(\.rawValue) }

    public func answer(_ answer: Answer) { onAnswer?(answer) }
    @discardableResult
    public func press(title: String) -> Bool {
        guard let answer = Answer(rawValue: title) else { return false }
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
                    Text(ConversionQuestionState.detail).font(.subheadline)
                    Text(state.aboutCopy).font(.footnote).foregroundStyle(.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            HStack {
                button(.decline)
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
