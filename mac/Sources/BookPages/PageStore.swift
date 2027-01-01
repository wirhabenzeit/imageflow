import CryptoKit
import Foundation
import Synchronization

/// What the pages keep of maps and other drawn pictures while the app runs, so that a page that comes with an edit never draws the same map again
/// (desktop/preview-picture-cache.ts). All books share it. One picture is held once, however many names it has. Checks and exports never use it.
public final class PageStore: Sendable {
    private struct Picture { let bytes: Data, type: String; var names: Int }
    private struct Entry { let hash: String; var used: UInt64; var owners: Set<String> }
    private struct State {
        var entries: [String: Entry] = [:], pictures: [String: Picture] = [:]
        var bytes = 0, clock: UInt64 = 0

        mutating func makeRoom(_ size: Int, limit: Int, most: Int) {
            for (name, _) in entries.sorted(by: { $0.value.used < $1.value.used }) {
                guard bytes + size > limit || entries.count >= most else { return }
                remove(name)
            }
        }
        mutating func remove(_ name: String) {
            guard let entry = entries.removeValue(forKey: name), var picture = pictures[entry.hash] else { return }
            picture.names -= 1
            if picture.names > 0 { pictures[entry.hash] = picture; return }
            pictures[entry.hash] = nil
            bytes -= picture.bytes.count
        }
    }
    private let state = Mutex(State())
    private let limit: Int, largest: Int, most: Int

    /// An eighth of the memory, between 1 and 4 GiB: room for the maps of a whole book, in every view.
    public static var budget: Int { min(4 << 30, max(1 << 30, Int(ProcessInfo.processInfo.physicalMemory / 8))) }
    public init(limit: Int = PageStore.budget, largest: Int = 64 << 20, most: Int = 16384) { (self.limit, self.largest, self.most) = (limit, largest, most) }

    /// How much memory the pictures take.
    public var size: Int { state.withLock { $0.bytes } }

    func picture(_ name: String, for owner: String) -> (bytes: Data, type: String)? {
        state.withLock { state in
            guard var entry = state.entries[name], let picture = state.pictures[entry.hash] else { return nil }
            state.clock += 1
            entry.used = state.clock
            entry.owners.insert(owner)
            state.entries[name] = entry
            return (picture.bytes, picture.type)
        }
    }

    /// The status of the answer to a page that stores one.
    func keep(_ data: Data, type: String, as name: String, for owner: String) -> Int {
        guard type.range(of: #"^image/[A-Za-z0-9.+-]+$"#, options: .regularExpression) != nil else { return 415 }
        guard !data.isEmpty else { return 400 }
        guard data.count <= min(largest, limit) else { return 413 }
        let hash = SHA256.hash(data: Data(type.utf8) + [0] + data).map { String(format: "%02x", $0) }.joined()
        state.withLock { state in
            let owners = state.entries[name]?.owners ?? []
            // It keeps the picture that is stored under this name already.
            state.pictures[hash]?.names += 1
            state.remove(name)
            let isNew = state.pictures[hash] == nil
            if isNew ? state.bytes + data.count > limit || state.entries.count >= most : state.entries.count >= most { state.makeRoom(isNew ? data.count : 0, limit: limit, most: most) }
            if isNew { state.pictures[hash] = Picture(bytes: data, type: type, names: 1); state.bytes += data.count }
            state.clock += 1
            state.entries[name] = Entry(hash: hash, used: state.clock, owners: owners.union([owner]))
        }
        return 204
    }

    /// The book is closed: what no other book has asked for goes.
    func release(_ owner: String) {
        state.withLock { state in
            for name in state.entries.filter({ $0.value.owners.contains(owner) }).keys {
                state.entries[name]?.owners.remove(owner)
                if state.entries[name]?.owners.isEmpty == true { state.remove(name) }
            }
        }
    }
}
