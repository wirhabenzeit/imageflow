import Observation
import SwiftUI

/// The question before a PDF with problems is saved.
@MainActor @Observable
public final class ExportQuestionState {
    public static let exportButton = "Export Anyway"
    public static let cancelButton = "Cancel"

    public let title: String
    /// One problem per line: unavailable originals summed up by their cause, then the other errors.
    public let problems: String
    public let consequence: String
    @ObservationIgnored public var onAnswer: ((Bool) -> Void)?

    /// `isPreviewsOnly`: nothing is wrong but originals that are not here, so the PDF is one of the previews, and says so on its pages.
    public init(problems: String, isPreviewsOnly: Bool) {
        self.problems = problems
        title = isPreviewsOnly ? "Export PDF with cached previews?" : "Export PDF with errors?"
        consequence = isPreviewsOnly ? "Those pages will be marked ORIGINAL UNAVAILABLE. Export anyway?"
            : "The PDF may contain missing content or printing problems. Pages with unavailable originals will be marked. Export anyway?"
    }
    public func answer(_ exports: Bool) { onAnswer?(exports) }
}

/// Cancel is the default action: a Return meant for the save panel must not export a book with problems.
public struct ExportQuestionView: View {
    private let state: ExportQuestionState

    public init(state: ExportQuestionState) { self.state = state }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 28))
                    .foregroundStyle(.yellow)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 8) {
                    Text(state.title).font(.headline)
                    ViewThatFits(in: .vertical) {
                        problems
                        ScrollView { problems }
                    }
                    .frame(maxHeight: 260)
                    Text(state.consequence)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack {
                Spacer()
                Button(ExportQuestionState.exportButton) { state.answer(true) }
                Button(ExportQuestionState.cancelButton) { state.answer(false) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 480)
        #if os(macOS)
        .onExitCommand { state.answer(false) }
        #endif
    }

    private var problems: some View {
        Text(state.problems)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
