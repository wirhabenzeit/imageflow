import XCTest
@testable import ImageFlowPictures

/// Times on a real preview store, for issue #614. Give it a copy; it is read, never written:
///   IMAGEFLOW_REAL_PROXIES=<copy of Cache/proxies> swift test --package-path mac -c release -Xswiftc -enable-testing --filter PicturesMeasurements
final class PicturesMeasurements: PicturesTestCase {
    private func copied() throws -> (PicturePreviewStore, [String]) {
        guard let path = ProcessInfo.processInfo.environment["IMAGEFLOW_REAL_PROXIES"] else { throw XCTSkip("Set IMAGEFLOW_REAL_PROXIES to a copy of a preview store.") }
        // Looking a preview up touches its times, so the store works on a copy of its own (a clone on one volume).
        let own = folder.appendingPathComponent("proxies")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: path), to: own)
        let digests = names(own).filter { $0.contains("-preview-v1.") }.map { String($0.prefix(64)) }
        // Read once, so that every round finds the files in the system's cache alike.
        for name in names(own) { _ = try Data(contentsOf: own.appendingPathComponent(name)) }
        return (try PicturePreviewStore(folder: own), digests)
    }

    func testStripThumbnails() async throws {
        let (store, digests) = try copied()
        print("MEASURE \(digests.count) previews")
        for atOnce in [1, 4, 8] {
            let folder = folder.appendingPathComponent("renditions-\(atOnce)")
            for round in ["cold", "warm"] {
                // A launch: nothing is known but the digests.
                let clock = ContinuousClock(), start = clock.now
                let renditions = try PictureRenditions(folder: folder, atOnce: atOnce)
                let sources = digests.compactMap { digest in PictureRenditions.Source(preview: digest, in: store).map { (id: digest, source: $0) } }
                var made = 0
                for await (_, file) in renditions.thumbnails(sources) where (try? file.get()) != nil { made += 1 }
                let time = clock.now - start
                XCTAssertEqual(made, digests.count)
                print("MEASURE thumbnails \(atOnce) at once, \(round): \(time.formatted(.units(allowed: [.milliseconds]))), \(time / digests.count) each")
            }
        }
        let bytes = names(folder.appendingPathComponent("renditions-8")).compactMap { FileStamp(folder.appendingPathComponent("renditions-8/" + $0))?.size }.reduce(0, +)
        print("MEASURE thumbnails take \(bytes / 1000) KB")
    }

    /// What a fetched preview costs before it is stored. The stored ones stand in for a library's, though they are compressed already.
    func testCompacting() async throws {
        let (store, digests) = try copied()
        let inputs = stride(from: 0, to: digests.count, by: max(1, digests.count / 200)).compactMap { store.bytes(digests[$0]) }
        for atOnce in [1, 4, 8] {
            let queue = PictureWorkQueue(atOnce: atOnce), clock = ContinuousClock(), start = clock.now
            await forEachPicture(inputs, atOnce: atOnce) { input in _ = try? await queue.run { try PicturePreview.compact(input).count } }
            print("MEASURE compacting \(inputs.count) previews, \(atOnce) at once: \((clock.now - start) / inputs.count) each")
        }
    }
}
