import Foundation

/// What is read once, when it is first asked for. What cannot be read is tried again the next time.
final class Loaded<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock(), read: @Sendable () throws -> Value
    private var value: Value?
    init(_ read: @escaping @Sendable () throws -> Value) { self.read = read }
    func get() throws -> Value {
        try lock.withLock {
            if let value { return value }
            let new = try read()
            value = new
            return new
        }
    }
}
