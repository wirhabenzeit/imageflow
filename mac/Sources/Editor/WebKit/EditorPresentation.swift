import AppKit

/// WKWebView is a windowed child. Keep its viewport overlay and resize workaround
/// local to the WebKit build. The async work captures the window controller weakly.
@MainActor
final class EditorPresentation {
    func handlePopupWheel(_ view: NSView, _ event: NSEvent) -> Bool { false }
    func dismissPopup(_ view: NSView) {}
    let usesDocumentSurface = false
    /// Whether AppKit can draw what the editor shows into a bitmap.
    static let isDrawnHere = false
    let editorOverlay = EditorOverlayView()
    var isRevealing: Bool { zoomRevealTask != nil }

    /// The container's frame when the current zoom gesture began. While set, the container keeps that frame and a
    /// GPU transform stretches it onto the sheet, so WebKit's compositor is not resized on every zoom tick.
    var zoomBaseFrame: NSRect?
    var zoomSettleWork: DispatchWorkItem?
    var zoomRevealTask: Task<Void, Never>? {
        didSet { if oldValue != nil, zoomRevealTask == nil { onRevealed?() } }
    }
    /// The editor shows again after a zoom: the edit bar, which holds still meanwhile, follows it again.
    var onRevealed: (() -> Void)?
    var zoomRevealToken: UUID?
    /// A still of the live editor shown over it while WebKit paints its first frame after a zoom resize.
    var zoomCover: ZoomCoverView?
    let zoomSettleDelay: TimeInterval = 0.15

}

extension BookWindowController {
    func prepareEditor(_ view: NSView, container: NSView, rect: CGRect) {
        if container.superview == nil {
            view.autoresizingMask = [.width, .height]
            presentation.editorOverlay.addSubview(container)
        }
        if container.frame != rect { container.frame = rect }
    }

    func setEditorVisible(_ view: NSView, _ visible: Bool) {
        // Keep WKWebView painting while preparing a spread.
        view.alphaValue = visible ? 1 : 0.01
    }

    func settleEditorZoom() {
        presentation.zoomSettleWork?.cancel()
        settleZoomTransform()
    }

