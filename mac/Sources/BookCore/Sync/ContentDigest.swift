/// SHA-256, by which a remote names and checks every blob. Written out because the core imports Foundation only
/// (`PortabilityTests`), which has none; the tests compare it with CryptoKit. It is for what the core makes itself, a
/// snapshot and a revision: files are read, and hashed as they are read, by whoever reaches the disk.
public enum ContentDigest {
    /// The digest of `bytes`, in lower-case hexadecimal.
    public static func of(_ bytes: [UInt8]) -> String {
        var state: [UInt32] = [0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19]
        var schedule = [UInt32](repeating: 0, count: 64)
        let whole = bytes.count & ~63
        // What follows the last whole block, a 1 bit, zeros, and the length in bits.
        var tail = Array(bytes[whole...]) + [0x80]
        while tail.count % 64 != 56 { tail.append(0) }
        tail += (0..<8).map { UInt8(truncatingIfNeeded: (UInt64(bytes.count) * 8) >> (56 - 8 * $0)) }
        bytes.withUnsafeBufferPointer { compress($0, upTo: whole, &state, &schedule) }
        tail.withUnsafeBufferPointer { compress($0, upTo: tail.count, &state, &schedule) }
        let digits = Array("0123456789abcdef".utf8)
        return String(decoding: state.flatMap { word in (0..<8).map { digits[Int(word >> (28 - 4 * UInt32($0))) & 15] } }, as: UTF8.self)
    }

    /// Plain loops over plain memory: a debug build, which the tests are, runs them several times faster than ranges.
    private static func compress(_ bytes: UnsafeBufferPointer<UInt8>, upTo end: Int, _ state: inout [UInt32], _ schedule: inout [UInt32]) {
        state.withUnsafeMutableBufferPointer { h in schedule.withUnsafeMutableBufferPointer { w in constants.withUnsafeBufferPointer { k in
            var block = 0
            while block < end {
                var n = 0
                while n < 16 {
                    let at = block + 4 * n
                    w[n] = UInt32(truncatingIfNeeded: bytes[at]) << 24 | UInt32(truncatingIfNeeded: bytes[at + 1]) << 16 | UInt32(truncatingIfNeeded: bytes[at + 2]) << 8 | UInt32(truncatingIfNeeded: bytes[at + 3])
                    n += 1
                }
                while n < 64 {
                    let x = w[n - 15], y = w[n - 2]
                    let low = (x &>> 7 | x &<< 25) ^ (x &>> 18 | x &<< 14) ^ (x &>> 3), high = (y &>> 17 | y &<< 15) ^ (y &>> 19 | y &<< 13) ^ (y &>> 10)
                    w[n] = w[n - 16] &+ low &+ w[n - 7] &+ high
                    n += 1
                }
                var a = h[0], b = h[1], c = h[2], d = h[3], e = h[4], f = h[5], g = h[6], i = h[7]
                n = 0
                while n < 64 {
                    let sum1 = (e &>> 6 | e &<< 26) ^ (e &>> 11 | e &<< 21) ^ (e &>> 25 | e &<< 7), choice = (e & f) ^ (~e & g)
                    let first = i &+ sum1 &+ choice &+ k[n] &+ w[n]
                    let sum0 = (a &>> 2 | a &<< 30) ^ (a &>> 13 | a &<< 19) ^ (a &>> 22 | a &<< 10), majority = (a & b) ^ (a & c) ^ (b & c)
                    i = g; g = f; f = e; e = d &+ first
                    d = c; c = b; b = a; a = first &+ sum0 &+ majority
                    n += 1
                }
                h[0] &+= a; h[1] &+= b; h[2] &+= c; h[3] &+= d; h[4] &+= e; h[5] &+= f; h[6] &+= g; h[7] &+= i
                block += 64
            }
        } } }
    }

    private static let constants: [UInt32] = [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5, 0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
        0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da, 0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
        0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85, 0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
        0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3, 0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2]
}
