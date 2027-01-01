#if canImport(ImageFlow)
import Foundation
@testable import ImageFlow
import XCTest

/// In the app because the writer is: it needs no window.
@MainActor
final class PreviewFileWriterAppTests: XCTestCase {
    /// Of two previews of a sheet the one that was written last is on the disk, and its cache link with it: each has its place in the queue before the caller goes on.
    func testAFileHasWhatWasWrittenLast() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("preview-writer-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let writer = PreviewFileWriter(), file = folder.appendingPathComponent("sheet.png")
        for round in 0..<10 {
            // Tasks of the main actor begin in the order in which they are made.
            let writes = (0..<100).map { number in Task { @MainActor in _ = try await writer.write(Data("\(round) \(number)".utf8), places: nil, to: file) } }
            for write in writes { try await write.value }
            XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "\(round) 99")
        }
    }
}
#endif
