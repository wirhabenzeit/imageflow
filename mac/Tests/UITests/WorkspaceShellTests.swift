#if os(macOS)
import AppKit
import ImageFlowUI
import SwiftUI
import XCTest

/// Verifies `BookWorkspaceView` and `BookWorkspaceToolbar` inside a real macOS `NSWindow`:
/// 3-state panes (expanded / 88pt compact rail / hidden), asymmetric status-bar span underneath
/// canvas + inspector, explicit toolbar item IDs with no duplicate sidebar toggle, and live divider drags.
@MainActor
final class WorkspaceShellTests: XCTestCase {
    override func setUp() {
        super.setUp()
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
    }

    private final class ProbeBox: NSView {
        init() { super.init(frame: NSRect(x: 0, y: 0, width: 100, height: 100)) }
        required init?(coder: NSCoder) { fatalError() }
    }

    private struct ProbeRepresentable: NSViewRepresentable {
        let view: NSView
        func makeNSView(context: Context) -> NSView { view }
        func updateNSView(_ nsView: NSView, context: Context) {}
    }

    private func pumpRunLoop(_ seconds: TimeInterval = 0.25) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    private func ancestorSplit(of view: NSView) -> NSSplitView? {
        var current = view.superview
        while let candidate = current {
            if let split = candidate as? NSSplitView { return split }
            current = candidate.superview
        }
        return nil
    }

    func testBookWorkspaceViewLayoutModesToolbarAndDividerDrag() {
        let chrome = BookChromeState()
        chrome.sidebarMode = .expanded
        chrome.inspectorMode = .expanded
        chrome.sidebarLastVisibleMode = .expanded
        chrome.inspectorLastVisibleMode = .expanded
        chrome.sidebarSavedWidth = 220
        chrome.inspectorSavedWidth = 280
        chrome.animatePanelTransitions = false

        let sidebarView = ProbeBox()
        let canvasView = ProbeBox()
        let inspectorView = ProbeBox()
        var canvasCallbacks = 0

        let root = BookWorkspaceView(
            chrome: chrome,
            onCanvasSizeChanged: { _ in canvasCallbacks += 1 },
            onSidebarWidthChanged: { width in
                if chrome.sidebarMode == .expanded, BookWorkspaceView<ProbeRepresentable, ProbeRepresentable, ProbeRepresentable, StatusBarContentView>.sidebarWidths.contains(width.rounded()) {
                    chrome.sidebarSavedWidth = width
                }
            },
            sidebar: { ProbeRepresentable(view: sidebarView) },
            canvasColumn: { ProbeRepresentable(view: canvasView) },
            inspector: { ProbeRepresentable(view: inspectorView) }
        )

        let controller = NSHostingController(rootView: root)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1100, height: 892),
            styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.toolbarStyle = .unifiedCompact
        window.titleVisibility = .hidden
        window.contentViewController = controller
        window.setContentSize(NSSize(width: 1100, height: 892))
        window.orderBack(nil)
        window.layoutIfNeeded()
        pumpRunLoop(0.35)
        defer { window.close() }

        func rect(_ view: NSView) -> NSRect {
            guard view.window != nil else { return .zero }
            return view.convert(view.bounds, to: nil)
        }

        // 1. Initial expanded geometry: sidebar full height, canvas + inspector sit above 26pt status bar.
        XCTAssertEqual(rect(sidebarView).width, 220, accuracy: 1.5)
        XCTAssertEqual(rect(sidebarView).minY, 0, accuracy: 1.5)
        XCTAssertEqual(rect(canvasView).minX, 220, accuracy: 1.5)
        XCTAssertEqual(rect(canvasView).minY, StatusBarContentView.barHeight, accuracy: 1.5)
        XCTAssertEqual(rect(canvasView).width, 600, accuracy: 1.5)
        XCTAssertEqual(rect(inspectorView).minX, 820, accuracy: 1.5)
        XCTAssertEqual(rect(inspectorView).minY, StatusBarContentView.barHeight, accuracy: 1.5)
        XCTAssertEqual(rect(inspectorView).width, 280, accuracy: 1.5)

