import Foundation
import ImageFlowBook
import ImageFlowEditing

/// The question before the first edit of a book of formats 1 to 7 (docs/decisions/0019-book-format-8-source-locations.md, section 5). The session refuses the edit, the window asks, and the session converts the book.
extension BookEditing {
    /// Asks, unless the user has said before that the book is not to be edited. Returns whether it can be edited now. One question for all who wait for it.
    func askConversion() async throws -> Bool {
        if let asking { return try await asking.value }
        let asking = Task { try await convert(isAsked: false) }
        self.asking = asking
        defer { self.asking = nil }
        return try await asking.value
    }
    /// The same for File → Convert Book…, which also asks again after Don’t Edit. Says what came of it; nil if there is nothing to say.
    public func convertBook() async throws -> String? {
        if let asking { return try await asking.value ? Self.converted : nil }
        guard try await session.bookToConvert() != nil else { return "This book is in the newest format already." }
        let asking = Task { try await convert(isAsked: true) }
        self.asking = asking
        defer { self.asking = nil }
        return try await asking.value ? Self.converted : nil
    }
    /// The same for a book that another Mac has converted, and that has changes of this one: its sync waits for the answer. False when nothing was decided, and nothing was changed then.
    public func convertForSync() async throws -> Bool {
        if let asking { return try await asking.value }
        let asking = Task { try await convert(isAsked: true, forSync: true) }
        self.asking = asking
        defer { self.asking = nil }
        return try await asking.value
    }
    private static let converted = "The book is in the newest format now."

    private func convert(isAsked: Bool, forSync: Bool = false) async throws -> Bool {
        guard var book = try await session.bookToConvert() else { return true }
        guard isAsked || !book.isDeclined else { throw BookError.conversionDeclined }
        book.isConvertedElsewhere = forSync
        guard let answer = await observers.first(of: Self.origin, { await $0.askConversion?(book) }) else { return false }
        // An answer once more that it is not to be edited, which the window shows.
        if answer == .decline, book.isDeclined { return false }
        let copy = try await session.convert(answer)
        if let copy { observers.each { $0.onNotice?("Kept “\(copy.lastPathComponent)” as it was, and converted the book.") } }
        guard answer != .decline else {
            // What the menu item was chosen for is done. An edit is refused.
            if isAsked { return false }
            throw BookError.conversionDeclined
        }
        return true
    }

    /// Before files are copied or approved for an edit, which would be refused. Throws why the book cannot be edited.
    func readyToEdit() async throws {
        guard let book = try await session.bookToConvert(), !book.isAccepted else { return }
        guard !book.isDeclined, try await askConversion() else { throw SourceFailure(errorDescription: Self.words(EditRefusal(book.isDeclined ? BookError.conversionDeclined : .conversionUndecided))) }
    }
}
