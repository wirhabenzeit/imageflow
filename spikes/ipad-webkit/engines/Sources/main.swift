// bench cef|webkit BOOK : opens a book with one engine, shows and pictures every sheet, and prints times and memory as JSON.
import AppKit
import ImageFlowBookPages
import ImageFlowOpenBook
import ImageFlowPageChannel
import ImageFlowWebPages
import WebKit

/// What is tried, in the environment: `GAP=app` shows the book with the Mac app's own WebKit pages (mac/Sources/WebPages) in place of the spike's; `GAP=sync,far,merge,small`
/// are ways of printing (print.swift).
let gap = Set((ProcessInfo.processInfo.environment["GAP"] ?? "").split(separator: ",").map(String.init))

/// What a comparison without the app's windows has no use for.
extension CEFEngine {
    func makePresentationView(frame: NSRect, url: String, renderURL: String, sites: ReachableSites, channel: PageChannel, server: @escaping EditorAnswer) -> NSView? { nil }
    func presentationMoved(_ view: NSView, scale: CGFloat) {}
    func fit(_ view: NSView, scale: CGFloat) {}
    func setActive(_ view: NSView, _ active: Bool) {}
    func focus(_ view: NSView) {}
    func handlesWheel(_ view: NSView, _ event: NSEvent) -> Bool { false }
    func endDrag(_ view: NSView) {}
    func dismissPopup(_ view: NSView) {}
}

/// This process and every one it answers for: CEF's helpers are its children, WebKit's processes belong to launchd and are only its responsibility.
enum Processes {
    struct Usage: Encodable { var name: String, footprintMB: Double, cpuMs: Double }
    private static let responsible: @convention(c) (pid_t) -> pid_t = unsafeBitCast(dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid"), to: (@convention(c) (pid_t) -> pid_t).self)
    private static let tick: Double = { var t = mach_timebase_info_data_t(); mach_timebase_info(&t); return Double(t.numer) / Double(t.denom) / 1e6 }()
    static func all() -> [Usage] {
        var pids = [pid_t](repeating: 0, count: 8192)
        let count = Int(proc_listallpids(&pids, Int32(pids.count * 4))), me = getpid()
        return pids.prefix(count).filter { pid in
            var info = proc_bsdinfo()
            let isChild = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.size)) > 0 && info.pbi_ppid == UInt32(me)
            return pid == me || isChild || responsible(pid) == me
        }.compactMap { pid in
            var usage = rusage_info_v4(), name = [CChar](repeating: 0, count: 256)
            guard withUnsafeMutablePointer(to: &usage, { $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) } }) == 0 else { return Usage(name: "unreadable \(pid)", footprintMB: 0, cpuMs: 0) }
            proc_name(pid, &name, 256)
            return Usage(name: pid == me ? "app" : String(cString: name), footprintMB: (Double(usage.ri_phys_footprint) / 1_048_576 * 10).rounded() / 10, cpuMs: (Double(usage.ri_user_time + usage.ri_system_time) * tick).rounded())
        }
    }
}
final class Told: NSObject, WKScriptMessageHandler {
    static var all: [String] = []
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) { Self.all.append("\(message.body)") }
}
struct Moment: Encodable { var at: String, totalMB: Double, cpuMs: Double, processes: [Processes.Usage] }
struct Report: Encodable { var engine: String, book: String, times: [String: [Double]] = [:], memory: [Moment] = [], notes: [String] = [], frames: String? = nil }

let engineName = CommandLine.arguments[1], bookName = CommandLine.arguments[2], isCEF = engineName == "cef"
let started = Date()
var result = Report(engine: engineName, book: bookName)
func ms(_ from: Date) -> Double { (Date().timeIntervalSince(from) * 10000).rounded() / 10 }

let engine = MainActor.assumeIsolated { () -> CEFEngine? in
    guard isCEF else { return nil }
    let engine = CEFEngine()
    do { try engine.start() } catch { fputs("\(error)\n", stderr); exit(1) }
    return engine
}
result.times["engine started"] = [ms(started)]
let app = NSApplication.shared
app.setActivationPolicy(.accessory)

