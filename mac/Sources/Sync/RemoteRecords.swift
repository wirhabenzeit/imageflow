import Foundation
import ImageFlowBookCore

// The records of a remote are the document core's (`CommitHeader`, `RemoteIdentity`, `BookTombstone`). Here they are read from the bytes of a store: nil for
// one that is damaged or not whole, and `SyncRemoteError.newerFormat` for one that a newer version wrote. Skipping that would hide commits and make this app
// push a fork.

private func asRemoteError<Record>(_ read: () throws -> Record?) throws -> Record? {
    do { return try read() } catch SyncFormatError.newer { throw SyncRemoteError.newerFormat }
}
private func json(_ bytes: Data) throws -> JSON? {
    // Only a field this version does not know can hold values nested so deeply.
    do { return try JSONParser.parse(bytes) } catch let error as JSONError { if error.reason == .tooDeep { throw SyncFormatError.newer }; return nil }
}

extension CommitHeader {
    static func read(stored bytes: Data) throws -> CommitHeader? { try asRemoteError { try read(Array(bytes)) } }
    func stored() throws -> Data { Data(try encoded()) }
}
extension RemoteIdentity {
    static func read(stored bytes: Data) throws -> RemoteIdentity? { try asRemoteError { try json(bytes).flatMap { try read($0) } } }
    func stored() throws -> Data { Data(try encoded()) }
}
extension BookTombstone {
    static func read(stored bytes: Data) throws -> BookTombstone? { try asRemoteError { try json(bytes).flatMap { try read($0) } } }
    func stored() throws -> Data { Data(try encoded()) }
}

public enum SyncTime {
    /// `toISOString`.
    public static func text(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }
    public static func date(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = .withInternetDateTime
        return formatter.date(from: text)
    }
}
