#if os(macOS)
import AppKit
import ImageFlowBookPages
import ImageFlowLiveEditor
import ImageFlowOpenBook
import ImageFlowPageChannel
import XCTest
@testable import ImageFlowWebPages

/// The picture of the live sheet, taken by WebKit (#539). `SheetCaptureTests` has every way in which one ends, and `LiveEditorAppTests` the same with the embedded Chromium.
@MainActor
final class WebSheetCaptureTests: XCTestCase {
    /// A window that wants nothing of its page.
    private final class Host: LivePageHost {
        func page(_ page: LivePage, hasTold news: LivePage.News) {}
        func page(_ page: LivePage, couldNotFinish failure: PageFailure) {}
        func page(_ page: LivePage, hasEndedWith edits: LivePage.Edits) {}
        func page(_ page: LivePage, asksFor menu: AppAsksContextMenu) {}
        func page(_ page: LivePage, pressed key: AppAsksCanvasKey) -> Bool { false }
        func page(_ page: LivePage, asksFor caption: AppAsksEditCaption) -> Bool { false }
        func page(_ page: LivePage, asksFor files: AppAsksChooseFiles) -> Bool { false }
        func page(_ page: LivePage, hasGuides info: AppAsksCanvasInfo) {}
        func page(_ page: LivePage, says notice: AppAsksShowNotice) {}
        func page(_ page: LivePage, asksFor action: AppAsksSourceAction) -> String? { nil }
    }
    private var host: Host!, window: NSWindow!, view: WebSheetView!, page: LivePage!

    /// Only the channel's part of a page: it gets ready for a picture as it is asked to, and is then busy for `busy` ms if that is set.
    private nonisolated static let document = """
        <!doctype html><style>body { margin: 0; background: #f00 }</style><script>
        window.ended = 0; window.busy = 0;
        let connection = 0, seq = 0;
        const say = (header, body) => window.__imageflowToApp(JSON.stringify({ page: 'p', ...header }) + '\\n' + JSON.stringify(body));
        window.__imageflowChannel = {
          connect(nonce) { seq = 0; say({ type: 'hello', nonce, version: \(PageProtocol.version) }, null); return 'p'; },
          receive(text) {
            const header = JSON.parse(text.split('\\n')[0]);
            if (header.type === 'welcome') connection = header.connection;
            if (header.type !== 'request') return;
            const reply = (body) => say({ type: 'reply', id: header.id, connection, seq: ++seq }, body);
            if (header.kind === 'endCapture') { window.ended++; return reply({ valid: true }); }
            if (header.kind !== 'prepareCapture') return reply({});
            reply({ x: 0, y: 0, width: innerWidth, height: innerHeight, pictures: 'drawn' });
            if (window.busy) setTimeout(() => { for (const end = Date.now() + window.busy; Date.now() < end;); }, 0);
          },
        };
        say({ type: 'ready' }, null);
        </script>
        """
    override func setUp() async throws {
        let channel = PageChannel(log: { _ in }), size = NSRect(x: 0, y: 0, width: 600, height: 400)
        host = Host()
        page = LivePage(channel: channel, drafts: BookDrafts(folder: nil), host: host)
        view = WebSheetView(frame: size, url: PageOrigins.app.editor + "/", frames: PageOrigins.app.render + "/", sites: nil, channel: channel, answer: { _, _ in
            HiddenPageResponse(status: 200, headers: ["content-type": "text/html"], body: Data(Self.document.utf8))
        })
        page.view = view
        // WebKit draws only in a window that is on the screen. Nobody sees this one.
        window = NSWindow(contentRect: size, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0.001
        window.ignoresMouseEvents = true
        window.contentView?.addSubview(view)
        window.orderFrontRegardless()
        view.fit(scale: 2)
        try await wait("the page is there") { self.page.channel.isConnected }
    }
    override func tearDown() async throws {
        view.page.close()
        window.close()
        (host, window, view, page) = (nil, nil, nil, nil)
    }
    private func wait(_ what: String, _ isSo: () async -> Bool) async throws {
        for _ in 0..<400 {
            if await isSo() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTFail("Not within 10 s: " + what)
    }
    private func ended() async -> String? { try? await view.page.evaluate("window.ended") }

    func testAPictureOfABusyPageEndsInTimeAndTheNextOneIsTaken() async throws {
        let capture = SheetCapture(of: page, limits: .init(ready: .seconds(5), picture: .milliseconds(300), end: .milliseconds(300)))
        _ = try await view.page.evaluate("window.busy = 1500")
        let began = ContinuousClock.now
        do { _ = try await capture.take("a", nil); XCTFail("A busy page was pictured") } catch {}
        XCTAssertLessThan(ContinuousClock.now - began, .milliseconds(1400), "It waited for the page")
        try await wait("the page is told to go on") { await ended() != "0" }
        _ = try await view.page.evaluate("window.busy = 0")
        let preview = try await SheetCapture(of: page).take("a", nil)
        XCTAssertGreaterThan(NSBitmapImageRep(data: preview.png)?.pixelsWide ?? 0, 600)
    }

    func testAPictureEndsWithTheRenderer() async throws {
        _ = try await view.page.evaluate("window.busy = 8000")
        let began = ContinuousClock.now, page = page!, taken = Task { try await SheetCapture(of: page, limits: .init(picture: .seconds(7))).take("a", nil) }
        try await Task.sleep(for: .milliseconds(300))
        kill(try XCTUnwrap(view.page.web.value(forKey: "_webProcessIdentifier") as? pid_t), SIGKILL)
        do { _ = try await taken.value; XCTFail("A page that is gone was pictured") } catch {
            XCTAssertEqual((error as? PageFailure)?.code, .pageGone, "\(error)")
        }
        XCTAssertLessThan(ContinuousClock.now - began, .seconds(4), "It waited for the limit")
        XCTAssertTrue(page.channel.hasEnded)
    }
}
#endif
