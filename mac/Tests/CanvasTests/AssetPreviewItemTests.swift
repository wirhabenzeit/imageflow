@testable import ImageFlowMacViews
import QuickLookUI
import XCTest

final class AssetPreviewItemTests: XCTestCase {
    /// As Quick Look does while it loads a file: through Objective-C, on a thread of its own. An item of the main actor ends the process here.
    func testQuickLookReadsAnItemOffTheMainThread() async {
        let file = URL(fileURLWithPath: "/photos/a.jpg")
        let item = await MainActor.run { AssetPreviewItem(url: file, title: "Mine") }
        let read: (isMain: Bool, url: URL?, title: String?) = await withCheckedContinuation { done in
            DispatchQueue.global().async {
                done.resume(returning: (Thread.isMainThread, item.value(forKey: "previewItemURL") as? URL, item.value(forKey: "previewItemTitle") as? String))
            }
        }
        XCTAssertFalse(read.isMain)
        XCTAssertEqual(read.url, file)
        XCTAssertEqual(read.title, "Mine")
    }
}
