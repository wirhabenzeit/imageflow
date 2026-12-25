import Foundation
import ImageFlowBook

/// What the user can say when a book cannot be saved.
public enum UnsavedAnswer: Equatable, Sendable { case tryAgain, saveCopy, dontSave, cancel }

/// Asks the user about one book: sheets on its window.
@MainActor
public protocol UnsavedQuestions: AnyObject {
    /// `copyProblem`: why the copy that was asked for just now could not be made.
    func ask(about reason: BookError, copyProblem: Error?) async -> UnsavedAnswer
    /// Where to save a copy; nil when the user thinks better of it.
    func placeForCopy() async -> URL?
    /// A copy was made of a book whose folder is gone. These files are not in it.
    func copyLacks(_ files: [String], at url: URL) async
}

/// The book as closing needs it: a `BookSession`.
public protocol ClosableBook: AnyObject, Sendable {
    func close(within limit: TimeInterval) async -> BookCloseResult
    func abandon(within limit: TimeInterval) async
    func copyAside(to url: URL) async throws -> CopyAside
}

public struct CopyAside: Equatable, Sendable {
    /// Whether the copy has everything: no edit came while it was made.
    public let isCurrent: Bool
    /// The files that could not be copied because the book's folder is gone.
    public let lacking: [String]
    public init(isCurrent: Bool, lacking: [String] = []) { (self.isCurrent, self.lacking) = (isCurrent, lacking) }
}

extension BookSession: ClosableBook {
    public func copyAside(to url: URL) async throws -> CopyAside {
        let before = current.snapshot.revision
        var lacking: [String] = []
        do { try await copy(to: url) } catch BookError.missing { lacking = try await rescue(to: url) }
        return CopyAside(isCurrent: current.snapshot.revision == before, lacking: lacking)
    }
}

/// Closes books and never drops an edit without the user's word.
@MainActor
public enum ClosingBooks {
    enum Decision { case again, drop, cancel }

    /// Before books are closed. `settle` enters what is being typed in their windows, and is false when that did not go, as the user has been told. `send` hands what was edited last to the
    /// sync, which may take some seconds, and is false when there was nothing to wait for. The windows are still there meanwhile, so what the user does in that time is entered, too, right
    /// before the sessions close: `settle(true)`, from which on the windows take nothing more.
    ///
    /// `closings` are, for quitting, the closings of single books that had begun by then: the user may still be answering for one of those. They end first. One that is cancelled or
    /// refused is a Cancel here, as that book is open again and has not been settled.
    public static func prepare(after closings: [() async -> Bool] = [], settle: (_ isLast: Bool) async -> Bool, send: () async -> Bool) async -> Bool {
        guard await settle(false) else { return false }
        let hasWaited = await send()
        for closing in closings where await !closing() { return false }
        return hasWaited || !closings.isEmpty ? await settle(true) : true
    }

    /// Closes one book, and asks for as long as it cannot be saved. False when the user cancels: the book is then open as before.
    public static func close(_ book: some ClosableBook, within limit: TimeInterval, asking questions: UnsavedQuestions) async -> Bool {
        while case .notSaved(let reason) = await book.close(within: limit) {
            switch await decide(about: book, reason, questions) {
            case .again: continue
            case .drop:
                await book.abandon(within: limit)
                return true
            case .cancel: return false
            }
        }
        return true
    }

    public struct Unsaved<Book: ClosableBook> {
        public let book: Book
        public let reason: BookError
        public init(_ book: Book, _ reason: BookError) { (self.book, self.reason) = (book, reason) }
    }

    /// Closes every book, for quitting. False when the user cancels.
    ///
    /// `closeAll` is `BookSession.closeAll`. While the user is asked about one book the windows of the others are usable. So `settle` enters what was
    /// typed there before the next attempt, except in the books that the user gives up; false cancels. What is given up is dropped only when there is
    /// nothing left to ask, so that a Cancel loses nothing, also one after a Try Again that failed. Books that `closeAll` has closed before stay closed.
    public static func closeAll<Book: ClosableBook>(within limit: TimeInterval, closeAll: () async -> [Unsaved<Book>], settle: (_ givenUp: [Book]) async -> Bool,
                                                    asking questions: (Book) -> UnsavedQuestions) async -> Bool {
        var givenUp: [Book] = []
        while true {
            let unsaved = await closeAll()
            if unsaved.isEmpty { return true }
            var isAsking = false
            for one in unsaved where !givenUp.contains(where: { $0 === one.book }) {
                switch await decide(about: one.book, one.reason, questions(one.book)) {
                case .again: isAsking = true
                case .drop: givenUp.append(one.book)
                case .cancel: return false
                }
            }
            guard await settle(givenUp) else { return false }
            if isAsking { continue }
            for book in givenUp { await book.abandon(within: limit) }
            givenUp = []
        }
    }

    private static func decide(about book: some ClosableBook, _ reason: BookError, _ questions: UnsavedQuestions) async -> Decision {
        var problem: Error?
        while true {
            switch await questions.ask(about: reason, copyProblem: problem) {
            case .tryAgain: return .again
            case .dontSave: return .drop
            case .cancel: return .cancel
            case .saveCopy:
                problem = nil
                guard let url = await questions.placeForCopy() else { continue }
                do {
                    let copy = try await book.copyAside(to: url)
                    if !copy.lacking.isEmpty { await questions.copyLacks(copy.lacking, at: url) }
                    // An edit that is not in the copy is asked about again. With `stillEditing` there is one that the session does not have yet.
                    return copy.isCurrent && reason != .stillEditing ? .drop : .again
                } catch { problem = error }
            }
        }
    }
}