    func placeBrowser() {
        syncEditorOverlay()
        guard let active, let container = editorContainer,
              canvas.document.sheetFrames.indices.contains(active) else { return }
        let target = expectedEditorFrame(for: active)
        if let cover = presentation.zoomCover, cover.frame != target { cover.frame = target }
        if presentation.zoomBaseFrame == nil,
           abs(target.width - container.frame.width) <= 0.5, abs(target.height - container.frame.height) <= 0.5 {
            // A pure scroll: the size is unchanged, so just move the container.
            if container.frame.origin != target.origin { container.frame.origin = target.origin }
            return
        }
        // The size changed (zoom or live resize): stretch the latched frame onto the target with a layer
        // transform now, and resize the real frame once, when the changes settle.
        container.wantsLayer = true
        if presentation.zoomBaseFrame == nil {
            guard container.frame.width >= 1, container.frame.height >= 1, target.width >= 1, target.height >= 1 else {
                if container.frame != target { container.frame = target }
                return
            }
            presentation.zoomBaseFrame = container.frame
        }
        guard let base = presentation.zoomBaseFrame, let layer = container.layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.transform = Self.zoomTransform(from: base, to: target, anchor: layer.anchorPoint)
        CATransaction.commit()
        presentation.zoomSettleWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.settleZoomTransform() }
        presentation.zoomSettleWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + presentation.zoomSettleDelay, execute: work)
    }

    /// Maps `base` exactly onto `target` for a layer whose frame is `base` (neither view is flipped, so layer and
    /// parent share the bottom-left origin). A layer transform acts around its anchor point, so a non-zero anchor
    /// adds `(scale - 1) * anchor` to the translation.
    private static func zoomTransform(from base: NSRect, to target: NSRect, anchor: CGPoint) -> CATransform3D {
        let sx = target.width / base.width
        let sy = target.height / base.height
        let tx = target.minX - base.minX + (sx - 1) * anchor.x * base.width
        let ty = target.minY - base.minY + (sy - 1) * anchor.y * base.height
        let move = CATransform3DTranslate(CATransform3DIdentity, tx, ty, 0)
        return CATransform3DScale(move, sx, sy, 1)
    }

    /// Zooming has stopped: drop the transform and give the container its real frame, one crisp resize.
    /// A still of the live editor covers the resize while WebKit repaints. The native sheet preview beneath
    /// cannot serve: it is not re-rendered while its sheet is being edited, so it shows an older crop or text.
    private func settleZoomTransform(revealAfterPaint: Bool = true) {
        presentation.zoomSettleWork = nil
        presentation.zoomRevealTask?.cancel()
        presentation.zoomRevealTask = nil
        removeZoomCover()
        guard presentation.zoomBaseFrame != nil else { return }
        guard let settledActive = active, let container = editorContainer,
              canvas.document.sheetFrames.indices.contains(settledActive) else {
            resetZoomTransform(resizingTo: nil)
            return
        }
        let needsResize = container.frame != expectedEditorFrame(for: settledActive)
        guard revealAfterPaint, needsResize, let browser, browser.alphaValue >= 0.5 else {
            resetZoomTransform(resizingTo: needsResize ? settledActive : nil)
            return
        }
        let token = UUID()
        presentation.zoomRevealToken = token
        presentation.zoomRevealTask = Task { @MainActor [weak self] in
            guard let self else { return }
            // The capture is of the page itself, at the latched size, so the running transform does not matter.
            let png = try? await self.engine.captureLiveSheet(browser, rect: CGRect(origin: .zero, size: browser.bounds.size))
            guard !Task.isCancelled, self.presentation.zoomRevealToken == token else { return }
            guard self.active == settledActive, self.presentation.zoomBaseFrame != nil, !self.coordinator.isClosing else {
                self.presentation.zoomRevealTask = nil
                return
            }
            if let png, let image = NSBitmapImageRep(data: png)?.cgImage {
                let cover = ZoomCoverView(frame: self.expectedEditorFrame(for: settledActive))
                cover.layer?.contents = image
                self.presentation.editorOverlay.addSubview(cover, positioned: .above, relativeTo: container)
                self.presentation.zoomCover = cover
            }
            self.resetZoomTransform(resizingTo: settledActive)
            await self.waitForEditorPaint(browser)
            guard !Task.isCancelled, self.presentation.zoomRevealToken == token else { return }
            self.presentation.zoomRevealTask = nil
            self.removeZoomCover()
        }
    }

    /// Drops the zoom transform and, for a sheet index, gives the container that sheet's real frame.
    private func resetZoomTransform(resizingTo index: Int?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        editorContainer?.layer?.transform = CATransform3DIdentity
        presentation.zoomBaseFrame = nil
        if let index, let container = editorContainer, canvas.document.sheetFrames.indices.contains(index) {
            let target = expectedEditorFrame(for: index)
            if container.frame != target { container.frame = target }
        }
        CATransaction.commit()
    }

    /// Give WebKit time to update layout before removing the cover. This is a heuristic.
    private func waitForEditorPaint(_ browser: NSView) async {
        _ = try? await engine.evaluate(
            browser,
            "new Promise(r => requestAnimationFrame(() => requestAnimationFrame(() => requestAnimationFrame(() => r('ok')))))"
        )
    }

    private func removeZoomCover() {
        presentation.zoomCover?.removeFromSuperview()
        presentation.zoomCover = nil
    }

    /// Ends any zoom transform right now: the container gets its real frame and the pending settle is dropped.
    func clearZoomTransform() {
        presentation.zoomSettleWork?.cancel()
        presentation.zoomRevealTask?.cancel()
        presentation.zoomRevealTask = nil
        settleZoomTransform(revealAfterPaint: false)
    }

    /// Keeps the overlay over exactly the visible viewport (the clip view's frame, which excludes the scrollers).
    private func syncEditorOverlay() {
        if presentation.editorOverlay.superview !== canvas {
            canvas.addSubview(presentation.editorOverlay, positioned: .above, relativeTo: canvas.contentView)
        }
        let viewport = canvas.contentView.frame
        if presentation.editorOverlay.frame != viewport { presentation.editorOverlay.frame = viewport }
    }

    /// Where the editor container belongs for a sheet: the sheet's rect at the current zoom and scroll position,
    /// in the unmagnified overlay, on whole points so the page gets crisp integral CSS pixel sizes.
    func expectedEditorFrame(for index: Int) -> NSRect {
        syncEditorOverlay()
        guard canvas.document.sheetFrames.indices.contains(index) else { return .zero }
        let rect = presentation.editorOverlay.convert(canvas.document.sheetFrames[index], from: canvas.document)
        var frame = NSIntegralRectWithOptions(rect, .alignAllEdgesNearest)
        // The page fits the sheet to the width, so a frame rounded taller than the sheet's aspect shows a white line
        // under it. Trim the bottom instead (the overlay is not flipped, so the top edge is maxY and stays put).
        if rect.width > 0 {
            let fitted = (frame.width * rect.height / rect.width).rounded(.down)
            if frame.height > fitted {
                frame.origin.y += frame.height - fitted
                frame.size.height = fitted
            }
        }
        return frame
    }

}

/// Hosts the editor container above the canvas, in unscaled window coordinates. It never takes a hit itself:
/// clicks, scrolls and the scrollbars beneath it pass through everywhere except the live editor.
final class EditorOverlayView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }
}

/// A still of the live editor that covers it while WebKit repaints after a zoom resize; it never takes events.
final class ZoomCoverView: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.contentsGravity = .resize
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
