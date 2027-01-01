import AppKit
import ImageFlowAppSupport
import ImageFlowMacViews
import ImageFlowOpenBook
import ImageFlowPageChannel

/// Answers a request of the editor's page or its frames; nil refuses it.
typealias EditorAnswer = @Sendable (_ url: String, _ upload: HiddenPageUpload?) async -> HiddenPageResponse?

/// An editor engine that can present a book on the whole screen (BookPresentation.swift).
@MainActor
protocol PresentationProviding {
    /// The page at `url` in a view that fills a window, sharp on its screen. The rest is as for `EditorEngine.makeEditorView`, and `closeEditorView` closes it.
    func makePresentationView(frame: NSRect, url: String, renderURL: String, sites: ReachableSites, channel: PageChannel, server: @escaping EditorAnswer) -> NSView?
}

/// The embedded browser that runs the React editor over the selected sheet and renders sheet previews.
/// The embedded Chromium is one (`CEFEngine`), the other shows books with the WebKit of macOS (`WebKitEngine`); `makeEditorEngine` chooses.
@MainActor
protocol EditorEngine: AnyObject, HiddenPageProviding, PresentationProviding {
    var name: String { get }
    /// Called once before `NSApplication.shared` is first used. Throws why the engine cannot run.
    func start() throws
    /// The editor at `url`, whose render frames come from the origin of `renderURL`. Like every view the engine
    /// makes, it navigates only where `NavigationRule` allows and opens no popups or downloads. `channel` becomes the way
    /// to its page and back; closing it when the view closes is the caller's. `sites`: its pages load nothing but what the app serves and these
    /// (`EditorRequestRule`); nil leaves that to the pages' own security policies. `server` answers what is at `origins`, off the main thread; nil for a blank page.
    func makeEditorView(frame: NSRect, url: String, renderURL: String?, sites: ReachableSites?, channel: PageChannel, server: EditorAnswer?) -> NSView?
    /// Takes an editor view `makeEditorView` made out of the window and closes its browser; the page is gone with it.
    func closeEditorView(_ view: NSView)
    /// The view has another frame, or the canvas around it another zoom. `scale`: pixels of the screen for a point of the frame. Afterwards the view's own coordinates are the page's.
    func fit(_ view: NSView, scale: CGFloat)
    /// Whether what the page paints is shown.
    func setActive(_ view: NSView, _ active: Bool)
    /// Gives the page the keys.
    func focus(_ view: NSView)
    /// Whether an open list of the page took the wheel.
    func handlesWheel(_ view: NSView, _ event: NSEvent) -> Bool
    /// The app has taken a drag from the page: for it, the button is up, far from its sheet.
    func endDrag(_ view: NSView)
    /// Closes an open list of the page.
    func dismissPopup(_ view: NSView)
    /// A left click at a point in the view's top-left coordinates.
    func click(_ view: NSView, at point: CGPoint)
    /// Evaluates a JavaScript expression (awaiting a promise) and returns its string value, or JSON for others.
    func evaluate(_ view: NSView, _ expression: String) async throws -> String?
    /// A PNG of the live sheet, whose iframe covers `rect` (CSS pixels) of the editor view.
    func captureLiveSheet(_ view: NSView, rect: CGRect) async throws -> Data
    func stop()
    /// Gives every frame the page has now the means to call the app, which only the page has otherwise. For checks.
    func exposeChannelToFrames(_ view: NSView)
}

extension EditorEngine {
    /// A renderer for full-resolution previews. They are drawn in hidden pages of `source`, which is where the book's previews are drawn: in no engine but that one. The text and the hairlines are
    /// made for the display that `window` is on.
    func makePreviewRenderer(window: NSWindow, source: PreviewSource) -> HiddenPagePreviewRenderer {
        let scale: @MainActor () -> Double = { Double(window.backingScaleFactor) }
        #if IMAGEFLOW_RELEASE
        return HiddenPagePreviewRenderer(source: source, scale: scale)
        #else
        return HiddenPagePreviewRenderer(source: source, scale: scale, detailScale: { EditorPresentation.backingScale.map(Double.init) ?? scale() })
        #endif
    }
}

