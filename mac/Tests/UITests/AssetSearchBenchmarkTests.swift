import Foundation
@testable import ImageFlowUI
import XCTest

/// What one change of the Asset panel's search costs the main actor, on photos grouped by day (#795). Only the model: nothing is drawn. The times of a release build,
/// at 1,200 and 5,000 photos: `IMAGEFLOW_ASSET_SEARCH_MEASURE=1 swift test --package-path mac -c release -Xswiftc -enable-testing --filter AssetSearchBenchmarkTests`.
@MainActor
final class AssetSearchBenchmarkTests: XCTestCase {
    private static let isMeasured = ProcessInfo.processInfo.environment["IMAGEFLOW_ASSET_SEARCH_MEASURE"] == "1"
    /// How many photos the selective query finds.
    private static let rare = 25

    /// Days of 40 photos, a few minutes apart, imported in another order than they were shot.
    private static func photos(_ count: Int, caption: String) -> [PhotoAsset] {
        let photos = (0..<count).map { index in
            let day = index / 40, minute = index % 40 * 14
            return PhotoAsset(
                id: "photo-\(index)", title: index % (count / rare) == 0 ? "Lighthouse \(index)" : "DSC_\(10_000 + index)", fileName: "DSC_\(10_000 + index).jpg", thumbnailPath: nil, originalPath: nil,
                rating: nil, flag: nil, usage: "", unused: index % 3 == 0, aspectRatio: 1.5, provider: "package", properties: [], caption: caption,
                captured: String(format: "2025-%02d-%02dT%02d:%02d:00", day / 28 + 1, day % 28 + 1, 8 + minute / 60, minute % 60), importIndex: index * 7919 % count)
        }
        return AssetListing.sorted(photos, by: .capture)
    }

    private struct Query {
        let name: String
        /// Each change types the next of them.
        let texts: [String]
        /// How many photos of `count` it leaves.
        let found: (_ count: Int) -> Int
        /// Typed before each change, without being timed.
        var before: String?
    }
    private static let queries = [
        Query(name: "broad", texts: ["tri", "trip"], found: { $0 }),
        Query(name: "selective", texts: ["light", "lighthouse"], found: { _ in rare }),
        Query(name: "empty", texts: ["zzz", "zzzz"], found: { _ in 0 }),
        Query(name: "clear", texts: [""], found: { $0 }, before: "trip"),
    ]

    /// The median of twelve changes in ms, after two that do not count.
    private func median(_ query: Query, _ model: AssetStripModel, photos count: Int) -> Double {
        var times: [Double] = []
        for change in 0..<14 {
            if let before = query.before { model.setSearch(before) }
            let start = DispatchTime.now().uptimeNanoseconds
            model.setSearch(query.texts[change % query.texts.count])
            let time = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
            if change >= 2 { times.append(time) }
            XCTAssertEqual(model.visibleCount, query.found(count), query.name)
            XCTAssertEqual(model.sections.reduce(0) { $0 + $1.assets.count }, query.found(count), query.name)
        }
        times.sort()
        return (times[5] + times[6]) / 2
    }

    /// Release-build budget when measuring with `IMAGEFLOW_ASSET_SEARCH_MEASURE=1`. Debug CI runs stay deterministic by asserting results here and
    /// enforcing zero re-sorting/re-grouping in `testASearchSortsAndGroupsNothingAgain`.
    private static let limit = 10.0

    func testAKeystrokeInTheSearchOfALargeBook() {
        // Where the search leaves ASCII, it is Foundation's.
        let accented = [Query(name: "broad, accented captions", texts: ["zur", "zuri"], found: { $0 })]
        for count in Self.isMeasured ? [1_200, 5_000] : [1_200] {
            check(Self.queries, "Trip to Italy", count, by: .capture)
            guard Self.isMeasured else { continue }
            check(Self.queries, "Trip to Italy", count, by: .name)
            check(accented, "Ausflug nach Zürich", count, by: .capture)
        }
    }

    private func check(_ queries: [Query], _ caption: String, _ count: Int, by sort: AssetViewOptions.PhotoSort) {
        let model = AssetStripModel()
        model.apply(AssetState(photos: Self.photos(count, caption: caption), texts: []))
        model.updateView { ($0.grouping, $0.photoSort) = (.day, sort) }
        for query in queries {
            let time = median(query, model, photos: count)
            if Self.isMeasured {
                print("MEASURE \(count) photos by \(sort.rawValue), \(query.name): \(String(format: "%.2f", time)) ms")
                XCTAssertLessThan(time, Self.limit, "\(count) photos by \(sort.rawValue), \(query.name)")
            }
        }
    }
}
