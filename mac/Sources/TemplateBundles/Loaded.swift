import Foundation
import Synchronization

/// What is read once, when it is first asked for. What cannot be read is tried again the next time.
package final class Loaded<Value: Sendable>: Sendable {
    private let read: @Sendable () throws -> Value
    /// Locked while it is read, so that nobody reads it twice.
    private let value = Mutex<Value?>(nil)
    package init(_ read: @escaping @Sendable () throws -> Value) { self.read = read }
    package func get() throws -> Value {
        try value.withLock { value in
            if let value { return value }
            let new = try read()
            value = new
            return new
        }
    }
}
