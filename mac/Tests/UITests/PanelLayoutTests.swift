#if os(macOS) && DEBUG
import AppKit
@testable import ImageFlowUI
import SwiftUI
import XCTest

/// The bars and panels with long words (`PreviewSample`), from the least width that the window leaves them to a usual one, with and without Increase Contrast.
/// With `IMAGEFLOW_PANEL_PICTURES=<folder>` each is written there as it looks.
@MainActor
final class PanelLayoutTests: XCTestCase {
    private static let controls: Set<String> = ["AXButton", "AXCheckBox", "AXMenuButton", "AXPopUpButton", "AXSlider", "AXTextField", "AXRadioButton"]
    private static let pictures = ProcessInfo.processInfo.environment["IMAGEFLOW_PANEL_PICTURES"].map { URL(fileURLWithPath: $0, isDirectory: true) }

    func testNothingIsCutOffOrCoveredAtAnyWidth() throws {
        for sample in PreviewSample.allCases {
            let least = sample.widths.lowerBound, most = sample.widths.upperBound
            for width in Set([least, (least + most) / 2, most]).sorted() {
                let name = "\(sample) at \(Int(width))"
                let own = NSHostingView(rootView: sample.view(width: width).frame(width: width)).fittingSize
                if let height = sample.height { XCTAssertEqual(own.height, height, accuracy: 0.5, name) }
                let size = CGSize(width: width, height: own.height)
                for (look, appearance, contrast) in [("light", NSAppearance.Name.aqua, ColorSchemeContrast.standard)] + (width == least ? [("light contrast", .aqua, .increased), ("dark contrast", .darkAqua, .increased)] : []) {
                    // Which is otherwise a setting of the whole Mac.
                    let view = sample.view(width: width).environment(\._colorSchemeContrast, contrast)
                    let tree = AccessibilityTree(view, size: size, appearance: appearance), controls = tree.elements.filter { Self.controls.contains($0.role) && !$0.frame.isEmpty }
                    XCTAssertFalse(controls.isEmpty, name)
                    for (index, one) in controls.enumerated() {
                        XCTAssertTrue(tree.bounds.insetBy(dx: -0.5, dy: -0.5).contains(one.frame), "\(name): \(one.label) is cut off, \(one.frame) in \(tree.bounds)")
                        XCTAssertFalse(one.label.isEmpty, "\(name): a control without a name, \(one)")
                        for other in controls[(index + 1)...] where other.frame != one.frame {
                            let both = one.frame.intersection(other.frame)
                            XCTAssertTrue(both.width <= 1 || both.height <= 1, "\(name): \(one.label) over \(other.label)")
                        }
                    }
                    if let folder = Self.pictures { try write(tree, to: folder.appendingPathComponent("\(sample)-\(Int(width))-\(look).png")) }
                }
            }
        }
    }

    /// Whatever the crop bar has no room for is in its menu.
    func testTheMenuOfTheCropBarHasWhatTheBarLeavesOut() {
        let actions: Set<String> = ["Rotate Left", "Rotate Right", "Reset Crop"]
        let bar = EditBarController()
        bar.apply(EditBarState(kind: .crop, label: "Harbour", zoom: 1.4, minZoom: 1, maxZoom: 4, center: .zero, ppi: 240, canReset: true, canTurn: true, canRemove: true))
        let own = NSHostingView(rootView: EditBarContentView(controller: bar)).fittingSize.width
        var seen: [Int] = []
        for room in stride(from: own.rounded(.up), through: 376, by: -20) {
            bar.availableWidth = room
            let inBar = Set(AccessibilityTree(EditBarContentView(controller: bar), size: CGSize(width: room, height: 40)).elements.map(\.label)).intersection(actions)
            let fit: EditBarContentView.CropFit = inBar.count == 3 ? .all : inBar.isEmpty ? .tight : .turnsInMenu
            XCTAssertEqual(Set(NSHostingMenu(rootView: EditBarContentView(controller: bar).photoActions(fit)).items.map(\.title)).intersection(actions), actions.subtracting(inBar), "\(room)")
            if seen.last != inBar.count { seen.append(inBar.count) }
        }
        XCTAssertEqual(seen, [3, 1, 0])
    }

    private func write(_ tree: AccessibilityTree, to file: URL) throws {
        let view = try XCTUnwrap(tree.window.contentView), bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
            NSColor.windowBackgroundColor.setFill()
            view.bounds.fill()
            NSGraphicsContext.restoreGraphicsState()
        }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: file)
    }
}
#endif
