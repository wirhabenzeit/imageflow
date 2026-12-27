import Foundation

/// What a page of the Electron app has in its `localStorage`, read from Chromium's files (`Local Storage/leveldb` in its folder) without opening them as a database, which would
/// write to them. LevelDB keeps new entries in a log and older ones in sorted tables; of each key the entry with the highest number counts. Whatever cannot be read is left out.
struct ElectronStorage {
    private var values: [String: (number: UInt64, value: Data?)] = [:]
    private let prefix: String

    /// `origin`: as `imageflow://editor`. nil where there are no such files.
    init?(_ userData: URL, origin: String) {
        let folder = userData.appendingPathComponent("Local Storage/leveldb", isDirectory: true)
        guard let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey]), files.contains(where: { $0.lastPathComponent == "CURRENT" }) else { return nil }
        prefix = "_" + origin + "\0\u{1}"
        for file in files where ((try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? .max) < 64 << 20 {
            guard ["log", "ldb", "sst"].contains(file.pathExtension), let data = try? Data(contentsOf: file) else { continue }
            if file.pathExtension == "log" { readLog(Bytes(data)) } else { readTable(Bytes(data)) }
        }
    }

    /// Chromium writes a text as Latin-1 (1) or as UTF-16 (0).
    func text(_ name: String) -> String? {
        guard let value = values[name]?.value, let kind = value.first else { return nil }
        return String(data: value.dropFirst(), encoding: kind == 0 ? .utf16LittleEndian : .isoLatin1)
    }
    /// A value that the page wrote as JSON.
    func json(_ name: String) -> Any? { text(name).flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8), options: .fragmentsAllowed) } }

    private mutating func note(_ key: Data, _ number: UInt64, _ value: Data?) {
        guard let name = String(data: key, encoding: .isoLatin1), name.hasPrefix(prefix) else { return }
        let own = String(name.dropFirst(prefix.count))
        if let known = values[own], known.number > number { return }
        values[own] = (number, value)
    }

    // MARK: - The log

    /// Blocks of 32 KB of records, each a whole batch of changes or a part of one.
    private mutating func readLog(_ log: Bytes) {
        var log = log, batch = Data()
        while log.left >= 7 {
            let room = 32768 - log.at % 32768
            if room < 7 { log.skip(room); continue }
            guard log.skip(4), let length = log.number(2), let kind = log.number(1), let part = log.take(Int(length)) else { return }
            switch kind {
            case 1: readBatch(Bytes(part))
            case 2: batch = part
            case 3: batch += part
            case 4:
                readBatch(Bytes(batch + part))
                batch = Data()
            default: break
            }
        }
    }
    private mutating func readBatch(_ batch: Bytes) {
        var batch = batch
        guard var number = batch.number(8), let count = batch.number(4) else { return }
        for _ in 0..<count {
            guard let kind = batch.number(1), kind <= 1, let key = batch.sized() else { return }
            if kind == 0 { note(key, number, nil) } else {
                guard let value = batch.sized() else { return }
                note(key, number, value)
            }
            number &+= 1
        }
    }

    // MARK: - A table

    /// Its last 48 bytes say where the index is, whose entries say where the blocks of entries are.
    private mutating func readTable(_ table: Bytes) {
        var end = Bytes(table.data.suffix(48))
        guard table.left >= 48, end.varint() != nil, end.varint() != nil, let index = Self.block(table, at: &end) else { return }
        for (_, place) in Self.entries(index) {
            var place = Bytes(place)
            for (key, value) in Self.block(table, at: &place).map(Self.entries) ?? [] where key.count >= 8 {
                var tail = Bytes(key.suffix(8))
                guard let packed = tail.number(8) else { continue }
                note(key.dropLast(8), packed >> 8, packed & 0xff == 1 ? value : nil)
            }
        }
    }
    private static func block(_ table: Bytes, at place: inout Bytes) -> Data? {
        guard let start = place.varint(), let length = place.varint(), start <= UInt64(table.data.count), length < UInt64(table.data.count) else { return nil }
        var bytes = table
        guard bytes.skip(Int(start)), let block = bytes.take(Int(length)), let packing = bytes.number(1) else { return nil }
        return packing == 0 ? block : packing == 1 ? unpacked(block) : nil
    }
    /// Each key has only what differs from the one before it.
    private static func entries(_ block: Data) -> [(key: Data, value: Data)] {
        var tail = Bytes(block.suffix(4)), key = Data(), found: [(Data, Data)] = []
        guard let restarts = tail.number(4), restarts < UInt64(block.count / 4) else { return [] }
        var bytes = Bytes(block.dropLast(4 * Int(restarts) + 4))
        while bytes.left > 0 {
            guard let shared = bytes.varint(), let own = bytes.varint(), let length = bytes.varint(), shared <= UInt64(key.count), own <= UInt64(bytes.left), length <= UInt64(bytes.left),
                  let rest = bytes.take(Int(own)), let value = bytes.take(Int(length)) else { return found }
            key = key.prefix(Int(shared)) + rest
            found.append((key, value))
        }
        return found
    }
    /// Snappy, which Apple's Compression does not have.
    private static func unpacked(_ packed: Data) -> Data? {
        var bytes = Bytes(packed), out: [UInt8] = []
        guard let size = bytes.varint(), size < 64 << 20 else { return nil }
        while bytes.left > 0 {
            guard let tag = bytes.number(1) else { return nil }
            var length = Int(tag >> 2) + 1, back: Int?
            switch tag & 3 {
            case 0:
                if length > 60 {
                    guard let long = bytes.number(length - 60) else { return nil }
                    length = Int(long) + 1
                }
                guard let own = bytes.take(length) else { return nil }
                out += own
                continue
            case 1:
                length = Int(tag >> 2 & 7) + 4
                back = bytes.number(1).map { Int(tag >> 5) << 8 | Int($0) }
            case 2: back = bytes.number(2).map(Int.init)
            default: back = bytes.number(4).map(Int.init)
            }
            guard let back, back > 0, back <= out.count, out.count + length <= Int(size) else { return nil }
            for _ in 0..<length { out.append(out[out.count - back]) }
        }
        return out.count == Int(size) ? Data(out) : nil
    }

    /// Reads on from where it is, and nothing beyond the end.
    private struct Bytes {
        let data: Data
        private(set) var at = 0
        init(_ data: Data) { self.data = data }
        var left: Int { data.count - at }
        @discardableResult mutating func skip(_ count: Int) -> Bool { take(count) != nil }
        mutating func take(_ count: Int) -> Data? {
            guard count >= 0, count <= left else { return nil }
            defer { at += count }
            return data.subdata(in: data.startIndex + at ..< data.startIndex + at + count)
        }
        /// Little-endian, of up to 8 bytes.
        mutating func number(_ count: Int) -> UInt64? { take(count)?.reversed().reduce(0) { $0 << 8 | UInt64($1) } }
        mutating func varint() -> UInt64? {
            var value: UInt64 = 0
            for shift in stride(from: 0, to: 63, by: 7) {
                guard let byte = number(1) else { return nil }
                value |= (byte & 0x7f) << UInt64(shift)
                if byte < 0x80 { return value }
            }
            return nil
        }
        mutating func sized() -> Data? { varint().flatMap { $0 <= UInt64(left) ? take(Int($0)) : nil } }
    }
}
