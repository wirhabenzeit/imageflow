// What `createPDF` makes of a page here: out/effects PAGE.html, then out/PAGE.pdf (as it is), out/PAGE-again.pdf (drawn into another PDF) and out/PAGE-screen.png (as shown).
import AppKit
import WebKit
let name = CommandLine.arguments[1]
let app = NSApplication.shared; app.setActivationPolicy(.prohibited)
let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 640), styleMask: [], backing: .buffered, defer: false)
let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 640)); window.contentView!.addSubview(web)
Task { @MainActor in
    let here = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
    web.loadHTMLString(try! String(contentsOf: here.appendingPathComponent("../\(name).html"), encoding: .utf8), baseURL: nil)
    try! await Task.sleep(for: .seconds(1.5))
    let asked = WKPDFConfiguration(); asked.rect = CGRect(x: 0, y: 0, width: 800, height: 640)
    let data = try! await web.pdf(configuration: asked)
    try! data.write(to: here.appendingPathComponent(name + ".pdf"))
    var box = CGRect(x: 0, y: 0, width: 600, height: 480)
    let c = CGContext(here.appendingPathComponent(name + "-again.pdf") as CFURL, mediaBox: &box, nil)!
    c.beginPDFPage(nil); c.scaleBy(x: 0.75, y: 0.75); c.drawPDFPage(CGPDFDocument(CGDataProvider(data: data as CFData)!)!.page(at: 1)!); c.endPDFPage(); c.closePDF()
    let image = try! await web.takeSnapshot(configuration: nil)
    try! NSBitmapImageRep(cgImage: image.cgImage(forProposedRect: nil, context: nil, hints: nil)!).representation(using: .png, properties: [:])!.write(to: here.appendingPathComponent(name + "-screen.png"))
    exit(0)
}
app.run()
