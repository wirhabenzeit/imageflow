// bench cef|webkit BOOK print FOLDER [pdf|parallel|undecoded|operation|cover|plain|early] : the app's own print of a book (SwiftPages.printed, PrintedBook), over either engine.
// With WebKit, GAP=sync,far,merge,small in the environment tries what makes it faster (spikes/webkit-print): `sync` and `far` keep a photo's JPEG, `merge` joins the pages by
// their objects (join.swift), and `small` gives the page small photos that `merge` puts back.
import AppKit
import ImageIO
import ImageFlowBookPages
import ImageFlowOpenBook
import ImageFlowPageChannel
import PDFKit
import WebKit

struct PrintProblem: LocalizedError { let errorDescription: String?; init(_ text: String) { errorDescription = text } }

@MainActor
enum WebKitPrint {
    /// `pdf`: `createPDF` for each page, which iPadOS has as well. `operation`: the Mac's print operation, which paginates by `@page` as Chromium does.
    static var how = "pdf"
    static var times: [String: Double] = [:]

    static func run(_ web: WKWebView, _ request: PrintHiddenPageRequest) async throws {
        if how == "operation" { try await operation(web, request) } else { try await pages(web, request) }
    }

    private static func pages(_ web: WKWebView, _ request: PrintHiddenPageRequest) async throws {
        // Each page at whole pixels: `createPDF` rounds the rectangle. `pdf` decodes every photo first, one after another, `parallel` all at once, and `undecoded` none.
        let decode = ["undecoded": "", "parallel": "parallel"][how] ?? "one by one", prepared = Date()
        let found = try await web.callAsyncJavaScript("""
            const pages = [...document.body.children].filter((n) => !n.hidden && !['SCRIPT', 'STYLE'].includes(n.tagName) && n.getBoundingClientRect().height > 0);
            const sizes = pages.map((n) => { const r = n.getBoundingClientRect(); return [r.width, r.height]; });
            const step = Math.ceil(Math.max(...sizes.map((s) => s[1]))) + 20;
            document.body.style.cssText += ';position:relative;margin:0;height:' + step * pages.length + 'px';
            // `far`: so far below what the view shows that WebKit paints none of it for the screen, and so decodes no photo before the PDF is made.
            document.body.style.height = far + step * pages.length + 'px';
            pages.forEach((n, i) => { n.style.cssText += `;position:absolute;left:0;top:${far + i * step}px;margin:0`; });
            if (far) document.documentElement.style.visibility = '';
            const shown = [...document.querySelectorAll('img')];
            window.photoFacts = `${shown.length} img, ${shown.filter((i) => i.decoding === 'sync').length} sync, ${document.querySelectorAll('image').length} svg image, ` +
              [...document.querySelectorAll('body *')].filter((n) => /url\\(/.test(getComputedStyle(n).backgroundImage)).length + ' with a background picture';
            if (decode) {
              const sources = new Set([...document.querySelectorAll('img, image')].map((n) => n.currentSrc || n.src || n.href?.baseVal).filter(Boolean));
              const read = (src) => { const i = new Image(); i.src = src; (window.kept ??= []).push(i); return i.decode(); };
              if (decode === 'parallel') await Promise.all([...sources].map(read)); else for (const src of sources) await read(src);
              await Promise.all([...document.querySelectorAll('img')].map((i) => i.decode()));
            }
            // `createPDF` paints a gradient that has transparency as solid black (spikes/webkit-print). Under a filter that changes nothing to see it is a picture with a mask.
            const painted = [];
            if (mend) for (const node of document.querySelectorAll('body *')) {
              const style = getComputedStyle(node), image = style.backgroundImage + style.maskImage;
              const clear = /gradient\\(/.test(image) && /(rgba\\([^)]*, 0?\\.\\d+\\)|rgba\\([^)]*, 0\\)|transparent|\\/ )/.test(image);
              if (!clear || style.filter !== 'none') continue;
              painted.push(node.className + (node.childElementCount || node.textContent.trim() ? ' WITH CONTENT' : ''));
              node.style.filter = 'brightness(.9999)';
            }
            window.mended = painted;
            await new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r)));
            return sizes.map(([w, h], i) => [scrollX, far + i * step + scrollY, w, h]);
            """, arguments: ["decode": decode, "mend": how != "plain", "far": gap.contains("far") ? 60000 : 0], in: nil, contentWorld: .page) as? [[Double]] ?? []
        if let facts = try? await web.evaluateJavaScript("window.photoFacts") as? String { result.notes.append("NOTE page: " + facts) }
        result.times["print: photos decoded"] = [ms(prepared)]
        if let mended = try? await web.evaluateJavaScript("[...new Set(window.mended)].join(' | ') + ' : ' + window.mended.length") as? String { result.notes.append("MENDED " + mended) }
        guard !found.isEmpty else { throw PrintProblem("The page has no pages.") }
        var paper = CGRect(x: 0, y: 0, width: request.paperWidthInches * 72, height: request.paperHeightInches * 72)
        // `merge`: the pages' objects are copied into one file (join.swift). Otherwise each page is drawn again.
        let join = gap.contains("merge") ? try PDFJoin(to: URL(fileURLWithPath: request.path), paper: paper.size) : nil
        let context = join == nil ? CGContext(URL(fileURLWithPath: request.path) as CFURL, mediaBox: &paper, nil) : nil
        guard join != nil || context != nil else { throw PrintProblem("No PDF.") }
        for box in found {
            let asked = WKPDFConfiguration()
            asked.rect = CGRect(x: box[0], y: box[1], width: box[2].rounded(.up), height: box[3].rounded(.up))
            let began = Date(), data = try await web.pdf(configuration: asked)
            result.times["createPDF", default: []].append(ms(began))
            // The pages become one file, at the paper's size, by being drawn again.
            let drawing = Date()
            defer { result.times["print: page drawn again", default: []].append(ms(drawing)) }
            if let raw = ProcessInfo.processInfo.environment["RAW"], box == found[0] { try data.write(to: URL(fileURLWithPath: raw)) }
            if let join {
                join.originals = Standins.all
                try join.add(data, width: box[2])
                continue
            }
            guard let context, let page = CGDataProvider(data: data as CFData).flatMap({ CGPDFDocument($0) })?.page(at: 1) else { throw PrintProblem("A page gave no PDF.") }
            let own = page.getBoxRect(.mediaBox)
            context.beginPDFPage(nil)
            let scale = paper.width / box[2]
            // By its upper left corner.
            context.scaleBy(x: scale, y: scale)
            context.translateBy(x: -own.minX, y: paper.height / scale - own.maxY)
            context.drawPDFPage(page)
            context.endPDFPage()
        }
        if let join {
            let closing = Date()
            try join.end()
            result.times["print: file closed"] = [ms(closing)]
            result.notes.append("NOTE joined: \(join.photos) photos as JPEG, \(join.swapped) of them put back as originals, \(join.lossless) large pictures without JPEG, \(Standins.all.count) stand-ins made, \(join.shared) objects shared between pages")
        } else { context?.closePDF() }
    }

