import CoreGraphics
import CoreText
import Foundation
import ImageIO

/// The cover of a book as the Finder shows it: the first photo of its cover or else of its sheets, cropped to a book with a spine, or a cover with its title where the book has no
/// photo file of its own.
///
/// It runs in a sandbox that may read the book and nothing else, with little memory (ThumbnailProvider.swift). So it reads the two files itself, as much of them as a book needs, and
/// not with the app's modules. What it cannot make sense of it leaves out: a thumbnail reports no errors. ImageFlowAppTests has this file too (ThumbnailRendererAppTests.swift).
struct BookThumbnailRenderer {
    /// In points, within what was asked for.
    let size: CGSize
    private let title: String
    private let photo: CGImage?
    private let turn: Turn

    /// nil if there is no book at `folder`. `scale`: the pixels of a point.
    init?(book folder: URL, fitting maximum: CGSize, minimum: CGSize = .zero, scale: CGFloat) {
        guard maximum.width >= 1, maximum.height >= 1, maximum.width.isFinite, maximum.height.isFinite, scale > 0, scale.isFinite,
              let files = BookFolder(folder), files.file("project.json") != nil else { return nil }
        // One that is there and cannot be read is still a book.
        let project = files.object("project.json") ?? [:]
        let named = (project["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        title = named.isEmpty ? folder.deletingPathExtension().lastPathComponent : named

        let found = Self.photo(of: project, in: files, pixels: max(maximum.width, maximum.height) * scale)
        (photo, turn) = (found?.image, found?.turn ?? Turn())
        // What the format of a book measures only its template knows, which is a program. A photo is near to the shape of the page it fills; without one it is a book upright.
        let shape = found.map { min(max($0.turn.size(of: $0.image).width / $0.turn.size(of: $0.image).height, 0.7), 1.5) } ?? 0.75
        let fitted = maximum.width / maximum.height > shape ? CGSize(width: maximum.height * shape, height: maximum.height) : CGSize(width: maximum.width, height: maximum.width / shape)
        size = CGSize(width: min(max(fitted.width.rounded(), minimum.width, 1), maximum.width), height: min(max(fitted.height.rounded(), minimum.height, 1), maximum.height))
    }

    // MARK: The photo

    /// How a box shows its photo (src/spread.ts): mirrored left to right first, then turned clockwise.
    private struct Turn {
        var degrees = 0, isMirrored = false
        var isSideways: Bool { degrees == 90 || degrees == 270 }
        func size(of image: CGImage) -> CGSize { isSideways ? CGSize(width: image.height, height: image.width) : CGSize(width: image.width, height: image.height) }
    }

    private static func photo(of project: [String: Any], in files: BookFolder, pixels: CGFloat) -> (image: CGImage, turn: Turn)? {
        let boxes = boxes(of: project), entries = boxes.isEmpty ? [:] : files.object("photos.json") ?? [:]
        var seen = Set<String>()
        for box in boxes {
            // Those of Lightroom Classic and Apple Photos have no path, and a linked file is outside the book.
            guard let id = box["photo"] as? String, seen.insert(id).inserted, let entry = entries[id] as? [String: Any], entry["linked"] as? Bool != true,
                  let path = entry["path"] as? String, let file = files.file(path), let image = image(file, pixels: pixels) else { continue }
            let degrees = box["rotation"] as? Int ?? 0
            return (image, Turn(degrees: [90, 180, 270].contains(degrees) ? degrees : 0, isMirrored: box["mirror"] as? Bool == true))
        }
        // The book may have photos that are on no sheet yet.
        for name in files.names(in: "photos").prefix(50) {
            if let file = files.file("photos/" + name), let image = image(file, pixels: pixels) { return (image, Turn()) }
        }
        return nil
    }

    /// The boxes with a photo, those of the cover first and then sheet by sheet. A sheet that is split shows the boxes of its pages, and keeps its own for when it is one again.
    private static func boxes(of project: [String: Any]) -> [[String: Any]] {
        func boxes(_ state: Any?) -> [[String: Any]] {
            // JSONSerialization does not keep the order of keys. ImageFlow's templates call the main photo of a layout `hero`.
            guard let boxes = (state as? [String: Any])?["boxes"] as? [String: Any] else { return [] }
            return boxes.sorted { ($0.key == "hero" ? 0 : 1, $0.key) < ($1.key == "hero" ? 0 : 1, $1.key) }.compactMap { $0.value as? [String: Any] }.filter { $0["photo"] is String }
        }
        return boxes(project["cover"]) + (project["spreads"] as? [Any] ?? []).flatMap { spread -> [[String: Any]] in
            guard let spread = spread as? [String: Any] else { return [] }
            let pages = spread["pages"] as? [String: Any]
            return spread["split"] as? Bool == true ? boxes(pages?["left"]) + boxes(pages?["right"]) : boxes(spread)
        }
    }

    /// The photo upright, no larger than it is drawn: a RAW file or a panorama as a whole would not fit into the memory of the extension.
    private static func image(_ file: URL, pixels: CGFloat) -> CGImage? {
        let isNotKept = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(file as CFURL, isNotKept), CGImageSourceGetCount(source) > 0 else { return nil }
        // A cover shows only the middle of a panorama, whose longer side then has to be longer for as many pixels. Twice is enough for 3:1.
        var share: CGFloat = 1
        if let about = CGImageSourceCopyPropertiesAtIndex(source, 0, isNotKept) as? [CFString: Any], let width = about[kCGImagePropertyPixelWidth] as? CGFloat,
           let height = about[kCGImagePropertyPixelHeight] as? CGFloat, width > 0, height > 0 { share = min(max(max(width, height) / min(width, height) / 1.5, 1), 2) }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: Int((pixels * share).rounded(.up)), kCGImageSourceShouldCache: false,
        ] as CFDictionary)
    }