/// Captures the live editor's sheet when an edit session ends, so the canvas shows the saved revision without
/// rendering it again. Editor overlays are hidden while the capture is taken.
enum LiveSheetSnapshot {
    private static let hideID = "imageflow-native-sheet-snapshot-hide"

    @MainActor
    static func capture(_ view: NSView, engine: EditorEngine, revision: String?, spread: String?) async throws -> SheetPreview {
        let hide = PreviewImage.jsonLiteral(hideID)
        let prepare = """
        (async () => {
          const expectedRevision = \(PreviewImage.jsonLiteral(revision ?? ""));
          const expectedSpread = \(PreviewImage.jsonLiteral(spread ?? ""));
          const deadline = Date.now() + 10000;
          const raf = () => new Promise((resolve) => {
            let settled = false;
            const finish = () => { if (settled) return; settled = true; clearTimeout(timer); resolve(); };
            const timer = setTimeout(finish, 120);
            requestAnimationFrame(finish);
          });
          let frame = null;
          for (;;) {
            frame = [...document.querySelectorAll('iframe.canvas-live-frame')].find((node) => {
              const sheet = node.closest('.canvas-sheet');
              if (!sheet) return false;
              const style = getComputedStyle(sheet);
              if (style.display === 'none' || style.visibility === 'hidden') return false;
              if (!node.hasAttribute('data-current') || !node.hasAttribute('data-ready')) return false;
              if (expectedRevision && node.dataset.revision !== expectedRevision) return false;
              if (expectedSpread && node.dataset.spread !== expectedSpread) return false;
              const rect = node.getBoundingClientRect();
              return rect.width > 0 && rect.height > 0;
            });
            if (frame) break;
            if (Date.now() >= deadline) return JSON.stringify({ ok: false, reason: 'live sheet iframe not ready' });
            await raf();
          }
          let style = document.getElementById(\(hide));
          if (!style) {
            style = document.createElement('style');
            style.id = \(hide);
            (document.head || document.documentElement).appendChild(style);
          }
          style.textContent = `
            .inline-text-editor, .inline-editor-bar, .crop-editor, .crop-toolbar, .edit-popover,
            .item-controls.editing-bar, .element-editor, .guides, .cover-guides,
            .sheet-selection, .facing-page-selection, .active-spread-page,
            .canvas-sheet-hover, .sheet-hover { visibility: hidden !important; }
            html, body, iframe.canvas-live-frame { caret-color: transparent !important; }
          `;
          // The frame has another origin, so it is asked. One that does not answer in time may still be drawing.
          const pictures = await new Promise((resolve) => {
            const { port1, port2 } = new MessageChannel();
            const timer = setTimeout(() => { port1.close(); resolve('drawing'); }, 1000);
            port1.onmessage = ({ data }) => { clearTimeout(timer); port1.close(); resolve(data); };
            frame.contentWindow.postMessage({ type: 'sheet-pictures' }, new URL(frame.src).origin, [port2]);
          });
          await raf();
          await raf();
          const rect = frame.getBoundingClientRect();
          return JSON.stringify({ ok: true, pictures, x: rect.left, y: rect.top, width: rect.width, height: rect.height });
        })()
        """
        let restore = "(() => { document.getElementById(\(hide))?.remove(); return true; })()"
        let raw = try await engine.evaluate(view, prepare)
        guard let raw, let object = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any],
              object["ok"] as? Bool == true,
              let x = (object["x"] as? NSNumber)?.doubleValue, let y = (object["y"] as? NSNumber)?.doubleValue,
              let width = (object["width"] as? NSNumber)?.doubleValue, let height = (object["height"] as? NSNumber)?.doubleValue,
              width >= 1, height >= 1 else {
            _ = try? await engine.evaluate(view, restore)
            throw EditorError("The live sheet is not ready: \(raw ?? "no result")")
        }
        do {
            let png = try await engine.captureLiveSheet(view, rect: CGRect(x: x, y: y, width: width, height: height))
            _ = try? await engine.evaluate(view, restore)
            return SheetPreview(png: png, pictures: (object["pictures"] as? String).flatMap(SheetPreview.Pictures.init) ?? .drawing)
        } catch {
            _ = try? await engine.evaluate(view, restore)
            throw EditorError("Could not capture the live sheet: \(error.localizedDescription)")
        }
    }
}