@MainActor func measure() async throws {
    func remember(_ at: String) {
        fputs("\(ms(started)) \(at)\n", stderr)
        let all = Processes.all()
        result.memory.append(Moment(at: at, totalMB: (all.map(\.footprintMB).reduce(0, +)).rounded(), cpuMs: all.map(\.cpuMs).reduce(0, +), processes: all))
    }
    let size = CGSize(width: 1000, height: 505)
    let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: 40, y: 40), size: size), styleMask: [.titled], backing: .buffered, defer: false)
    window.title = "Bench: " + engineName
    window.level = .floating
    window.orderFrontRegardless()
    let stage = window.contentView!
    WebKitHiddenPages.stage = stage
    // Behind a locked screen no window counts as visible, and WebKit then hardly draws; Chromium draws off screen and does not ask. WebKit's own tests switch this off so.
    // Private: only here.
    Views.made = { web in
        let off = NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")
        let probe = ProcessInfo.processInfo.arguments.dropFirst(3).first
        if probe == "frames" || probe == "short" {
            web.configuration.userContentController.add(Told(), name: "bench")
            // Who ends the page's wait for a painted frame: the frame, or its 100 ms timer. "short": that timer is 20 ms.
            web.configuration.userContentController.addUserScript(WKUserScript(source: """
                (() => { const wait = window.setTimeout, say = (t) => webkit.messageHandlers.bench.postMessage((parent === window ? 'page ' : 'frame ') + t), at = () => Math.round(performance.now());
                  window.setTimeout = (f, ms, ...rest) => { if (ms !== 100) return wait(f, ms, ...rest);
                    const from = performance.now(), seen = []; const step = () => { seen.push(performance.now() - from); seen.length < 6 ? requestAnimationFrame(step) : say(seen.map(Math.round).join(' ')); }; requestAnimationFrame(step);
                    return wait(f, \(probe == "short" ? 20 : 100), ...rest); }; })()
                """, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        }
        // `sync`: a photo that was decoded for the screen, or by `decode()`, is stored in the PDF without its JPEG. So each is decoded as it is painted, and `decode()` only waits for it to load.
        if gap.contains("sync") {
            web.configuration.userContentController.addUserScript(WKUserScript(source: """
                (() => { const sync = (n) => { if (n.tagName === 'IMG') n.decoding = 'sync'; else if (n.querySelectorAll) for (const i of n.querySelectorAll('img')) i.decoding = 'sync'; };
                  new MutationObserver((list) => { for (const m of list) for (const n of m.addedNodes) sync(n); }).observe(document, { subtree: true, childList: true });
                  HTMLImageElement.prototype.decode = function () { const bad = () => new DOMException('The image is not read.', 'EncodingError');
                    return this.complete ? (this.naturalWidth ? Promise.resolve() : Promise.reject(bad())) : new Promise((done, fail) => {
                      this.addEventListener('load', () => done(), { once: true }); this.addEventListener('error', () => fail(bad()), { once: true }); }); }; })()
                """, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        }
        // `far`: nothing is painted for the screen until the pages lie far below what the view shows (print.swift): a photo that was painted for the screen may be decoded in the way
        // that loses its JPEG.
        if gap.contains("far") {
            web.configuration.userContentController.addUserScript(WKUserScript(source: "document.documentElement.style.visibility = 'hidden';", injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        guard web.responds(to: off) else { return result.notes.append("occlusion stays on") }
        typealias Set = @convention(c) (AnyObject, Selector, Bool) -> Void
        unsafeBitCast(web.method(for: off), to: Set.self)(web, off, false)
    }
    remember("started")
    var live: NSView?
    if let engine {
        SpikeBook.hiddenPages = { TimedHost(engine.makeHiddenPages()) }
        SpikeBook.makeLive = { book, sites in
            live = engine.makeEditorView(frame: CGRect(origin: .zero, size: size), url: EditorPage.url, renderURL: BookPageServer.origin + "/", sites: sites, channel: book.channel, server: book.pages.editor)
            stage.addSubview(live!)
            IFUpdateSurface(live!, window.backingScaleFactor)
            IFSetSurfaceActive(live!, true)
        }
    }
    var appPage: WebEditorPage?
    if !isCEF, gap.contains("app") {
        let behind = WebStage()
        SpikeBook.hiddenPages = { TimedHost(WebHiddenPages(on: behind)) }
        SpikeBook.makeLive = { book, sites in
            let view = WebSheetView(frame: CGRect(origin: .zero, size: size), url: EditorPage.url, frames: BookPageServer.origin + "/", sites: sites, channel: book.channel, answer: book.pages.editor)
            stage.addSubview(view)
            view.fit(scale: window.backingScaleFactor)
            (live, appPage) = (view, view.page)
        }
    } else if !isCEF { SpikeBook.hiddenPages = { TimedHost(WebKitHiddenPages()) } }
    var from = Date()
    let book = try await SpikeBook.open(bookName, viewport: false, wall: true)
    result.times["book open, drawable"] = [ms(from)]
    for (step, at) in book.times { result.times["open: " + step] = [(at * 10).rounded() / 10] }
    fputs("\(ms(started)) open\n", stderr)
    let more = Array(CommandLine.arguments.dropFirst(3))
    if more.first == "print" { return try await printBook(book, to: URL(fileURLWithPath: more[1]), how: more.count > 2 ? more[2] : "pdf") }
    if let editor = book.editor { editor.web.frame = CGRect(origin: .zero, size: size); stage.addSubview(editor.web); live = editor.web }
    func inPage(_ script: String) async throws -> String? {
        if let engine { return try await engine.evaluate(live!, "(async () => { \(script) })()") }
        if let appPage { return try await appPage.evaluate("(async () => { \(script) })()") }
        return try await book.editor.web.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .page) as? String
    }
    let sheets = book.sheets
    // The live page: from nothing, then from sheet to sheet, twice.
    from = Date()
    _ = try await book.show(sheets[0])
    result.times["live, first sheet"] = [ms(from)]
    try await Task.sleep(for: .seconds(2))
    remember("one live sheet")
    for round in ["live, next sheet", "live, sheet seen before"] {
        var list: [Double] = []
        for sheet in sheets.dropFirst(round.hasSuffix("before") ? 0 : 1) {
            from = Date(); _ = try await book.show(sheet); list.append(ms(from))
            let mine = SchemeHandler.all.filter { $0.at >= from }
            if list.count < 5, !isCEF, appPage == nil { result.notes.append("SHOW \(sheet) \(list.last!) ms: " + mine.map { "\(Int($0.at.timeIntervalSince(from) * 1000))+\(Int($0.took)) \($0.bytes >> 10)kB \($0.url.suffix(50))" }.joined(separator: " ; ")) }
        }
        result.times[round] = list
    }
    try await Task.sleep(for: .seconds(2))
    remember("live, all sheets seen")
    if let answer = await book.pages.editor(EditorPage.url + "__imageflow/template", nil), case .data(let data) = answer.body { result.notes.append("TEMPLATE \(answer.status) \(data.count) " + String(decoding: data.prefix(300), as: UTF8.self)) }
    result.notes.append("EVENTS " + book.events.filter { !$0.hasPrefix("selection") }.prefix(12).joined(separator: " ¦ "))
    result.notes.append("TOLD " + Told.all.joined(separator: ";"))
    // How evenly a page draws: the sheet moved by a transform for two seconds.
    result.notes.append("window visible \(window.occlusionState.contains(.visible)), display asleep \(CGDisplayIsAsleep(CGMainDisplayID()) != 0)")
    result.frames = try await inPage("""
        const node = document.querySelector('iframe.canvas-live-frame'), times = []; const end = performance.now() + 2000; if (!await Promise.race([new Promise((r) => requestAnimationFrame(() => r(true))), new Promise((r) => setTimeout(() => r(false), 1500))])) return 'none';
        await new Promise((done) => { const step = (t) => { times.push(t); node.style.transform = 'scale(' + (1 + 0.05 * Math.sin(t / 100)) + ')'; t < end ? requestAnimationFrame(step) : done(); }; requestAnimationFrame(step); });
        node.style.transform = ''; const gaps = times.slice(1).map((t, i) => t - times[i]).sort((a, b) => a - b);
        return JSON.stringify({ frames: times.length, median: gaps[gaps.length >> 1], p95: gaps[Math.floor(gaps.length * .95)], worst: gaps.at(-1) });
        """)
    // The app's own preview renderer, over either engine's hidden pages.
    let previews = book.drawings.drawing!.previews
    let renderer = CEFPreviewRenderer(pages: book.pages.pages, source: book.pages, window: window)
    var pictured: [Double] = [], bytes = 0
    for sheet in sheets {
        from = Date()
        let preview = try await renderer.sheet(url: previews[sheet]!, pixelWidth: 2000, waitForPictures: true)
        pictured.append(ms(from)); bytes += preview.png.count
        result.notes.append("\(sheet): \(preview.times)")
        if let out = ProcessInfo.processInfo.environment["BENCH_PICTURES"] { try preview.png.write(to: URL(fileURLWithPath: out).appendingPathComponent("\(engineName)-\(sheet).png")) }
    }
    result.times["preview, first"] = [pictured[0]]
    result.times["preview, next"] = Array(pictured.dropFirst())
    result.notes.append("PNG bytes \(bytes)")
    remember("live and previews")
    let resting = Date()
    try await Task.sleep(for: .seconds(8))
    let late = SchemeHandler.all.filter { $0.at > resting }
    result.notes.append("REST \(late.count) requests, \(late.map(\.bytes).reduce(0, +) >> 10) kB: \(late.prefix(3).map(\.url))")
    remember("after 8 s of rest")
    let last = result.memory.suffix(2)
    result.times["CPU in 8 s of rest"] = [last.last!.cpuMs - last.first!.cpuMs]
    if !Views.pictures.isEmpty { result.times["snapshot"] = Views.pictures.map(\.snapshot); result.times["its PNG"] = Views.pictures.map(\.png) }
    // What a sheet's time is made of, in a page of its own.
    let host = book.pages.pages, url = previews[sheets.first { $0 == "arriving" } ?? sheets[1]]!
    let answer = book.pages.answer
    if let view = host.openView("probe", url: url, network: [], viewport: CGSize(width: 1000, height: 1000), scale: 2, load: { _, _ in throw CancellationError() }, answer: answer) {
        try await view.loaded(timeout: .seconds(20))
        let reply = await view.evaluate("""
            (async () => {
              while (window.imageflowRenderStatus?.state !== 'ready') await new Promise((r) => setTimeout(r, 20));
              const out = {}, median = (l) => +l.sort((a, b) => a - b)[l.length >> 1].toFixed(2), time = async (n, f) => { const l = []; for (let i = 0; i < n; i++) { const t = performance.now(); await f(i); l.push(performance.now() - t); } return median(l); };
              out.twoFrames = await time(20, () => new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r))));
              out.timer0 = await time(20, () => new Promise((r) => setTimeout(r)));
              const srcs = [...new Set([...document.querySelectorAll('image, img')].map((i) => i.href?.baseVal ?? i.src).filter((s) => s && !s.startsWith('data:')))];
              out.pictures = srcs.length;
              if (srcs.length) {
                out.fetch = await time(6, (i) => fetch(srcs[i % srcs.length] + (srcs[0].includes('?') ? '&' : '?') + 'again=' + i).then((r) => r.blob()).then((b) => { out.kB = Math.round(b.size / 1024); }));
                out.decode = await time(6, async (i) => { const b = await (await fetch(srcs[i % srcs.length])).blob(), u = URL.createObjectURL(b), m = new Image(); m.src = u; const t = performance.now(); await m.decode(); out.size = m.naturalWidth + 'x' + m.naturalHeight; (out.decodes ??= []).push(+(performance.now() - t).toFixed(1)); });
              }
              const node = document.querySelector('.if-view-sheet'); 
              out.layout = await time(20, (i) => { node.style.width = 900 + i + 'px'; node.style.fontSize = 10 + i % 2 + 'px'; return node.getBoundingClientRect().height; });
              out.text = await time(10, async () => { const d = document.createElement('div'); d.style.cssText = 'position:absolute;width:500px;hyphens:auto;column-count:2;height:400px'; d.lang = 'en'; d.innerHTML = '<p>' + 'The photographs from the mountains were remarkable and unusually detailed. '.repeat(60) + '</p>'; document.body.append(d); const r = document.createRange(), t = d.firstChild.firstChild; for (let i = 0; i < t.length; i += 7) { r.setStart(t, i); r.setEnd(t, i + 1); r.getClientRects(); } d.remove(); });
              out.script = await time(5, () => { let x = 0; const m = new Map(); for (let i = 0; i < 3e5; i++) { m.set('k' + i % 5000, i); x += m.get('k' + (i * 7) % 5000) ?? 0; } return x; });
              return JSON.stringify(out);
            })()
            """, timeout: .seconds(30))
        result.notes.append("PROBE " + (reply.value ?? reply.message ?? "?"))
        host.close("probe")
    }
    await renderer.close()
    book.end()
}
Task { @MainActor in
    do { try await measure() } catch { result.notes.append("FAILED \(error)") }
    let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
    print(String(decoding: try! encoder.encode(result), as: UTF8.self))
    fflush(stdout)
    engine?.stop()
    exit(0)
}
app.run()