    private final class Ended: NSObject {
        var ended: CheckedContinuation<Bool, Never>?
        @objc func operation(_ operation: NSPrintOperation, didRun success: Bool, context: UnsafeMutableRawPointer?) { ended?.resume(returning: success) }
    }
    private static func operation(_ web: WKWebView, _ request: PrintHiddenPageRequest) async throws {
        let info = NSPrintInfo(dictionary: [.jobSavingURL: URL(fileURLWithPath: request.path)])
        info.jobDisposition = .save
        info.paperSize = CGSize(width: request.paperWidthInches * 72, height: request.paperHeightInches * 72)
        (info.leftMargin, info.rightMargin, info.topMargin, info.bottomMargin) = (0, 0, 0, 0)
        (info.isHorizontallyCentered, info.isVerticallyCentered, info.scalingFactor) = (false, false, 1)
        (info.horizontalPagination, info.verticalPagination) = (.clip, .automatic)
        web.configuration.preferences.shouldPrintBackgrounds = true
        let operation = web.printOperation(with: info), ended = Ended()
        (operation.showsPrintPanel, operation.showsProgressPanel) = (false, false)
        operation.view?.frame = CGRect(origin: .zero, size: info.paperSize)
        let made = await withCheckedContinuation { done in
            ended.ended = done
            operation.runModal(for: web.window!, delegate: ended, didRun: #selector(Ended.operation(_:didRun:context:)), contextInfo: nil)
        }
        guard made else { throw PrintProblem("The print operation failed.") }
    }
}

@MainActor
func printBook(_ book: SpikeBook, to folder: URL, how: String) async throws {
    WebKitPrint.how = how
    WebKitHiddenPages.print = WebKitPrint.run
    if gap.contains("small") { SchemeHandler.instead = Standins.small }
    let cover = how == "cover", name = bookName + "-" + engineName + (how == "pdf" ? "" : "-" + how) + (gap.isEmpty ? "" : "-" + gap.sorted().joined(separator: "-"))
    // As in the app, where a book is on the screen before anybody exports it.
    if how != "early" { try await Task.sleep(for: .seconds(6)) }
    let copy = try await book.pages.forPrint { _, _ in }
    defer { copy.end() }
    result.notes.append("ORIGINALS \(copy.originals)")
    let begun = Date()
    TimedHost.begun = begun
    let made = try await book.pages.printed(copy, cover: cover)
    result.times["printed"] = [ms(begun)]
    if let ended = TimedHost.ended { result.times["finished after the print"] = [ms(ended)] }
    for (from, to) in [(copy.folder.appendingPathComponent("printed.pdf"), name + "-raw.pdf"), (made.pdf, name + ".pdf")] {
        let place = folder.appendingPathComponent(to)
        try? FileManager.default.removeItem(at: place)
        try FileManager.default.copyItem(at: from, to: place)
    }
    result.notes.append("ERRORS " + made.found.errors.map(\.message).joined(separator: " | "))
    result.notes.append("WARNINGS \(made.found.warnings.count)")
    let all = Processes.all()
    result.memory.append(Moment(at: "printed", totalMB: all.map(\.footprintMB).reduce(0, +).rounded(), cpuMs: all.map(\.cpuMs).reduce(0, +), processes: []))
}

/// What the time of `printed` is made of, over either engine: until the book is laid out and its print is asked for, the print itself, and what `PrintedBook.finish` does after it.
@MainActor
final class TimedHost: HiddenPageHost {
    static var begun: Date?, ended: Date?
    let to: any HiddenPageHost
    init(_ to: any HiddenPageHost) { self.to = to }
    var printFolder: String? { get { to.printFolder } set { to.printFolder = newValue } }
    var sites: ReachableSites? { get { to.sites } set { to.sites = newValue } }
    func open(_ request: OpenHiddenPageRequest, load: @escaping HiddenPageLoad) async -> HiddenPageReply { await to.open(request, load: load) }
    func evaluate(_ request: EvaluateHiddenPageRequest) async -> HiddenPageReply {
        await to.evaluate(request)
    }
    func print(_ request: PrintHiddenPageRequest) async -> HiddenPageReply {
        if let begun = Self.begun { result.times["laid out"] = [ms(begun)] }
        let from = Date(), reply = await to.print(request)
        result.times["print"] = [ms(from)]
        Self.ended = Date()
        return reply
    }
    func close(_ page: String) { to.close(page) }
    func openView(_ page: String, url: String, network: [String], viewport: CGSize, scale: Double, load: @escaping HiddenPageLoad, answer: HiddenPageAnswer?) -> HiddenView? { to.openView(page, url: url, network: network, viewport: viewport, scale: scale, load: load, answer: answer) }
    func closeAll() { to.closeAll() }
    func record() async -> [String: Any] { await to.record() }
}

/// `small`: a large photo is given to the page a quarter or so as large, which WebKit and CoreGraphics decode far sooner. With `merge` the file gets the photo itself in its place,
/// found by the bytes of the small one.
enum Standins {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var made: [Data: (data: Data, width: Int, height: Int)] = [:], byURL: [String: Data] = [:]
    static var all: [Data: (data: Data, width: Int, height: Int)] { lock.withLock { made } }
    static func small(_ url: String, _ type: String?, _ data: Data) -> Data {
        guard type?.hasPrefix("image/jpeg") == true, data.count > 300_000 else { return data }
        if let known = lock.withLock({ byURL[url] }) { return known }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), let facts = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = facts[kCGImagePropertyPixelWidth] as? Int, let height = facts[kCGImagePropertyPixelHeight] as? Int,
              // The same shape to the pixel, and no smaller than 1500 pixels: a photo that is drawn larger than it is and cut is stored without its JPEG.
              let part = [8, 6, 5, 4, 3, 2].first(where: { width % $0 == 0 && height % $0 == 0 && max(width, height) / $0 >= 1500 }),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: max(width, height) / part,
                                                                         kCGImageSourceCreateThumbnailWithTransform: false] as CFDictionary),
              image.width == width / part, image.height == height / part else { return data }
        let out = NSMutableData()
        guard let file = CGImageDestinationCreateWithData(out, "public.jpeg" as CFString, 1, nil) else { return data }
        var kept: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.8]
        if let turned = facts[kCGImagePropertyOrientation] { kept[kCGImagePropertyOrientation] = turned }
        CGImageDestinationAddImage(file, image, kept as CFDictionary)
        guard CGImageDestinationFinalize(file) else { return data }
        let small = out as Data
        lock.withLock { made[small] = (data, width, height); byURL[url] = small }
        return small
    }
}
