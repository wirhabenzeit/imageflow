import ImageFlowTemplateCompiler
import XCTest
@testable import ImageFlowLibrary

final class TemplateArchiveTests: XCTestCase {
    private let files = ["index.tsx": Data(("export default { id: \"travel\" }; // " + String(repeating: "x", count: 400)).utf8), "fonts/é.woff2": Data([0, 1, 2, 3])]
    /// As `writeTemplateArchive` of desktop/template-archive.ts wrote these files.
    private let electrons = Data(base64Encoded: "UEsDBBQAAAgAAAAAIQAThrmLBAAAAAQAAAAOAAAAZm9udHMvw6kud29mZjIAAQIDUEsDBBQAAAgIAAAAIQDEW/foKwAAALQBAAAJAAAAaW5kZXgudHN4S60oyC8qUUhJTUsszSlRqFbITLFSUCopSixLzVFSqLVW0NdXqBgFgwoAAFBLAQIUAxQAAAgAAAAAIQAThrmLBAAAAAQAAAAOAAAAAAAAAAAAAACkgQAAAABmb250cy/DqS53b2ZmMlBLAQIUAxQAAAgIAAAAIQDEW/foKwAAALQBAAAJAAAAAAAAAAAAAACkgTAAAABpbmRleC50c3hQSwUGAAAAAAIAAgBzAAAAggAAAAAA")!

    func testTheFormatIsThatOfTheElectronApp() throws {
        XCTAssertEqual(try TemplateArchive.files(in: electrons), files)
        XCTAssertEqual(try TemplateArchive.data(of: files), electrons)
        XCTAssertEqual(TemplateSnapshot(files: files).templateHash, "1e90587799c664307983657ea07a4e659a38593154d11576a35420a9339ed112")
        var all = files
        all["empty.css"] = Data()
        XCTAssertEqual(try TemplateArchive.files(in: TemplateArchive.data(of: all)), all)
    }

    /// A stored zip with exactly these entries, as another program might write it.
    private func zip(_ entries: [(name: [UInt8], data: String, mode: UInt32)]) -> Data {
        var local = Data(), central = Data()
        func add(_ value: some FixedWidthInteger, _ data: inout Data) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        for (name, text, mode) in entries {
            let bytes = Data(text.utf8), at = UInt32(local.count)
            for isLocal in [true, false] {
                var part = Data()
                add(UInt32(isLocal ? 0x0403_4b50 : 0x0201_4b50), &part)
                if !isLocal { add(UInt16(3 << 8 | 20), &part) }
                for value in [20, 0, 0, 0, 0] as [UInt16] { add(value, &part) }
                add(TemplateArchive.checksum(bytes), &part); add(UInt32(bytes.count), &part); add(UInt32(bytes.count), &part); add(UInt16(name.count), &part); add(UInt16(0), &part)
                if !isLocal { for _ in 0..<3 { add(UInt16(0), &part) }; add(mode << 16, &part); add(at, &part) }
                part.append(contentsOf: name)
                if isLocal { part.append(bytes); local.append(part) } else { central.append(part) }
            }
        }
        var end = Data()
        add(UInt32(0x0605_4b50), &end); add(UInt32(0), &end); add(UInt16(entries.count), &end); add(UInt16(entries.count), &end); add(UInt32(central.count), &end); add(UInt32(local.count), &end); add(UInt16(0), &end)
        return local + central + end
    }
    private func entry(_ name: String, _ data: String = "x", mode: UInt32 = 0o100644) -> (name: [UInt8], data: String, mode: UInt32) { (Array(name.utf8), data, mode) }

    func testWhatOtherProgramsPackIsRead() throws {
        // The Finder's Compress puts the folder around it, and files of its own beside it.
        let found = try TemplateArchive.files(in: zip([entry("Travel/index.tsx", "code"), entry("Travel/fonts/"), entry("Travel/fonts/é.woff2"), entry("__MACOSX/Travel/._index.tsx"), entry("Travel/.DS_Store"),
                                                       entry("Travel/node_modules/a.js"), entry("Travel/.imageflow-sdk/api.json"), (name: Array("Travel/".utf8) + [0x82, 0x2e, 0x74, 0x73], data: "x", mode: 0)]))
        XCTAssertEqual(found.keys.sorted(), ["fonts/é.woff2", "index.tsx", "é.ts"])
        XCTAssertEqual(found["index.tsx"], Data("code".utf8))
    }

    func testWhatCouldDoHarmIsRefused() throws {
        func refusal(_ data: Data, line: UInt = #line) -> String {
            do { _ = try TemplateArchive.files(in: data); XCTFail("read", line: line); return "" } catch { return error.localizedDescription }
        }
        let start = "This file is not a usable ImageFlow template: "
        for name in ["../index.tsx", "/index.tsx", "a//b", "C:/a", "a\\b", "./a"] { XCTAssertEqual(refusal(zip([entry("index.tsx"), entry(name)])), start + name + " has a path outside the template.") }
        XCTAssertEqual(refusal(zip([entry("index.tsx"), entry("link", mode: 0o120777)])), start + "link is a symbolic link. Templates must contain their files.")
        XCTAssertEqual(refusal(zip([entry("index.tsx"), entry("index.tsx")])), start + "index.tsx appears twice.")
        // Refused by what it says of itself, before anything is unpacked.
        XCTAssertEqual(refusal(zip([entry("index.tsx")] + (0..<TemplateArchive.mostEntries).map { entry("\($0)", "") })), start + "it has too many files.")
        // The second says that it alone is as large as all may be together.
        var large = zip([entry("index.tsx"), entry("b")])
        let size = try XCTUnwrap(large.range(of: Data([0x50, 0x4b, 1, 2]), options: .backwards)).lowerBound + 24
        large.replaceSubrange(size..<(size + 4), with: withUnsafeBytes(of: UInt32(TemplateArchive.mostBytes).littleEndian) { Data($0) })
        XCTAssertEqual(refusal(large), start + "it is too large.")
        XCTAssertEqual(refusal(zip([entry("readme.md")])), "This file is not an ImageFlow template: it has no index.tsx.")
        XCTAssertEqual(refusal(Data("no zip at all, and long enough".utf8)), start + "it is not a zip archive.")
        XCTAssertEqual(refusal(Data()), start + "it is not a zip archive.")
        // Every byte of an archive that is changed, and every end that is cut off, gives an error or files, never a crash.
        for at in electrons.indices {
            var damaged = electrons
            damaged[at] ^= 0xff
            _ = try? TemplateArchive.files(in: damaged)
            _ = try? TemplateArchive.files(in: electrons.prefix(at))
        }
        var damaged = electrons
        damaged[45] ^= 1
        XCTAssertEqual(refusal(damaged), start + "fonts/é.woff2 is damaged.")
    }
}
