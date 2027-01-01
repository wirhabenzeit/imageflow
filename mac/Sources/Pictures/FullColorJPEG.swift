import CoreGraphics
import Foundation

/// Writes a JPEG with the colours at full resolution (4:4:4), which ImageIO does not do at any quality and has no option for: it halves them both ways, so that a thin
/// red line on blue gets blurred edges in print. The quality is that of libjpeg's scale, which the Electron app's print has (desktop/photos.ts): the tables of the
/// standard's annex K, scaled as libjpeg does, and its fixed codes, which make a file 1 to 2 % longer than codes of its own would.
///
/// Each row of blocks is coded by itself, on all cores, and ends with a restart marker.
public enum FullColorJPEG {
    static let largestSide = 65535

    /// Opaque: what is transparent in it is black.
    public static func encode(_ image: CGImage, quality: Int) throws -> Data {
        let width = image.width, height = image.height
        guard width > 0, height > 0, max(width, height) <= largestSide else { throw PictureRenditions.Failure("The picture is too large for a JPEG.") }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB), let profile = space.copyICCData() as Data?,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw PictureRenditions.Failure("Not enough memory to convert the picture.")
        }
        context.interpolationQuality = .none
        context.setBlendMode(.copy)
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let pixels = context.data else { throw PictureRenditions.Failure("Not enough memory to convert the picture.") }

        let tables = [luminance, chrominance].map { scaled($0, quality) }
        let across = (width + 7) / 8, rows = (height + 7) / 8
        let source = Source(pixels: UnsafePointer(pixels.assumingMemoryBound(to: UInt8.self)), stride: context.bytesPerRow, width: width, height: height)
        let coder = RowCoder(across: across, divisors: tables.map(divisors), codes: [(Codes(dcLuminance), Codes(acLuminance)), (Codes(dcChrominance), Codes(acChrominance))])
        var coded = [Data](repeating: Data(), count: rows)
        coded.withUnsafeMutableBufferPointer { all in
            nonisolated(unsafe) let all = all
            DispatchQueue.concurrentPerform(iterations: rows) { all[$0] = coder.code(source, row: $0) }
        }
        var file = header(width, height, tables, profile, interval: across)
        file.reserveCapacity(file.count + coded.reduce(0) { $0 + $1.count + 2 } + 2)
        for (row, data) in coded.enumerated() {
            file.append(data)
            file.append(contentsOf: [0xff, row == rows - 1 ? 0xd9 : 0xd0 + UInt8(row % 8)])
        }
        withExtendedLifetime(context) {}
        return file
    }

    // MARK: The file around the picture

    private static func header(_ width: Int, _ height: Int, _ tables: [[Int]], _ profile: Data, interval: Int) -> Data {
        func two(_ number: Int) -> [UInt8] { [UInt8(number >> 8), UInt8(number & 0xff)] }
        var file = Data([0xff, 0xd8])
        func add(_ marker: UInt8, _ contents: [UInt8]) { file.append(contentsOf: [0xff, marker] + two(contents.count + 2) + contents) }
        add(0xe0, Array("JFIF".utf8) + [0, 1, 1, 0, 0, 1, 0, 1, 0, 0])
        if profile.count < 65000 { add(0xe2, Array("ICC_PROFILE".utf8) + [0, 1, 1] + profile) }
        for (id, table) in tables.enumerated() { add(0xdb, [UInt8(id)] + zigzag.map { UInt8(table[$0]) }) }
        add(0xc0, [8] + two(height) + two(width) + [3] + (0..<3).flatMap { [UInt8($0 + 1), 0x11, $0 == 0 ? 0 : 1] })
        for (id, table) in [(0x00, dcLuminance), (0x10, acLuminance), (0x01, dcChrominance), (0x11, acChrominance)] { add(0xc4, [UInt8(id)] + table.counts + table.symbols) }
        add(0xdd, two(interval))
        add(0xda, [3, 1, 0x00, 2, 0x11, 3, 0x11, 0, 63, 0])
        return file
    }

    /// `jpeg_quality_scaling` of libjpeg.
    static func scaled(_ table: [Int], _ quality: Int) -> [Int] {
        let scale = quality < 50 ? 5000 / max(1, quality) : 200 - 2 * min(100, quality)
        return table.map { min(255, max(1, ($0 * scale + 50) / 100)) }
    }
    /// What the coefficients of the transform below are multiplied by, transposed as those are.
    private static func divisors(_ table: [Int]) -> [SIMD8<Float>] {
        let steps: [Double] = (0..<8).map { $0 == 0 ? 1 : cos(Double($0) * .pi / 16) * 2.0.squareRoot() }
        // In steps with their types written out: an older compiler gives up on the one expression.
        func divisor(_ row: Int, _ column: Int) -> Float {
            let step: Double = Double(table[row * 8 + column]) * steps[row] * steps[column] * 8
            return Float(1 / step)
        }
        return (0..<8).map { (column: Int) -> SIMD8<Float> in
            let values: [Float] = (0..<8).map { (row: Int) -> Float in divisor(row, column) }
            return SIMD8<Float>(values)
        }
    }

    /// `@unchecked`: the pixels are a bare pointer. Nobody writes to them, and who made them waits for all rows.
    private struct Source: @unchecked Sendable { let pixels: UnsafePointer<UInt8>, stride: Int, width: Int, height: Int }
    /// The code of each symbol, and how many bits it has.
    private struct Codes: Sendable {
        var codes = [UInt32](repeating: 0, count: 256), lengths = [UInt32](repeating: 0, count: 256)
        init(_ table: Huffman) {
            var code: UInt32 = 0, at = 0
            for (length, count) in table.counts.enumerated() {
                for _ in 0..<count {
                    let symbol = Int(table.symbols[at])
                    (codes[symbol], lengths[symbol]) = (code, UInt32(length + 1))
                    (code, at) = (code + 1, at + 1)
                }
                code <<= 1
            }
        }
    }

    // MARK: A row of blocks

    private struct RowCoder: Sendable {
        let across: Int, divisors: [[SIMD8<Float>]], codes: [(dc: Codes, ac: Codes)]

        func code(_ source: Source, row: Int) -> Data {
            // 64 coefficients of at most 26 bits, each byte of which may need a second one.
            let room = across * 3 * 64 * 7 + 16, out = UnsafeMutablePointer<UInt8>.allocate(capacity: room)
            var writer = Bits(out: out), before = (0, 0, 0)
            let columns = source.width / 8
            withUnsafeTemporaryAllocation(of: SIMD8<Float>.self, capacity: 24) { planes in
                withUnsafeTemporaryAllocation(of: Int16.self, capacity: 64) { block in
                    for column in 0..<across {
                        for line in 0..<8 {
                            let y = min(row * 8 + line, source.height - 1), start = source.pixels + y * source.stride
                            var red = SIMD8<UInt8>(), green = red, blue = red
                            if column < columns {
                                let at = start + column * 32
                                for i in 0..<8 { (red[i], green[i], blue[i]) = (at[i * 4], at[i * 4 + 1], at[i * 4 + 2]) }
                            } else {
                                for i in 0..<8 {
                                    let at = start + min(column * 8 + i, source.width - 1) * 4
                                    (red[i], green[i], blue[i]) = (at[0], at[1], at[2])
                                }
                            }
                            let r = SIMD8<Float>(red), g = SIMD8<Float>(green), b = SIMD8<Float>(blue)
                            let light: SIMD8<Float> = 0.299 * r + 0.587 * g
                            planes[line] = light + 0.114 * b - 128
                            let toBlue: SIMD8<Float> = -0.168735892 * r - 0.331264108 * g
                            planes[8 + line] = toBlue + 0.5 * b
                            let toRed: SIMD8<Float> = 0.5 * r - 0.418687589 * g
                            planes[16 + line] = toRed - 0.081312411 * b
                        }
                        let first = planes.baseAddress!
                        before.0 = code(first, block.baseAddress!, 0, before.0, &writer)
                        before.1 = code(first + 8, block.baseAddress!, 1, before.1, &writer)
                        before.2 = code(first + 16, block.baseAddress!, 1, before.2, &writer)
                    }
                }
            }
            writer.fill()
            return Data(bytesNoCopy: out, count: writer.count, deallocator: .custom { pointer, _ in pointer.deallocate() })
        }

        /// Answers the block's mean, which the next one is coded against.
        @inline(__always)
        private func code(_ rows: UnsafeMutablePointer<SIMD8<Float>>, _ block: UnsafeMutablePointer<Int16>, _ kind: Int, _ before: Int, _ writer: inout Bits) -> Int {
            transform(rows)
            transpose(rows)
            transform(rows)
            divisors[kind].withUnsafeBufferPointer { by in
                for column in 0..<8 {
                    let values = SIMD8<Int16>(clamping: SIMD8<Int32>((rows[column] * by[column]).rounded(.toNearestOrEven)))
                    for row in 0..<8 { block[row * 8 + column] = values[row] }
                }
            }
            let mean = Int(block[0]), (dc, ac) = codes[kind]
            let step = mean - before, size = Self.bits(step)
            writer.put(dc.codes[size], dc.lengths[size])
            if size > 0 { writer.put(Self.value(step, size), UInt32(size)) }
            var zeros = 0
            for at in 1..<64 {
                let value = Int(block[FullColorJPEG.order[at]])
                if value == 0 { zeros += 1; continue }
                while zeros > 15 {
                    writer.put(ac.codes[0xf0], ac.lengths[0xf0])
                    zeros -= 16
                }
                let size = Self.bits(value), symbol = zeros << 4 | size
                writer.put(ac.codes[symbol], ac.lengths[symbol])
                writer.put(Self.value(value, size), UInt32(size))
                zeros = 0
            }
            if zeros > 0 { writer.put(ac.codes[0], ac.lengths[0]) }
            return mean
        }
        @inline(__always) private static func bits(_ value: Int) -> Int { Int.bitWidth - abs(value).leadingZeroBitCount }
        /// A negative number is written as itself less one, in `size` bits.
        @inline(__always) private static func value(_ value: Int, _ size: Int) -> UInt32 { UInt32((value < 0 ? value - 1 : value) & ((1 << size) - 1)) }

        /// The cosine transform along the columns, by Arai, Agui and Nakajima, with their factors left to `divisors`.
        @inline(__always)
        private func transform(_ d: UnsafeMutablePointer<SIMD8<Float>>) {
            let a0 = d[0] + d[7], a7 = d[0] - d[7], a1 = d[1] + d[6], a6 = d[1] - d[6], a2 = d[2] + d[5], a5 = d[2] - d[5], a3 = d[3] + d[4], a4 = d[3] - d[4]
            let b0 = a0 + a3, b3 = a0 - a3, b1 = a1 + a2, b2 = a1 - a2
            d[0] = b0 + b1
            d[4] = b0 - b1
            let c = (b2 + b3) * 0.707106781
            d[2] = b3 + c
            d[6] = b3 - c
            let e0 = a4 + a5, e1 = a5 + a6, e2 = a6 + a7
            let f = (e0 - e2) * 0.382683433, f2 = 0.541196100 * e0 + f, f4 = 1.306562965 * e2 + f, f3 = e1 * 0.707106781
            let g1 = a7 + f3, g3 = a7 - f3
            d[5] = g3 + f2
            d[3] = g3 - f2
            d[1] = g1 + f4
            d[7] = g1 - f4
        }
        @inline(__always)
        private func transpose(_ d: UnsafeMutablePointer<SIMD8<Float>>) {
            @inline(__always) func pair(_ a: SIMD8<Float>, _ b: SIMD8<Float>) -> (SIMD8<Float>, SIMD8<Float>) {
                (SIMD8(a[0], b[0], a[1], b[1], a[2], b[2], a[3], b[3]), SIMD8(a[4], b[4], a[5], b[5], a[6], b[6], a[7], b[7]))
            }
            for _ in 0..<3 {
                let (a, b) = pair(d[0], d[4]), (c, e) = pair(d[1], d[5]), (f, g) = pair(d[2], d[6]), (h, i) = pair(d[3], d[7])
                (d[0], d[1], d[2], d[3], d[4], d[5], d[6], d[7]) = (a, b, c, e, f, g, h, i)
            }
        }
    }

    private struct Bits {
        let out: UnsafeMutablePointer<UInt8>
        var count = 0
        private var waiting: UInt64 = 0, bits: UInt32 = 0
        init(out: UnsafeMutablePointer<UInt8>) { self.out = out }

        @inline(__always)
        mutating func put(_ value: UInt32, _ length: UInt32) {
            waiting = waiting << UInt64(length) | UInt64(value)
            bits += length
            while bits >= 8 {
                bits -= 8
                let byte = UInt8(truncatingIfNeeded: waiting >> UInt64(bits))
                out[count] = byte
                count += 1
                // So that nothing in the picture looks like a marker.
                if byte == 0xff { out[count] = 0; count += 1 }
            }
        }
        /// To a whole byte, with ones.
        mutating func fill() { if bits > 0 { put(1 << (8 - bits) - 1, 8 - bits) } }
    }

    // MARK: The tables of the standard (ITU T.81, annex K)

    private static let zigzag = [
        0, 1, 8, 16, 9, 2, 3, 10, 17, 24, 32, 25, 18, 11, 4, 5, 12, 19, 26, 33, 40, 48, 41, 34, 27, 20, 13, 6, 7, 14, 21, 28,
        35, 42, 49, 56, 57, 50, 43, 36, 29, 22, 15, 23, 30, 37, 44, 51, 58, 59, 52, 45, 38, 31, 39, 46, 53, 60, 61, 54, 47, 55, 62, 63,
    ]
    /// The same without the checks of an array: it is looked at for each coefficient of each picture.
    nonisolated(unsafe) private static let order: UnsafePointer<Int> = {
        let all = UnsafeMutablePointer<Int>.allocate(capacity: 64)
        all.initialize(from: zigzag, count: 64)
        return UnsafePointer(all)
    }()
    private static let luminance = [
        16, 11, 10, 16, 24, 40, 51, 61, 12, 12, 14, 19, 26, 58, 60, 55, 14, 13, 16, 24, 40, 57, 69, 56, 14, 17, 22, 29, 51, 87, 80, 62,
        18, 22, 37, 56, 68, 109, 103, 77, 24, 35, 55, 64, 81, 104, 113, 92, 49, 64, 78, 87, 103, 121, 120, 101, 72, 92, 95, 98, 112, 100, 103, 99,
    ]
    private static let chrominance = [
        17, 18, 24, 47, 99, 99, 99, 99, 18, 21, 26, 66, 99, 99, 99, 99, 24, 26, 56, 99, 99, 99, 99, 99, 47, 66, 99, 99, 99, 99, 99, 99,
    ] + [Int](repeating: 99, count: 32)

    private struct Huffman { let counts: [UInt8], symbols: [UInt8] }
    private static let dcLuminance = Huffman(counts: [0, 1, 5, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0, 0, 0], symbols: Array(0...11))
    private static let dcChrominance = Huffman(counts: [0, 3, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0], symbols: Array(0...11))
    private static let acLuminance = Huffman(counts: [0, 2, 1, 3, 3, 2, 4, 3, 5, 5, 4, 4, 0, 0, 1, 0x7d], symbols: [
        0x01, 0x02, 0x03, 0x00, 0x04, 0x11, 0x05, 0x12, 0x21, 0x31, 0x41, 0x06, 0x13, 0x51, 0x61, 0x07, 0x22, 0x71, 0x14, 0x32, 0x81, 0x91, 0xa1, 0x08, 0x23, 0x42, 0xb1, 0xc1, 0x15, 0x52, 0xd1, 0xf0,
        0x24, 0x33, 0x62, 0x72, 0x82, 0x09, 0x0a, 0x16, 0x17, 0x18, 0x19, 0x1a, 0x25, 0x26, 0x27, 0x28, 0x29, 0x2a, 0x34, 0x35, 0x36, 0x37, 0x38, 0x39, 0x3a, 0x43, 0x44, 0x45, 0x46, 0x47, 0x48, 0x49,
        0x4a, 0x53, 0x54, 0x55, 0x56, 0x57, 0x58, 0x59, 0x5a, 0x63, 0x64, 0x65, 0x66, 0x67, 0x68, 0x69, 0x6a, 0x73, 0x74, 0x75, 0x76, 0x77, 0x78, 0x79, 0x7a, 0x83, 0x84, 0x85, 0x86, 0x87, 0x88, 0x89,
        0x8a, 0x92, 0x93, 0x94, 0x95, 0x96, 0x97, 0x98, 0x99, 0x9a, 0xa2, 0xa3, 0xa4, 0xa5, 0xa6, 0xa7, 0xa8, 0xa9, 0xaa, 0xb2, 0xb3, 0xb4, 0xb5, 0xb6, 0xb7, 0xb8, 0xb9, 0xba, 0xc2, 0xc3, 0xc4, 0xc5,
        0xc6, 0xc7, 0xc8, 0xc9, 0xca, 0xd2, 0xd3, 0xd4, 0xd5, 0xd6, 0xd7, 0xd8, 0xd9, 0xda, 0xe1, 0xe2, 0xe3, 0xe4, 0xe5, 0xe6, 0xe7, 0xe8, 0xe9, 0xea, 0xf1, 0xf2, 0xf3, 0xf4, 0xf5, 0xf6, 0xf7, 0xf8,
        0xf9, 0xfa,
    ])
    private static let acChrominance = Huffman(counts: [0, 2, 1, 2, 4, 4, 3, 4, 7, 5, 4, 4, 0, 1, 2, 0x77], symbols: [
        0x00, 0x01, 0x02, 0x03, 0x11, 0x04, 0x05, 0x21, 0x31, 0x06, 0x12, 0x41, 0x51, 0x07, 0x61, 0x71, 0x13, 0x22, 0x32, 0x81, 0x08, 0x14, 0x42, 0x91, 0xa1, 0xb1, 0xc1, 0x09, 0x23, 0x33, 0x52, 0xf0,
        0x15, 0x62, 0x72, 0xd1, 0x0a, 0x16, 0x24, 0x34, 0xe1, 0x25, 0xf1, 0x17, 0x18, 0x19, 0x1a, 0x26, 0x27, 0x28, 0x29, 0x2a, 0x35, 0x36, 0x37, 0x38, 0x39, 0x3a, 0x43, 0x44, 0x45, 0x46, 0x47, 0x48,
        0x49, 0x4a, 0x53, 0x54, 0x55, 0x56, 0x57, 0x58, 0x59, 0x5a, 0x63, 0x64, 0x65, 0x66, 0x67, 0x68, 0x69, 0x6a, 0x73, 0x74, 0x75, 0x76, 0x77, 0x78, 0x79, 0x7a, 0x82, 0x83, 0x84, 0x85, 0x86, 0x87,
        0x88, 0x89, 0x8a, 0x92, 0x93, 0x94, 0x95, 0x96, 0x97, 0x98, 0x99, 0x9a, 0xa2, 0xa3, 0xa4, 0xa5, 0xa6, 0xa7, 0xa8, 0xa9, 0xaa, 0xb2, 0xb3, 0xb4, 0xb5, 0xb6, 0xb7, 0xb8, 0xb9, 0xba, 0xc2, 0xc3,
        0xc4, 0xc5, 0xc6, 0xc7, 0xc8, 0xc9, 0xca, 0xd2, 0xd3, 0xd4, 0xd5, 0xd6, 0xd7, 0xd8, 0xd9, 0xda, 0xe2, 0xe3, 0xe4, 0xe5, 0xe6, 0xe7, 0xe8, 0xe9, 0xea, 0xf2, 0xf3, 0xf4, 0xf5, 0xf6, 0xf7, 0xf8,
        0xf9, 0xfa,
    ])
}