    // MARK: Drawing

    /// Into a context of Core Graphics whose unit is a point, with the origin at the lower left.
    func draw(in context: CGContext) {
        let cover = CGRect(origin: .zero, size: size), side = min(size.width, size.height), corner = min(side * 0.02, 6)
        context.saveGState()
        defer { context.restoreGState() }
        context.interpolationQuality = .high
        context.addPath(CGPath(roundedRect: cover, cornerWidth: corner, cornerHeight: corner, transform: nil))
        context.clip()
        if let photo { draw(photo, over: cover, in: context) } else { drawTitle(on: cover, in: context) }
        drawSpine(of: cover, in: context)
    }

    private func draw(_ photo: CGImage, over cover: CGRect, in context: CGContext) {
        // Under a photo with transparency.
        context.setFillColor(Self.color(0xFFFFFF))
        context.fill(cover)
        let shown = turn.size(of: photo), scale = max(cover.width / shown.width, cover.height / shown.height)
        context.saveGState()
        context.translateBy(x: cover.midX, y: cover.midY)
        // Clockwise, as seen with the origin at the lower left. The last of these is applied to the photo first.
        context.rotate(by: -CGFloat(turn.degrees) * .pi / 180)
        if turn.isMirrored { context.scaleBy(x: -1, y: 1) }
        let drawn = CGSize(width: CGFloat(photo.width) * scale, height: CGFloat(photo.height) * scale)
        context.draw(photo, in: CGRect(x: -drawn.width / 2, y: -drawn.height / 2, width: drawn.width, height: drawn.height))
        context.restoreGState()
    }

    /// Dark linen with the title in a frame.
    private func drawTitle(on cover: CGRect, in context: CGContext) {
        fill(cover, from: 0x4A443E, to: 0x36312C, vertically: true, in: context)
        let side = min(cover.width, cover.height)
        // Smaller, it would be a smudge.
        guard side >= 40 else { return }
        let spine = cover.width * Self.spineShare
        let face = CGRect(x: cover.minX + spine, y: cover.minY, width: cover.width - spine, height: cover.height).insetBy(dx: side * 0.08, dy: side * 0.08)
        context.setStrokeColor(Self.color(0xE9DFCF, 0.35))
        context.setLineWidth(max(side * 0.004, 0.5))
        context.stroke(face)

        let area = face.insetBy(dx: side * 0.07, dy: side * 0.1)
        let text = title.count > 120 ? title.prefix(119) + "…" : title[...]
        for step in 0..<8 {
            let isLast = step == 7, setter = Self.setter(String(text), points: side * 0.13 * pow(0.86, CGFloat(step)))
            let needed = CTFramesetterSuggestFrameSizeWithConstraints(setter.setter, CFRange(), nil, CGSize(width: area.width, height: .greatestFiniteMagnitude), nil)
            // Not smaller only because a word is wider than the cover: Core Text then breaks it, unless a smaller size keeps it whole.
            guard isLast || needed.height <= area.height && setter.longestWord <= area.width else { continue }
            let height = min(needed.height.rounded(.up) + 1, area.height), top = min(area.midY + height / 2 + area.height * 0.08, area.maxY)
            let frame = CTFramesetterCreateFrame(setter.setter, CFRange(), CGPath(rect: CGRect(x: area.minX, y: top - height, width: area.width, height: height), transform: nil), nil)
            context.textMatrix = .identity
            CTFrameDraw(frame, context)
            return
        }
    }
    private static func setter(_ text: String, points: CGFloat) -> (setter: CTFramesetter, longestWord: CGFloat) {
        var centre = CTTextAlignment.center
        let paragraph = withUnsafePointer(to: &centre) { value in
            let settings = [CTParagraphStyleSetting(spec: .alignment, valueSize: MemoryLayout<CTTextAlignment>.size, value: value)]
            return CTParagraphStyleCreate(settings, settings.count)
        }
        // Of every macOS; Core Text finds another font for what it lacks.
        let attributes = [kCTFontAttributeName: CTFontCreateWithName("Georgia" as CFString, points, nil), kCTForegroundColorAttributeName: color(0xF3EBDD), kCTParagraphStyleAttributeName: paragraph] as CFDictionary
        func line(_ text: String) -> CFAttributedString { CFAttributedStringCreate(nil, text as CFString, attributes) }
        let words = text.split(whereSeparator: \.isWhitespace).map { CGFloat(CTLineGetTypographicBounds(CTLineCreateWithAttributedString(line(String($0))), nil, nil, nil)) }
        return (CTFramesetterCreateWithAttributedString(line(text)), words.max() ?? 0)
    }

