import AppKit
import CryptoKit
import ImageIO
import UniformTypeIdentifiers

/// The pages of a book as a PDF for Quick Look, from the previews that the app kept as it drew them last (`PreviewCache`). Only a template can draw a page, which is a program and needs Chromium: nothing is drawn here.
/// A sheet without a preview has a page that says so. Without any, as on a Mac on which the book was never open, there is one page with the cover, as the Finder's icon has it, and what the book says of itself.
///
/// Like the thumbnails it has nothing of the app's modules. What names the previews of a book is the same here as in `PreviewCache`, to which PreviewExtensionAppTests holds it.
struct BookPages {
    /// More would take longer than anyone waits for a glance: some 50 are made in a second.
    static let most = 120
    /// The longer side of a page, in pixels. The preview of the app is half as large again.
    private static let pixels = 1600
    private static let width: CGFloat = 1000

    let title: String
    /// Of the first page, in points.
    let size: CGSize
    /// The preview of each sheet, the cover first; nil for one that is not there.
    let sheets: [URL?]
    private let book: URL, facts: String

    /// nil if there is no book. `previews`: the folder in which the app keeps those of all books.
    init?(book: URL, previews: URL?) {
        guard let files = BookFolder(book), files.file("project.json") != nil else { return nil }
        // One that is there and cannot be read is still a book.
        let project = files.object("project.json") ?? [:], named = project["title"] as? String ?? ""
        self.book = book
        title = named.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? book.deletingPathExtension().lastPathComponent : named
        let spreads = (project["spreads"] as? [Any] ?? []).compactMap { ($0 as? [String: Any])?["id"] as? String }, photos = files.object("photos.json")?.count ?? 0
        func counted(_ count: Int, _ what: String) -> String? { count > 0 ? "\(count) \(what)\(count == 1 ? "" : "s")" : nil }
        facts = [counted(spreads.count, "spread"), counted(photos, "photo")].compactMap(\.self).joined(separator: " · ")

        let kept = Self.kept(of: project, at: book, in: previews)
        // A cover is a sheet of its own where the format has one, which only the template knows: without a picture it is left out.
        let found = (kept[".cover"].map { [$0] } ?? []) + spreads.map { kept[$0] }
        sheets = found.contains { $0 != nil } ? found : []
        size = sheets.lazy.compactMap(\.self).first.flatMap(Self.size) ?? CGSize(width: Self.width, height: Self.width * 0.66)
    }

    // MARK: The previews of the app

