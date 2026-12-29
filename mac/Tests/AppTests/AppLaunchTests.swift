import AppKit
import XCTest

/// Runs in the app itself (the target ImageFlowAppTests of ImageFlow.xcodeproj, whose host is ImageFlow.app): what it has made of itself once it is launched,
/// asked of AppKit in the same process. The test plan ImageFlowApp of the scheme starts it as a check, in the background and with folders of its own in .build/xcode/app-tests.
/// It is a plan apart: what makes the app a check (IMAGEFLOW_TEST_CONTROL) would hold for the package's tests in ImageFlow.xctestplan too, and some of those are about the app of a user.
@MainActor
final class AppLaunchTests: XCTestCase {
    override func setUp() async throws {
        try XCTSkipUnless(Bundle.main.bundleURL.lastPathComponent == "ImageFlow.app", "Only in the app: the test plan ImageFlowApp of mac/ImageFlow.xcodeproj")
    }

    private func welcome() throws -> NSWindow {
        if !NSApp.windows.contains(where: { $0.title == "Welcome to ImageFlow" && $0.isVisible }),
           let windowMenu = NSApp.mainMenu?.items.first(where: { $0.submenu?.title == "Window" })?.submenu,
           let item = windowMenu.items.first(where: { $0.title == "Welcome to ImageFlow" }),
           let action = item.action {
            // An earlier test class in the same app process may have closed the startup Welcome window in tearDown.
            NSApp.sendAction(action, to: item.target, from: item)
        }
        let end = Date().addingTimeInterval(20)
        while true {
            if let window = NSApp.windows.first(where: { $0.title == "Welcome to ImageFlow" && $0.isVisible }) { return window }
            guard Date() < end else { return try XCTUnwrap(nil, "Welcome did not open") }
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
    }

    func testTheAppIsLaunchedWithItsMenus() throws {
        XCTAssertTrue(NSRunningApplication.current.isFinishedLaunching)
        XCTAssertEqual(NSApp.delegate.map { String(describing: type(of: $0)) }, "DocumentAppDelegate")
        let menus = try XCTUnwrap(NSApp.mainMenu).items.compactMap { $0.submenu?.title }
        for title in ["File", "Edit", "View", "Window", "Help"] { XCTAssertTrue(menus.contains(title), title) }
    }

    func testWelcomeHasItsChromeAndStaysInTheBackground() throws {
        let window = try welcome()
        XCTAssertTrue(window.styleMask.isSuperset(of: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]))
        XCTAssertEqual(window.titleVisibility, .hidden)
        XCTAssertTrue(window.titlebarAppearsTransparent)
        XCTAssertGreaterThanOrEqual(window.frame.width, 660)
        XCTAssertGreaterThanOrEqual(window.frame.height, 420)
        XCTAssertEqual(NSApp.activationPolicy(), .accessory)
        XCTAssertLessThan(window.level.rawValue, NSWindow.Level.normal.rawValue)
    }
}
