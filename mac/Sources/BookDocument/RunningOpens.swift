import Foundation

/// The books that are being opened. A second request for the same folder joins the first and gets its result.
@MainActor
public final class RunningOpens<Document> {
    public typealias Completion = (Result<Document, Error>, _ joined: Bool) -> Void
    private var waiting: [URL: [Completion]] = [:]

    public init() {}

    public var folders: [URL] { Array(waiting.keys) }

    /// Whether the caller is the first and has to open the book, and then to call `finish`.
    public func join(_ folder: URL, then completion: @escaping Completion) -> Bool {
        let isFirst = waiting[folder] == nil
        waiting[folder, default: []].append(completion)
        return isFirst
    }

    /// Answers everyone who waits, in the order they came. What a completion asks for next is a new opening.
    public func finish(_ folder: URL, _ result: Result<Document, Error>) {
        for (index, completion) in (waiting.removeValue(forKey: folder) ?? []).enumerated() { completion(result, index > 0) }
    }
}

public enum BookPlace {
    /// One URL for one folder: without links, and in the letters the disk has, as a volume may take `BOOK` for `Book`. As it is where nothing is.
    public static func canonical(_ url: URL) -> URL {
        let resolved = url.standardizedFileURL.resolvingSymlinksInPath()
        guard let path = try? resolved.resourceValues(forKeys: [.canonicalPathKey]).canonicalPath else { return resolved }
        return URL(fileURLWithPath: path, isDirectory: true)
    }
}
