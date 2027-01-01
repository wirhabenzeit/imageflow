import ImageFlowEditing
import ImageFlowPageChannel

/// An edit that the page asks for, as it came.
enum PageEdit: Equatable {
    case operations(AppAsksRequestEdit)
    case caption(AppAsksSaveCaption)

    var id: String {
        switch self {
        case .operations(let request): request.operationId
        case .caption(let request): request.operationId
        }
    }
    /// It is asked for its answer alone, and not to be made any more (`answerOnly` of src/page-protocol.ts).
    var isQuestion: Bool {
        switch self {
        case .operations(let request): request.answerOnly == true
        case .caption(let request): request.answerOnly == true
        }
    }
}

/// What the edits of one page were answered. A page that had no answer asks again, under the same id, and gets that of the first time: an edit is made once however
/// often it is asked for. The queue (`EditQueue`) knows nothing of this. Whoever asks it in the app itself has its answer, so an edit of theirs leaves nothing behind.
///
/// The answers of the last edits are kept, and of those before only how far they go. That is enough for none of them to be made a second time, as a page numbers its
/// edits in the order in which it sends them (mac/web/sheet/hostEdits.ts): one that comes for the first time has a higher number than all before it. Any other is one
/// whose answer was given up, or one that did not come when it was its turn, and would now be made over what was sent after it.
///
/// A page that is loaded anew has another name and numbers from 1. Nothing comes from the one before it any more (`PageChannel`), so that one's answers go.
@MainActor
final class PageEditLog {
    /// The id is that of another edit, which was asked before.
    static let reused = "OPERATION_ID_REUSED"
    /// The edit was asked for too long ago for its answer to be known.
    static let answered = "ALREADY_ANSWERED"
    /// The edit had not come when the page had gone on, and is not made any more. The page knows this one (mac/web/sheet/edits.ts).
    static let notMade = "NOT_MADE"

    enum Reply {
        /// It is being made, or was.
        case answer(Task<PageEditAnswer, Never>)
        case refused(code: String, message: String)
    }

    private struct Name {
        let page: String, number: Int
        init?(_ id: String) {
            let parts = id.split(separator: "/", omittingEmptySubsequences: false)
            guard parts.count == 2, !parts[0].isEmpty, let number = Int(parts[1]), number > 0 else { return nil }
            (page, self.number) = (String(parts[0]), number)
        }
    }

    private let limit: Int
    private var page: String?
    private var kept: [Int: (edit: PageEdit, answer: Task<PageEditAnswer, Never>)] = [:]
    /// Those of `kept` that have their answer, in order.
    private var ended: [Int] = []
    /// The highest number that came, and the highest one whose answer was given up.
    private var newest = 0, expired = 0
    /// How many edits it knows more of than their number.
    var count: Int { kept.count }

    /// `limit`: how many answers are kept. An edit that is under way is kept besides.
    init(limit: Int = 100) { self.limit = limit }

    /// The answer to this edit, which is made if it is new. Its place is taken when this returns, and it is made whether or not anyone waits for it.
    func reply(to edit: PageEdit, make: @escaping @MainActor () async -> PageEditAnswer) -> Reply {
        guard let name = Name(edit.id) else { return .refused(code: "INVALID_OPERATION", message: "ImageFlow could not carry out this change. The book was not changed.") }
        if name.page != page { (page, kept, ended, newest, expired) = (name.page, [:], [], 0, 0) }
        let number = name.number
        if let known = kept[number] {
            return edit.isQuestion || known.edit == edit ? .answer(known.answer) : .refused(code: Self.reused, message: "ImageFlow could not carry out this change. The book was not changed.")
        }
        if number <= expired { return .refused(code: Self.answered, message: "ImageFlow no longer knows whether the book has this change. Look at the sheet: the change may be missing.") }
        let isNew = number > newest && !edit.isQuestion
        newest = max(newest, number)
        guard isNew else { return .refused(code: Self.notMade, message: "One of your changes did not reach the book and was not made. Make it again if you still want it.") }
        let answer = Task {
            let answer = await make()
            end(name)
            return answer
        }
        kept[number] = (edit, answer)
        return .answer(answer)
    }

    private func end(_ name: Name) {
        guard name.page == page else { return }
        ended.append(name.number)
        guard ended.count > limit else { return }
        let oldest = ended.removeFirst()
        kept[oldest] = nil
        expired = max(expired, oldest)
    }
}