        // Toolbar has exact explicit IDs and no duplicate system sidebarToggle.
        let ids = window.toolbar?.items.map(\.itemIdentifier.rawValue) ?? []
        XCTAssertFalse(ids.contains("com.apple.SwiftUI.navigationSplitView.toggleSidebar"))
        XCTAssertEqual(ids, [
            "imageflow.sidebar", "imageflow.undo", "imageflow.redo",
            "imageflow.zoom", "imageflow.export", "imageflow.focus", "imageflow.inspector",
        ])

        // 2. Compact 88pt rails for both sidebar and inspector.
        chrome.sidebarLastVisibleMode = .compact
        chrome.sidebarMode = .compact
        chrome.inspectorLastVisibleMode = .compact
        chrome.inspectorMode = .compact
        pumpRunLoop(0.35)
        XCTAssertEqual(rect(sidebarView).width, PanelMode.compactExtent, accuracy: 1.5)
        XCTAssertEqual(rect(inspectorView).width, PanelMode.compactExtent, accuracy: 1.5)
        XCTAssertEqual(rect(canvasView).width, 1100 - 2 * PanelMode.compactExtent, accuracy: 2.0)

        // 3. Hide both panes: canvas takes full window width.
        chrome.sidebarMode = .hidden
        chrome.inspectorMode = .hidden
        pumpRunLoop(0.35)
        XCTAssertEqual(rect(canvasView).minX, 0, accuracy: 1.5)
        XCTAssertEqual(rect(canvasView).width, 1100, accuracy: 1.5)

        // 4. Restore expanded: returns to saved 220 & 280 widths.
        chrome.sidebarLastVisibleMode = .expanded
        chrome.inspectorLastVisibleMode = .expanded
        chrome.sidebarMode = .expanded
        chrome.inspectorMode = .expanded
        pumpRunLoop(0.35)
        XCTAssertEqual(rect(sidebarView).width, 220, accuracy: 1.5)
        XCTAssertEqual(rect(inspectorView).width, 280, accuracy: 1.5)

        // 5. Divider drag updates canvas live and persists saved width across compact -> expanded.
        guard let sidebarSplit = ancestorSplit(of: sidebarView) else {
            return XCTFail("Expected NSSplitView backing NavigationSplitView sidebar")
        }
        let beforeDrag = canvasCallbacks
        for pos in stride(from: CGFloat(220), through: CGFloat(300), by: 20) {
            sidebarSplit.setPosition(pos, ofDividerAt: 0)
            window.layoutIfNeeded()
            pumpRunLoop(0.05)
        }
        XCTAssertGreaterThan(canvasCallbacks, beforeDrag)
        XCTAssertEqual(rect(sidebarView).width, 300, accuracy: 1.5)

        chrome.sidebarLastVisibleMode = .compact
        chrome.sidebarMode = .compact
        pumpRunLoop(0.35)
        XCTAssertEqual(rect(sidebarView).width, PanelMode.compactExtent, accuracy: 1.5)

        chrome.sidebarLastVisibleMode = .expanded
        chrome.sidebarMode = .expanded
        pumpRunLoop(0.35)
        XCTAssertEqual(rect(sidebarView).width, 300, accuracy: 1.5)
    }

    func testNarrowingWindowDoesNotOverwriteSavedPaneWidths() {
        let chrome = BookChromeState()
        chrome.sidebarMode = .expanded
        chrome.inspectorMode = .expanded
        chrome.sidebarSavedWidth = 300
        chrome.inspectorSavedWidth = 320
        chrome.animatePanelTransitions = false

        let sidebarView = ProbeBox()
        let canvasView = ProbeBox()
        let inspectorView = ProbeBox()
        let root = BookWorkspaceView(
            chrome: chrome,
            sidebar: { ProbeRepresentable(view: sidebarView) },
            canvasColumn: { ProbeRepresentable(view: canvasView) },
            inspector: { ProbeRepresentable(view: inspectorView) }
        )

        let controller = NSHostingController(rootView: root)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1100, height: 892),
            styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        window.setContentSize(NSSize(width: 1100, height: 892))
        window.orderBack(nil)
        pumpRunLoop(0.3)
        defer { window.close() }

        window.setContentSize(NSSize(width: 822, height: 700))
        window.layoutIfNeeded()
        pumpRunLoop(0.25)
        XCTAssertEqual(chrome.sidebarSavedWidth, 300, accuracy: 0.5)
        XCTAssertEqual(chrome.inspectorSavedWidth, 320, accuracy: 0.5)
    }
}
#endif
