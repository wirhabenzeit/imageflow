import Darwin
import Foundation
import Synchronization

/// One end of a connected socket: JSON objects, each on a line of its own. Lines are read on a thread of the channel, and written in turn on a queue.
/// It lives until the socket is closed: by `close`, or once the other end sends no more, or takes nothing for `stall`.
final class LineChannel: Sendable {
    /// The longest line taken, with its end. Only `line` may change it once the channel has started.
    var longestLine: Int {
        get { longest.load(ordering: .relaxed) }
        set { longest.store(newValue, ordering: .relaxed) }
    }
    private let longest: Atomic<Int>
    private let longestReply: Int
    private let socket: Int32
    private let writes = DispatchQueue(label: "ch.wirhabenzeit.imageflow.agents.write")
    private struct State {
        var isOpen = true, isEnding = false, waiting = 0
    }
    private let state = Mutex(State())

    init(_ socket: Int32, longestLine: Int, longestReply: Int, stall: TimeInterval) {
        (self.socket, self.longestReply) = (socket, longestReply)
        longest = Atomic(longestLine)
        UnixSocket.limitWrites(socket, stall)
    }

    /// `line` says whether to go on; if not, what still comes is thrown away until the other end has closed. `broken`: a line was too long. Both on the
    /// channel's thread. `closed` comes last, once, when the socket is closed and nothing is being written any more.
    func start(line: @escaping @Sendable ([UInt8]) -> Bool, broken: @escaping @Sendable () -> Void, closed: @escaping @Sendable () -> Void) {
        let thread = Thread {
            self.read(line, broken)
            // The other end may still be there: it can end its own half and never take what is written to it.
            self.end()
            self.writes.async {
                self.state.withLock { $0.isOpen = false }
                Darwin.close(self.socket)
                closed()
            }
        }
        // Reading JSON calls itself for each level of nesting.
        thread.stackSize = 4 << 20
        thread.name = "ImageFlow agent connection"
        thread.start()
    }

    private func read(_ line: ([UInt8]) -> Bool, _ broken: () -> Void) {
        var chunk = [UInt8](repeating: 0, count: 64 << 10), buffer: [UInt8] = [], goesOn = true
        while true {
            let count = Darwin.read(socket, &chunk, chunk.count)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { return }
            guard goesOn else { continue }
            var rest = chunk[..<count]
            while goesOn, let end = rest.firstIndex(of: UInt8(ascii: "\n")) {
                // Before the bytes are looked at in any other way.
                guard buffer.count + (end - rest.startIndex) + 1 <= longestLine else { goesOn = false; broken(); break }
                buffer += rest[..<end]
                rest = rest[(end + 1)...]
                let whole = buffer
                buffer = []
                goesOn = line(whole)
            }
            guard goesOn else { buffer = []; continue }
            guard buffer.count + rest.count < longestLine else { goesOn = false; buffer = []; broken(); continue }
            buffer += rest
        }
    }

    /// Writes a line. Throws for one that is too long, also together with what the other end has not taken yet; nothing is written then.
    func send(_ bytes: [UInt8]) throws {
        try state.withLock { state in
            guard state.isOpen, !state.isEnding else { return }
            guard state.waiting + bytes.count + 1 <= longestReply else { throw LinkError.tooLarge }
            state.waiting += bytes.count + 1
            // With the lock, so that what was taken is in the queue before the end of the channel, which closes the socket there: its number may be another file's after that.
            // `async` only adds to the queue, and nothing that holds the lock waits for it.
            writes.async {
                self.write(bytes + [UInt8(ascii: "\n")])
                self.state.withLock { $0.waiting -= bytes.count + 1 }
            }
        }
    }
    private func write(_ bytes: [UInt8]) {
        var at = 0
        while at < bytes.count {
            let count = bytes.withUnsafeBytes { Darwin.write(socket, $0.baseAddress! + at, $0.count - at) }
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { close(); return }
            at += count
        }
    }

    /// Writes what was sent, and then closes. The other end has a moment to read it.
    func end() {
        state.withLock { $0.isEnding = true }
        writes.async { self.shutDown(SHUT_WR) }
        DispatchQueue.global().asyncAfter(deadline: .now() + 5) { [weak self] in self?.close() }
    }
    func close() {
        // Not SHUT_RDWR, which does nothing at all once the other end has ended its half.
        shutDown(SHUT_RD)
        shutDown(SHUT_WR)
    }
    /// Ends a read or a write that waits. The number of a socket that was closed may be another file's by now.
    private func shutDown(_ how: Int32) { state.withLock { state in if state.isOpen { shutdown(socket, how) } } }
}
