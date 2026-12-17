import XCTest
import AppKit
import ImageIO
import IOSurface
import QuartzCore
@testable import NativeCanvas

@MainActor
final class LayerTests: XCTestCase {
    struct Timeout: Error {}

    struct Fixture {
        let urls: [URL]
        let items: [SheetItem]
        let signatures: [[Double]]
    }

    // MARK: - Fixture and canvas setup

    private func loadFixture() throws -> Fixture {
        let environment = ProcessInfo.processInfo.environment
        let packageRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let root = environment["CANVAS_FIXTURE"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? packageRoot.appendingPathComponent(".build/fixture", isDirectory: true)
        guard FileManager.default.fileExists(atPath: root.path) else {
            throw XCTSkip("Set CANVAS_FIXTURE to a starter capture directory; \(root.path) is missing")
        }
        let urls = try FileManager.default.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )
        .filter { $0.pathExtension.lowercased() == "png" }
        .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        guard urls.count >= 4 else {
            throw XCTSkip("Fixture at \(root.path) has fewer than four PNG sheets")
        }
        let items = urls.map { SheetItem(url: $0) }
        guard items.allSatisfy({ $0.isReadable && $0.image != nil }) else {
            throw XCTSkip("Fixture at \(root.path) contains unreadable sheets")
        }
        let signatures = urls.map { fixtureSignature(of: $0) }
        guard signatures.allSatisfy({ !$0.isEmpty }) else {
            throw XCTSkip("Could not sample fixture artwork at \(root.path)")
        }
        return Fixture(urls: urls, items: items, signatures: signatures)
    }

    private func makeCanvas(sheets: [SheetItem]? = nil) -> (NSWindow, CanvasScrollView) {
        _ = NSApplication.shared
        let previous = ProcessInfo.processInfo.environment["CANVAS_LAYERS"]
        setenv("CANVAS_LAYERS", "1", 1)
        defer {
            if let previous { setenv("CANVAS_LAYERS", previous, 1) }
            else { unsetenv("CANVAS_LAYERS") }
        }
        let rect = NSRect(x: 0, y: 0, width: 700, height: 820)
        let window = NSWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let view = CanvasScrollView(frame: rect)
        window.contentView = view
        if let sheets {
            view.document.sheets = sheets
            view.updateDocumentLayout(preservingViewport: false)
        }
        return (window, view)
    }

    // MARK: - Artwork sampling