    private static let spineShare: CGFloat = 0.045
    /// The spine at the left: the board bends there, and light falls on the edge beside the fold.
    private func drawSpine(of cover: CGRect, in context: CGContext) {
        let width = max(cover.width * Self.spineShare, 1.5), line = max(width * 0.16, 0.5)
        fill(CGRect(x: cover.minX, y: cover.minY, width: width, height: cover.height), from: 0x000000, to: 0x000000, alpha: (0.28, 0.06), in: context)
        context.setFillColor(Self.color(0x000000, 0.3))
        context.fill(CGRect(x: cover.minX + width - line, y: cover.minY, width: line, height: cover.height))
        context.setFillColor(Self.color(0xFFFFFF, 0.25))
        context.fill(CGRect(x: cover.minX + width, y: cover.minY, width: line, height: cover.height))
    }
    /// From left to right, or from the top down.
    private func fill(_ area: CGRect, from start: UInt32, to end: UInt32, alpha: (CGFloat, CGFloat) = (1, 1), vertically: Bool = false, in context: CGContext) {
        guard let gradient = CGGradient(colorsSpace: Self.colors, colors: [Self.color(start, alpha.0), Self.color(end, alpha.1)] as CFArray, locations: nil) else { return }
        context.saveGState()
        context.clip(to: area)
        context.drawLinearGradient(gradient, start: CGPoint(x: area.minX, y: area.maxY), end: vertically ? CGPoint(x: area.minX, y: area.minY) : CGPoint(x: area.maxX, y: area.maxY), options: [])
        context.restoreGState()
    }
    private static let colors = CGColorSpace(name: CGColorSpace.sRGB)!
    private static func color(_ rgb: UInt32, _ alpha: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: CGFloat(rgb >> 16 & 0xFF) / 255, green: CGFloat(rgb >> 8 & 0xFF) / 255, blue: CGFloat(rgb & 0xFF) / 255, alpha: alpha)
    }

    /// The thumbnail by itself, as the system makes it of `draw`.
    func image(scale: CGFloat) -> CGImage? {
        guard let context = CGContext(data: nil, width: Int((size.width * scale).rounded(.up)), height: Int((size.height * scale).rounded(.up)), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: Self.colors, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.scaleBy(x: scale, y: scale)
        draw(in: context)
        return context.makeImage()
    }
}

/// The files of a book, and none that is outside of it: not by `..`, not by an absolute path, and not by a link that leads out. The sandbox would refuse one too, but not where the
/// tests run.
private struct BookFolder {
    private let root: String
    /// A book of a thousand sheets has a tenth of it. JSONSerialization needs several times as much.
    private static let largest = 8 << 20

    init?(_ folder: URL) {
        guard folder.isFileURL, let real = Self.real(folder.path), Self.kind(real) == S_IFDIR else { return nil }
        root = real
    }

    /// The file at a path in the book; nil for one that is not there, is outside or is no file.
    func file(_ path: String) -> URL? {
        guard let real = inside(path), Self.kind(real) == S_IFREG else { return nil }
        return URL(fileURLWithPath: real, isDirectory: false)
    }
    /// The names in a folder of the book, in order, without the hidden ones.
    func names(in path: String) -> [String] {
        guard let real = inside(path), Self.kind(real) == S_IFDIR else { return [] }
        return ((try? FileManager.default.contentsOfDirectory(atPath: real)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
    }
    /// The object that a JSON file holds; nil for one that is too large, or something else.
    func object(_ path: String) -> [String: Any]? {
        guard let file = file(path), let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: Self.largest + 1), data.count <= Self.largest else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private func inside(_ path: String) -> String? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !path.utf8.contains(0), parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }), let real = Self.real(root + "/" + path), real.hasPrefix(root + "/") else { return nil }
        return real
    }
    /// Without links.
    private static func real(_ path: String) -> String? {
        guard let real = realpath(path, nil) else { return nil }
        defer { free(real) }
        return String(cString: real)
    }
    private static func kind(_ path: String) -> mode_t? {
        var about = stat()
        return lstat(path, &about) == 0 ? about.st_mode & S_IFMT : nil
    }
}
