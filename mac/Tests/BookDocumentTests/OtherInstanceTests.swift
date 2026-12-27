import XCTest
import ImageFlowBookDocument

final class OtherInstanceTests: XCTestCase {
    func testOnlyOneAppWithTheBundleIDRuns() {
        let own = URL(fileURLWithPath: "/Applications/ImageFlow.app", isDirectory: true), electron = URL(fileURLWithPath: "/Users/a/Old/ImageFlow.app", isDirectory: true)
        func decided(_ running: (pid_t, URL?)...) -> OtherInstance { OtherInstance(bundle: own, process: 1, running: running.map { (process: $0.0, bundle: $0.1) }) }
        XCTAssertEqual(decided(), .none)
        XCTAssertEqual(decided((1, own)), .none, "itself")
        XCTAssertEqual(decided((1, own), (2, URL(fileURLWithPath: "/Applications/../Applications/ImageFlow.app"))), .same(2))
        XCTAssertEqual(decided((1, own), (3, electron)), .other(electron.path))
        XCTAssertEqual(decided((2, own), (3, electron)), .other(electron.path))
        XCTAssertEqual(decided((3, nil)), .other(nil), "a place that is not known may be another one")
    }
}