    private func fixtureSignature(of url: URL) -> [Double] {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions) else { return [] }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 64,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return [] }
        return colorSignature(of: image)
    }

    /// Coarse RGB grid used to identify artwork across thumbnail sizes.
    private func colorSignature(of image: CGImage, side: Int = 12) -> [Double] {
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let drawn = pixels.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(
                data: raw.baseAddress,
                width: side,
                height: side,
                bitsPerComponent: 8,
                bytesPerRow: side * 4,
                space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return [] }
        var signature: [Double] = []
        signature.reserveCapacity(side * side * 3)
        for offset in stride(from: 0, to: pixels.count, by: 4) {
            signature.append(Double(pixels[offset]) / 255)
            signature.append(Double(pixels[offset + 1]) / 255)
            signature.append(Double(pixels[offset + 2]) / 255)
        }
        return signature
    }

    private func signatureDistance(_ a: [Double], _ b: [Double]) -> Double {
        guard !a.isEmpty, a.count == b.count else { return .infinity }
        var total = 0.0
        for index in a.indices {
            total += abs(a[index] - b[index])
        }
        return total / Double(a.count)
    }

    private func nearestFixtureIndex(to signature: [Double], in signatures: [[Double]]) -> (index: Int, distance: Double) {
        var best = 0
        var bestDistance = Double.infinity
        for (index, candidate) in signatures.enumerated() {
            let distance = signatureDistance(signature, candidate)
            if distance < bestDistance {
                best = index
                bestDistance = distance
            }
        }
        return (best, bestDistance)
    }

    private var expectsSurfaceBuffers: Bool {
        ProcessInfo.processInfo.environment["CANVAS_BUFFER"] == "surface"
    }

    private func surfaceContents(of layer: CALayer) -> IOSurface? {
        guard let value = layer.contents, CFGetTypeID(value as AnyObject) == IOSurfaceGetTypeID() else { return nil }
        return value as? IOSurface
    }

    /// Copies a locked BGRA8 IOSurface into a CGImage so it can be sampled without disturbing the live buffer.
    private func surfaceImage(of surface: IOSurface) -> CGImage? {
        let width = IOSurfaceGetWidth(surface)
        let height = IOSurfaceGetHeight(surface)
        guard width > 0, height > 0 else { return nil }
        guard IOSurfaceGetPixelFormat(surface) == 0x42475241 else { return nil } // 'BGRA'
        let bytesPerRow = IOSurfaceGetBytesPerRow(surface)
        let rowBytes = width * 4
        guard bytesPerRow >= rowBytes else { return nil }

        let lockOptions = IOSurfaceLockOptions(rawValue: 1) // kIOSurfaceLockReadOnly
        guard IOSurfaceLock(surface, lockOptions, nil) == 0 else { return nil }
        defer { IOSurfaceUnlock(surface, lockOptions, nil) }

        let baseAddress = IOSurfaceGetBaseAddress(surface)
        var pixels = Data(count: rowBytes * height)
        let copied = pixels.withUnsafeMutableBytes { raw -> Bool in
            guard let destination = raw.baseAddress else { return false }
            for row in 0..<height {
                memcpy(destination.advanced(by: row * rowBytes), baseAddress.advanced(by: row * bytesPerRow), rowBytes)
            }
            return true
        }
        guard copied, let provider = CGDataProvider(data: pixels as CFData) else { return nil }
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: rowBytes,
            space: space,
            bitmapInfo: bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }

    private func artworkImage(of layer: CALayer) -> CGImage? {
        if let value = layer.contents, CFGetTypeID(value as AnyObject) == CGImage.typeID { return (value as! CGImage) }
        if let surface = surfaceContents(of: layer), let image = surfaceImage(of: surface) { return image }
        if let image = layer.contents as? NSImage {
            if let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) { return cgImage }
        }
        for child in layer.sublayers ?? [] {
            if let image = artworkImage(of: child) { return image }
        }
        return nil
    }

    private func matchesFixture(_ layer: CALayer, index: Int, fixture: Fixture) -> Bool {
        guard let image = artworkImage(of: layer) else { return false }
        let signature = colorSignature(of: image)
        let nearest = nearestFixtureIndex(to: signature, in: fixture.signatures)
        return nearest.index == index && nearest.distance < 0.08
    }

    private func assertLayerArtwork(
        _ layer: CALayer,
        matches index: Int,
        fixture: Fixture,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        guard let image = artworkImage(of: layer) else {
            XCTFail("sheet-\(index) has no artwork contents", file: file, line: line)
            return
        }
        let signature = colorSignature(of: image)
        let nearest = nearestFixtureIndex(to: signature, in: fixture.signatures)
        let expected = signatureDistance(signature, fixture.signatures[index])
        XCTAssertEqual(
            nearest.index,
            index,
            "sheet-\(index) shows fixture sheet \(nearest.index); expected distance \(expected), nearest \(nearest.distance)",
            file: file,
            line: line
        )
        XCTAssertLessThan(expected, 0.08, "sheet-\(index) artwork differs from fixture", file: file, line: line)
    }

    // MARK: - Layer discovery and geometry

    private func collectSheetLayers(in root: CALayer?) -> [(index: Int, layer: CALayer)] {
        guard let root else { return [] }
        var found: [(Int, CALayer)] = []
        func visit(_ layer: CALayer) {
            if let name = layer.name, name.hasPrefix("sheet-"),
               let index = Int(name.dropFirst("sheet-".count)), index >= 0 {
                found.append((index, layer))
            }
            for child in layer.sublayers ?? [] { visit(child) }
        }
        for child in root.sublayers ?? [] { visit(child) }
        return found
    }

    private func sheetLayers(in view: CanvasScrollView) -> [(index: Int, layer: CALayer)] {
        let documentLayers = collectSheetLayers(in: view.document.layer)
        if !documentLayers.isEmpty { return documentLayers }
        return collectSheetLayers(in: view.layer)
    }

    private func sheetLayer(_ index: Int, in view: CanvasScrollView) -> CALayer? {
        sheetLayers(in: view).first { $0.index == index }?.layer
    }

    private func assertAligned(
        _ layer: CALayer,
        sheetIndex: Int,
        view: CanvasScrollView,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        guard view.document.sheetFrames.indices.contains(sheetIndex) else {
            XCTFail("No sheet frame for \(sheetIndex)", file: file, line: line)
            return
        }
        let frame = view.document.sheetFrames[sheetIndex]
        // The backing layer shares the flipped document view's coordinate system.
        XCTAssertTrue(layer.superlayer === view.document.layer)
        let expectedY = frame.minY
        XCTAssertEqual(layer.frame.minX, frame.minX, accuracy: 0.75, "sheet-\(sheetIndex) x", file: file, line: line)
        XCTAssertEqual(layer.frame.minY, expectedY, accuracy: 0.75, "sheet-\(sheetIndex) y", file: file, line: line)
        XCTAssertEqual(layer.frame.width, frame.width, accuracy: 0.75, "sheet-\(sheetIndex) width", file: file, line: line)
        XCTAssertEqual(layer.frame.height, frame.height, accuracy: 0.75, "sheet-\(sheetIndex) height", file: file, line: line)
    }

    private func visibleSheetIndices(in view: CanvasScrollView) -> [Int] {
        let visible = view.documentVisibleRect
        guard visible.width > 0, visible.height > 0 else { return [] }
        return view.document.sheetFrames.indices.filter {
            view.document.sheetFrames[$0].intersects(visible)
        }
    }

    // MARK: - Driving the canvas

    private func commit(_ view: CanvasScrollView) {
        view.document.needsDisplay = true
        view.document.layoutSubtreeIfNeeded()
        view.layoutSubtreeIfNeeded()
        if let layer = view.document.layer {
            layer.layoutIfNeeded()
            layer.setNeedsDisplay()
            layer.displayIfNeeded()
        }
        view.displayIfNeeded()
        view.window?.displayIfNeeded()
        CATransaction.flush()
    }

    private func scroll(toSheet index: Int, view: CanvasScrollView) {
        guard view.document.sheetFrames.indices.contains(index) else { return }
        let clipView = view.contentView
        let frame = view.document.sheetFrames[index]
        let size = clipView.bounds.size
        let proposed = CGRect(x: frame.minX, y: frame.minY, width: size.width, height: size.height)
        let constrained = clipView.constrainBoundsRect(proposed)
        clipView.scroll(to: constrained.origin)
        view.reflectScrolledClipView(clipView)
        commit(view)
    }

    private func pinch(by delta: CGFloat, view: CanvasScrollView) {
        let center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
        let windowPoint = view.convert(center, to: nil)
        view.magnify(by: delta, atWindowPoint: windowPoint)
        commit(view)
    }

    private func waitUntil(
        timeout: Duration = .seconds(8),
        _ message: @autoclosure () -> String,
        condition: () -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if condition() { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail(message())
        throw Timeout()
    }

    private func waitForArtwork(
        sheetIndex: Int,
        in view: CanvasScrollView,
        fixture: Fixture,
        timeout: Duration = .seconds(8)
    ) async throws -> CALayer {
        try await waitUntil(
            timeout: timeout,
            "Timed out waiting for aligned sheet-\(sheetIndex) artwork"
        ) {
            commit(view)
            guard let layer = sheetLayer(sheetIndex, in: view) else { return false }
            return matchesFixture(layer, index: sheetIndex, fixture: fixture)
        }
        let layer = try XCTUnwrap(sheetLayer(sheetIndex, in: view), "Missing CALayer named sheet-\(sheetIndex)")
        assertLayerArtwork(layer, matches: sheetIndex, fixture: fixture)
        assertAligned(layer, sheetIndex: sheetIndex, view: view)
        return layer
    }

    // MARK: - Tests

    func testFixtureLayersShowCorrectArtworkAndAlignment() async throws {
        let fixture = try loadFixture()
        let (window, view) = makeCanvas(sheets: fixture.items)
        defer { window.orderOut(nil); window.close() }

        let visible = visibleSheetIndices(in: view)
        XCTAssertFalse(visible.isEmpty, "Expected at least one sheet in the viewport")
        let layers = sheetLayers(in: view)
        XCTAssertEqual(
            Set(layers.map(\.index)).count,
            layers.count,
            "Each sheet should have one named CALayer"
        )
        XCTAssertLessThanOrEqual(layers.count, fixture.items.count)

        // Wait for every visible sheet so the selected sheet cannot hide a blank or stale neighbour.
        for index in visible {
            _ = try await waitForArtwork(sheetIndex: index, in: view, fixture: fixture)
        }
        let named = Dictionary(uniqueKeysWithValues: sheetLayers(in: view).map { ($0.index, $0.layer) })
        let usesSurfaceBuffers = expectsSurfaceBuffers
        for index in visible {
            let layer = try XCTUnwrap(named[index], "Missing CALayer named sheet-\(index)")
            if usesSurfaceBuffers {
                XCTAssertNotNil(
                    surfaceContents(of: layer),
                    "sheet-\(index) should show an IOSurface-backed preview when CANVAS_BUFFER=surface"
                )
            }
            assertAligned(layer, sheetIndex: index, view: view)
            assertLayerArtwork(layer, matches: index, fixture: fixture)
        }
        // Any layer that already has artwork must be aligned and labelled with its own sheet.
        for (index, layer) in named where !visible.contains(index) {
            guard artworkImage(of: layer) != nil else { continue }
            if usesSurfaceBuffers {
                XCTAssertNotNil(
                    surfaceContents(of: layer),
                    "sheet-\(index) should show an IOSurface-backed preview when CANVAS_BUFFER=surface"
                )
            }
            assertAligned(layer, sheetIndex: index, view: view)
            assertLayerArtwork(layer, matches: index, fixture: fixture)
        }
    }

    func testScrollAndPinchReusePersistentAlignedLayers() async throws {
        let fixture = try loadFixture()
        let (window, view) = makeCanvas(sheets: fixture.items)
        defer { window.orderOut(nil); window.close() }

        let initialVisible = visibleSheetIndices(in: view)
        XCTAssertFalse(initialVisible.isEmpty)
        var initialIDs: [Int: ObjectIdentifier] = [:]
        for index in initialVisible {
            let layer = try await waitForArtwork(sheetIndex: index, in: view, fixture: fixture)
            initialIDs[index] = ObjectIdentifier(layer)
            assertAligned(layer, sheetIndex: index, view: view)
        }

        // Scroll a couple of sheets down. A layer that stays in the viewport/neighbour
        // window must be reused, not rebuilt.
        let adjacentTarget = min(2, fixture.items.count - 1)
        XCTAssertGreaterThan(adjacentTarget, 0)
        scroll(toSheet: adjacentTarget, view: view)
        let adjacentLayer = try await waitForArtwork(sheetIndex: adjacentTarget, in: view, fixture: fixture)
        XCTAssertTrue(visibleSheetIndices(in: view).contains(adjacentTarget))
        let adjacentVisible = visibleSheetIndices(in: view)
        for index in adjacentVisible {
            _ = try await waitForArtwork(sheetIndex: index, in: view, fixture: fixture)
        }
        if let keptIndex = initialVisible.first(where: { sheetLayer($0, in: view) != nil }) {
            let keptLayer = try XCTUnwrap(sheetLayer(keptIndex, in: view))
            XCTAssertEqual(
                ObjectIdentifier(keptLayer),
                initialIDs[keptIndex],
                "sheet-\(keptIndex) should keep its layer across an adjacent scroll"
            )
        }

        // Pinch in place: the viewport zoom changes, but every visible layer stays aligned and persistent.
        let magnificationBefore = view.magnification
        let visibleBeforePinch = visibleSheetIndices(in: view)
        let idsBeforePinch = Dictionary(uniqueKeysWithValues: visibleBeforePinch.compactMap { index in
            sheetLayer(index, in: view).map { (index, ObjectIdentifier($0)) }
        })
        pinch(by: 0.35, view: view)
        XCTAssertGreaterThan(view.magnification, magnificationBefore)
        XCTAssertGreaterThan(view.magnification, 1.0)
        for index in visibleBeforePinch {
            guard let layer = sheetLayer(index, in: view) else {
                XCTFail("sheet-\(index) disappeared during pinch")
                continue
            }
            XCTAssertEqual(ObjectIdentifier(layer), idsBeforePinch[index], "sheet-\(index) was recreated during pinch")
            assertAligned(layer, sheetIndex: index, view: view)
        }
        let pinchedVisible = visibleSheetIndices(in: view)
        for index in pinchedVisible {
            let layer = try await waitForArtwork(sheetIndex: index, in: view, fixture: fixture)
            if let oldID = idsBeforePinch[index] {
                XCTAssertEqual(ObjectIdentifier(layer), oldID, "sheet-\(index) layer was replaced during pinch")
            } else {
                XCTAssertNotNil(layer)
            }
            assertAligned(layer, sheetIndex: index, view: view)
        }
        XCTAssertNotNil(adjacentLayer)

        // Far away, old layers are culled so the canvas retains a bounded number of them.
        let farTarget = min(8, fixture.items.count - 1)
        if farTarget > adjacentTarget {
            scroll(toSheet: farTarget, view: view)
            let farLayer = try await waitForArtwork(sheetIndex: farTarget, in: view, fixture: fixture)
            XCTAssertNotNil(farLayer)
            let remaining = sheetLayers(in: view)
            XCTAssertEqual(Set(remaining.map(\.index)).count, remaining.count, "Duplicate named sheet layers")
            XCTAssertLessThanOrEqual(remaining.count, 6, "Canvas should keep only a bounded layer window")
            for index in initialVisible where !remaining.contains(where: { $0.index == index }) {
                XCTAssertNil(sheetLayer(index, in: view), "Offscreen sheet-\(index) layer should be culled")
            }
        }

        // Returning to the top restores the original artwork and alignment.
        scroll(toSheet: 0, view: view)
        for index in initialVisible {
            let layer = try await waitForArtwork(sheetIndex: index, in: view, fixture: fixture)
            assertAligned(layer, sheetIndex: index, view: view)
        }
        let allLayers = sheetLayers(in: view)
        XCTAssertEqual(Set(allLayers.map(\.index)).count, allLayers.count, "Duplicate named sheet layers")
        XCTAssertLessThanOrEqual(allLayers.count, fixture.items.count)
    }

    func testRetainedLayerArtworkStaysBoundedDuringLongScroll() async throws {
        let fixture = try loadFixture()
        let (window, view) = makeCanvas(sheets: fixture.items)
        defer { window.orderOut(nil); window.close() }

        let lastIndex = fixture.items.count - 1
        for target in [0, fixture.items.count / 2, lastIndex] {
            scroll(toSheet: target, view: view)
            _ = try await waitForArtwork(sheetIndex: target, in: view, fixture: fixture)
        }

        let layers = sheetLayers(in: view)
        XCTAssertEqual(Set(layers.map(\.index)).count, layers.count)
        XCTAssertLessThanOrEqual(layers.count, fixture.items.count)
        let retainedArtwork = layers.filter { _, layer in
            guard let image = artworkImage(of: layer) else { return false }
            let signature = colorSignature(of: image)
            return nearestFixtureIndex(to: signature, in: fixture.signatures).distance < 0.08
        }
        let visibleCount = max(visibleSheetIndices(in: view).count, 1)
        // Layers may cover the viewport plus neighbours (and a small cache), but must not
        // accumulate a full decoded backing image for every sheet visited.
        XCTAssertLessThanOrEqual(
            retainedArtwork.count,
            max(6, visibleCount + 4),
            "Too many offscreen layers retain decoded artwork: \(retainedArtwork.count) of \(layers.count) layers"
        )
    }

    func testRevisionReplacesPreviewAndDropsStaleArtwork() async throws {
        let fixture = try loadFixture()
        let (window, view) = makeCanvas()
        defer { window.orderOut(nil); window.close() }

        let original = fixture.items
        let firstCanvas = SheetCanvas(sheets: original, selection: .constant(0), revision: 1)
        let coordinator = firstCanvas.makeCoordinator()
        coordinator.attach(to: view)
        coordinator.sync(sheets: original, revision: 1, selection: 0)

        let originalLayer = try await waitForArtwork(sheetIndex: 0, in: view, fixture: fixture)
        let originalLayerID = ObjectIdentifier(originalLayer)

        // Pick two replacement sheets that are visually far from the original and from each other.
        func farthestIndex(from indices: [Int]) -> Int {
            var best = 1
            var bestDistance = -1.0
            for index in fixture.items.indices where !indices.contains(index) {
                let distance = indices.map {
                    signatureDistance(fixture.signatures[index], fixture.signatures[$0])
                }.min() ?? 0
                if distance > bestDistance {
                    bestDistance = distance
                    best = index
                }
            }
            return best
        }
        let intermediateIndex = farthestIndex(from: [0])
        let finalIndex = farthestIndex(from: [0, intermediateIndex])
        XCTAssertGreaterThan(
            signatureDistance(fixture.signatures[0], fixture.signatures[finalIndex]),
            0.01,
            "Fixture needs visually distinct sheets to check stale replacement"
        )

        var intermediate = original
        intermediate[0] = SheetItem(url: fixture.urls[intermediateIndex])
        coordinator.parent = SheetCanvas(sheets: intermediate, selection: .constant(0), revision: 2)
        coordinator.sync(sheets: intermediate, revision: 2, selection: 0)
        commit(view)

        // Replace again while the previous replacement may still be decoding.
        var replaced = intermediate
        replaced[0] = SheetItem(url: fixture.urls[finalIndex])
        coordinator.parent = SheetCanvas(sheets: replaced, selection: .constant(0), revision: 3)
        coordinator.sync(sheets: replaced, revision: 3, selection: 0)
        commit(view)

        try await waitUntil(
            timeout: .seconds(8),
            "Timed out waiting for replacement artwork"
        ) {
            commit(view)
            guard let layer = sheetLayer(0, in: view) else { return false }
            return matchesFixture(layer, index: finalIndex, fixture: fixture)
        }
        let layer = try XCTUnwrap(sheetLayer(0, in: view))
        XCTAssertEqual(ObjectIdentifier(layer), originalLayerID, "Replacing artwork should reuse sheet-0 layer")
        assertAligned(layer, sheetIndex: 0, view: view)
        assertLayerArtwork(layer, matches: finalIndex, fixture: fixture)

        // Let any late decode from the superseded sheet arrive; it must not overwrite the final preview.
        try await Task.sleep(nanoseconds: 200_000_000)
        commit(view)
        let settled = try XCTUnwrap(sheetLayer(0, in: view))
        assertLayerArtwork(settled, matches: finalIndex, fixture: fixture)
        XCTAssertFalse(matchesFixture(settled, index: 0, fixture: fixture), "Original artwork came back")
        XCTAssertFalse(matchesFixture(settled, index: intermediateIndex, fixture: fixture), "Intermediate artwork came back")
    }
}
