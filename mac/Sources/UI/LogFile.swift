import Foundation

/// A log on this Mac, with a line for each thing that happened. It holds nothing of what is in a book, and is never sent anywhere. The Electron app writes the same files (desktop/app-log.ts, desktop/sync-log.ts).
public final class LogFile: @unchecked Sendable {
    public let file: URL
    private let former: URL, maximumBytes: Int
    private let queue = DispatchQueue(label: "ImageFlow log")

    /// `maximumBytes`: the largest it gets before it starts again; the one before it is kept as `<name>.1.log`.
    public init(folder: URL, name: String, maximumBytes: Int) {
        file = folder.appendingPathComponent(name + ".log")
        former = folder.appendingPathComponent(name + ".1.log")
        self.maximumBytes = maximumBytes
    }

    /// Adds a line. In order, and never in the caller's way: a log that cannot be written is none.
    public func note(_ text: String, at date: Date = Date()) {
        let line = Data((date.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: true)) + "Z " + Self.oneLine(text) + "\n").utf8)
        queue.async { [self] in
            let files = FileManager.default
            try? files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            let size = (try? files.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0
            if size > 0, size + line.count > maximumBytes {
                try? files.removeItem(at: former)
                try? files.moveItem(at: file, to: former)
            }
            let descriptor = open(file.path, O_WRONLY | O_APPEND | O_CREAT, 0o644)
            guard descriptor >= 0 else { return }
            // In one piece, as the other app may be writing, too.
            _ = line.withUnsafeBytes { write(descriptor, $0.baseAddress, $0.count) }
            close(descriptor)
        }
    }
    /// Until every line so far is in the file.
    public func finish() { queue.sync {} }

    public static func oneLine(_ text: String) -> String { text.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
    /// What an error says in a log: its name, and the start of its message.
    public static func words(of error: any Error) -> String {
        let error = error as NSError
        return "failed (\(error.domain) \(error.code): \(oneLine(error.localizedDescription).prefix(160)))"
    }
}
