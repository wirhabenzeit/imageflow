import Foundation

/// Why the two files of a book, or a state a command would leave it in, are not a book this library reads.
public struct DocumentError: Error, Equatable, LocalizedError {
    public enum Reason: Equatable, Sendable {
        case unreadable(JSONError.Reason)
        case invalid(String)
        /// The book was saved by a newer version of the app, in this format.
        case newerFormat(Int)
        /// The book uses something, by this name, that this version of the app does not know.
        case unknownFeature(String)
    }
    public var reason: Reason
    /// Where in the book: the file, then the keys and indices inside it.
    public var path: [String]

    init(_ problem: String, at path: [String] = []) { reason = .invalid(problem); self.path = path }
    init(_ reason: Reason, at path: [String] = []) { self.reason = reason; self.path = path }

    public var errorDescription: String? {
        let place = path.joined(separator: " → ")
        switch reason {
        case .invalid(let problem): return place.isEmpty ? problem : place + ": " + problem
        case .unreadable(let why): return place + ": " + why.description
        case .unknownFeature(let name):
            return "This book uses something that this version of ImageFlow does not know (\(name)). Update ImageFlow to open it. The book was not changed."
        case .newerFormat(let version):
            return "This book was saved by a newer version of ImageFlow (book format \(version); this version reads formats up to \(BookSchema.newestFormat)). Update ImageFlow to open it. The book was not changed."
        }
    }
}
