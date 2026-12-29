// bench cef|webkit BOOK print FOLDER [pdf|operation|cover|plain|early] : the app's own print of a book (SwiftPages.printed, PrintedBook), over either engine.
import AppKit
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
        // Each page at whole pixels: `createPDF` rounds the rectangle. And every photo decoded: one that is not is printed as far as it is, black below, and nothing says so.
        let found = try await web.callAsyncJavaScript("""
            const pages = [...document.body.children].filter((n) => !n.hidden && !['SCRIPT', 'STYLE'].includes(n.tagName) && n.getBoundingClientRect().height > 0);
            const sizes = pages.map((n) => { const r = n.getBoundingClientRect(); return [r.width, r.height]; });
            const step = Math.ceil(Math.max(...sizes.map((s) => s[1]))) + 20;
            document.body.style.cssText += ';position:relative;margin:0;height:' + step * pages.length + 'px';
            pages.forEach((n, i) => { n.style.cssText += `;position:absolute;left:0;top:${i * step}px;margin:0`; });
            if (decode) {
              const sources = new Set([...document.querySelectorAll('img, image')].map((n) => n.currentSrc || n.src || n.href?.baseVal).filter(Boolean));
              for (const src of sources) { const i = new Image(); i.src = src; (window.kept ??= []).push(i); await i.decode(); }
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
            return sizes.map(([w, h], i) => [scrollX, i * step + scrollY, w, h]);
            """, arguments: ["decode": how != "undecoded", "mend": how != "plain"], in: nil, contentWorld: .page) as? [[Double]] ?? []
        if let mended = try? await web.evaluateJavaScript("[...new Set(window.mended)].join(' | ') + ' : ' + window.mended.length") as? String { result.notes.append("MENDED " + mended) }
        guard !found.isEmpty else { throw PrintProblem("The page has no pages.") }
        var paper = CGRect(x: 0, y: 0, width: request.paperWidthInches * 72, height: request.paperHeightInches * 72)
        guard let context = CGContext(URL(fileURLWithPath: request.path) as CFURL, mediaBox: &paper, nil) else { throw PrintProblem("No PDF.") }
        for box in found {
            let asked = WKPDFConfiguration()
            asked.rect = CGRect(x: box[0], y: box[1], width: box[2].rounded(.up), height: box[3].rounded(.up))
            let began = Date(), data = try await web.pdf(configuration: asked)
            result.times["createPDF", default: []].append(ms(began))
            if let raw = ProcessInfo.processInfo.environment["RAW"], box == found[0] { try data.write(to: URL(fileURLWithPath: raw)) }
            guard let page = CGDataProvider(data: data as CFData).flatMap({ CGPDFDocument($0) })?.page(at: 1) else { throw PrintProblem("A page gave no PDF.") }
            let own = page.getBoxRect(.mediaBox)
            context.beginPDFPage(nil)
            let scale = paper.width / box[2]
            // By its upper left corner.
            context.scaleBy(x: scale, y: scale)
            context.translateBy(x: -own.minX, y: paper.height / scale - own.maxY)
            context.drawPDFPage(page)
            context.endPDFPage()
        }
        context.closePDF()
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
    let cover = how == "cover", name = bookName + "-" + engineName + (how == "pdf" ? "" : "-" + how)
    // As in the app, where a book is on the screen before anybody exports it.
    if how != "early" { try await Task.sleep(for: .seconds(6)) }
    let copy = try await book.pages.forPrint { _, _ in }
    defer { copy.end() }
    result.notes.append("ORIGINALS \(copy.originals)")
    let begun = Date(), made = try await book.pages.printed(copy, cover: cover)
    result.times["printed"] = [ms(begun)]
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