    /// The newest preview of each sheet, by its ID. Of a book that was changed since, a sheet is as it was drawn last.
    private static func kept(of project: [String: Any], at folder: URL, in previews: URL?) -> [String: URL] {
        let template = project["template"] as? [String: Any]
        let names = ["title": project["title"] as? String ?? "", "templateId": template?["id"] as? String ?? "", "templateVersion": template?["version"] as? String ?? "",
                     "folder": folder.resolvingSymlinksInPath().path, "bookId": project["bookId"] as? String ?? ""]
        guard let previews, let key = try? JSONSerialization.data(withJSONObject: names, options: [.sortedKeys]) else { return [:] }
        let place = previews.appendingPathComponent(hash(key), isDirectory: true)
        let files = (try? FileManager.default.contentsOfDirectory(at: place, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        var newest: [Substring: (date: Date, file: URL)] = [:]
        for file in files where file.pathExtension == "png" && file.lastPathComponent.hasPrefix("sheet-") {
            let sheet = file.lastPathComponent.dropFirst("sheet-".count).prefix(16), date = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if newest[sheet].map({ $0.date < date }) ?? true { newest[sheet] = (date, file) }
        }
        let ids = [".cover"] + (project["spreads"] as? [Any] ?? []).compactMap { ($0 as? [String: Any])?["id"] as? String }
        return ids.reduce(into: [:]) { found, id in found[id] = newest[hash(Data(id.utf8)).prefix(16)]?.file }
    }
    private static func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    private static func size(of preview: URL) -> CGSize? {
        guard let source = CGImageSourceCreateWithURL(preview as CFURL, nil), let about = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let wide = about[kCGImagePropertyPixelWidth] as? CGFloat, let high = about[kCGImagePropertyPixelHeight] as? CGFloat, wide > 0, high > 0 else { return nil }
        return CGSize(width: width, height: (width * high / wide).rounded())
    }
    /// As a JPEG, which a PDF takes as it is: a PNG of each page would be ten times as large.
    private static func picture(of preview: URL) -> CGImage? {
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: pixels, kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(preview as CFURL, nil), let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil }
        let data = NSMutableData()
        guard let target = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return image }
        CGImageDestinationAddImage(target, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(target), let provider = CGDataProvider(data: data) else { return image }
        return CGImage(jpegDataProviderSource: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) ?? image
    }

    // MARK: The PDF

    func pdf() -> Data {
        let data = NSMutableData()
        var first = CGRect(origin: .zero, size: size)
        guard let consumer = CGDataConsumer(data: data), let context = CGContext(consumer: consumer, mediaBox: &first, [kCGPDFContextTitle: title] as CFDictionary) else { return Data() }
        func page(_ size: CGSize, _ draw: (CGRect) -> Void) {
            var box = CGRect(origin: .zero, size: size)
            context.beginPage(mediaBox: &box)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            draw(box)
            NSGraphicsContext.restoreGraphicsState()
            context.endPage()
        }
        let shown = sheets.prefix(Self.most)
        // A few at a time: the pictures of all would not fit into the memory of an extension as they are decoded.
        for start in stride(from: 0, to: shown.count, by: 4) { autoreleasepool {
            let some = Array(shown[start..<min(start + 4, shown.count)]), pictures = Pictures(some.count)
            DispatchQueue.concurrentPerform(iterations: some.count) { index in autoreleasepool { if let file = some[index], let picture = Self.picture(of: file) { pictures.set(picture, at: index) } } }
            for index in some.indices {
                let picture = pictures[index]
                page(picture.map { CGSize(width: Self.width, height: (Self.width * CGFloat($0.height) / CGFloat($0.width)).rounded()) } ?? size) { box in
                    if let picture { context.draw(picture, in: box) } else { Self.write([("This spread has not been drawn on this Mac yet.", 24, .secondaryLabelColor)], in: box) }
                }
            }
        } }
        if sheets.count > shown.count { page(size) { Self.write([("\(sheets.count - shown.count) more spreads", 34, .labelColor), ("Open the book in ImageFlow to see them all.", 22, .secondaryLabelColor)], in: $0) } }
        if sheets.isEmpty { page(size, drawCover) }
        context.closePDF()
        return data as Data
    }

    /// For a book whose pages are not here: what it is, and how to see more.
    private func drawCover(in page: CGRect) {
        let margin = page.height * 0.12, area = CGSize(width: page.width * 0.4, height: page.height - 2 * margin), words = page.width * 0.52
        if let cover = BookThumbnailRenderer(book: book, fitting: area, scale: 2), let image = cover.image(scale: 2), let context = NSGraphicsContext.current?.cgContext {
            context.draw(image, in: CGRect(x: margin + (area.width - cover.size.width) / 2, y: page.midY - cover.size.height / 2, width: cover.size.width, height: cover.size.height))
        }
        Self.write([(title.count > 120 ? title.prefix(119) + "…" : title, 34, .labelColor), (facts, 22, .secondaryLabelColor), ("Open the book in ImageFlow once to see its pages here.", 22, .secondaryLabelColor)].filter { !$0.0.isEmpty },
                   in: CGRect(x: page.maxX - words, y: page.minY, width: words - margin * 0.6, height: page.height), alignment: .left)
    }
    /// Lines below each other, in the middle of an area. A PDF is as light in Dark Mode.
    private static func write(_ lines: [(String, CGFloat, NSColor)], in area: CGRect, alignment: NSTextAlignment = .center) {
        let style = NSMutableParagraphStyle(), text = NSMutableAttributedString()
        (style.alignment, style.paragraphSpacing) = (alignment, 14)
        for (index, (line, points, color)) in lines.enumerated() {
            text.append(NSAttributedString(string: (index == 0 ? "" : "\n") + line, attributes: [.font: NSFont.systemFont(ofSize: points, weight: index == 0 && lines.count > 1 ? .semibold : .regular), .foregroundColor: color, .paragraphStyle: style]))
        }
        let inner = area.insetBy(dx: area.width * 0.04, dy: area.height * 0.04), needed = min(text.boundingRect(with: CGSize(width: inner.width, height: .greatestFiniteMagnitude), options: .usesLineFragmentOrigin).height.rounded(.up), inner.height)
        NSAppearance(named: .aqua)?.performAsCurrentDrawingAppearance {
            text.draw(with: CGRect(x: inner.minX, y: inner.midY - needed / 2, width: inner.width, height: needed), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }
    }

    /// Of a few sheets, made at the same time.
    private final class Pictures: @unchecked Sendable {
        private var all: [CGImage?]
        private let lock = NSLock()
        init(_ count: Int) { all = Array(repeating: nil, count: count) }
        func set(_ picture: CGImage, at index: Int) { lock.withLock { all[index] = picture } }
        subscript(index: Int) -> CGImage? { lock.withLock { all[index] } }
    }
}
