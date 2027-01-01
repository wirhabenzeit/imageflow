import CoreGraphics
import CoreText
import Foundation
import ImageFlowAgents
import ImageFlowBookCheck
import ImageFlowBookCore
import ImageIO
import UniformTypeIdentifiers

/// A contact sheet of photos, uncropped, with their IDs and capture times. It is drawn from the photos' files or previews, not from a page of the book.
/// A photo without either is an empty cell that says why.
struct PhotoSheet {
    struct Photo {
        let id: String, captured: String?
        /// In pixels, as far as it is known.
        let size: CGSize?
        let file: URL?, thumbnail: URL?, problem: String?
    }
    private let photos: [Photo], format: AgentImageFormat, layout: Layout

    init(_ photos: [Photo], _ asked: InspectBookArguments.Sheet) {
        (self.photos, format) = (photos, asked.format)
        layout = Layout(photos.map(\.size), maxEdge: asked.maxEdge, columns: asked.columns)
    }

    /// `photoSheetLayout` of src/authoring-artwork.ts, in pixels from the upper left corner.
    struct Layout {
        struct Cell { let photo: CGRect, label: CGRect }
        static let textSize = 11.0, line = 14.0
        let columns: Int, width: Int, height: Int, cells: [Cell]

        init(_ sizes: [CGSize?], maxEdge: Int, columns requested: Int) {
            let gap = 8.0, labelHeight = Self.line * 2, edge = Double(maxEdge)
            // More columns than asked for when the rows would not fit otherwise.
            let rowsThatFit = max(1, Int((edge - gap) / (labelHeight + gap + 40)))
            let columns = min(max(requested, (sizes.count + rowsThatFit - 1) / rowsThatFit), sizes.count)
            let shapes = sizes.map { size -> CGSize in
                let size = size ?? CGSize(width: 3, height: 2), longest = max(size.width, size.height)
                return CGSize(width: size.width / longest, height: size.height / longest)
            }
            let rows = stride(from: 0, to: shapes.count, by: columns).map { start in shapes[start..<min(start + columns, shapes.count)].map(\.height).max() ?? 0 }
            let high = rows.reduce(0, +), count = Double(rows.count), across = Double(columns)
            let widest = (edge - gap * (across + 1)) / across, highest = (edge - gap * (count + 1) - (labelHeight + 1) * count) / high
            var cell = max(16, min(widest, highest).rounded(.down))
            func height(_ cell: Double) -> Double { rows.reduce(gap) { $0 + ($1 * cell).rounded(.up) + labelHeight + gap } }
            while cell > 16, height(cell) > edge { cell -= 1 }
            var tops: [Double] = [], top = gap
            for row in rows {
                tops.append(top)
                top += (row * cell).rounded(.up) + labelHeight + gap
            }
            (self.columns, width, self.height) = (columns, Int(across * cell + gap * (across + 1)), Int(top))
            cells = shapes.enumerated().map { index, shape in
                let row = index / columns, left = gap + Double(index % columns) * (cell + gap)
                // As JavaScript rounds.
                let width = max(1, (shape.width * cell + 0.5).rounded(.down)), height = max(1, (shape.height * cell + 0.5).rounded(.down))
                let floor = tops[row] + (rows[row] * cell).rounded(.up)
                return Cell(photo: CGRect(x: left + ((cell - width) / 2).rounded(.down), y: floor - height, width: width, height: height),
                            label: CGRect(x: left, y: floor, width: cell, height: labelHeight))
            }
        }
    }

    /// `fitted`: a text that does not fit keeps its start and its end, which tell IDs apart.
    static func fitted(_ text: String, _ width: Double, _ size: Double = Layout.textSize) -> String {
        let room = max(3, Int(width / (size * 0.58)))
        guard text.count > room else { return text }
        let kept = room - 1, start = (kept + 1) / 2
        return text.prefix(start) + "…" + text.suffix(kept - start)
    }

    func image() throws -> InspectBookResult.Image {
        let size = CGSize(width: layout.width, height: layout.height)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: layout.width, height: layout.height, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw AgentFailure("AUTHORING_FAILED", "The photo sheet could not be drawn.")
        }
        func fill(_ area: CGRect, _ gray: Int) {
            context.setFillColor(Self.gray(gray))
            context.fill(CGRect(x: area.minX, y: size.height - area.maxY, width: area.width, height: area.height))
        }
        fill(CGRect(origin: .zero, size: size), 0xE9)
        context.interpolationQuality = .high
        var cells: [InspectBookResult.Image.Cell] = []
        for (photo, cell) in zip(photos, layout.cells) {
            try Task.checkCancellation()
            var missing: String?
            let area = cell.photo, middle = cell.label.midX
            if let picture = Self.picture(of: photo, longest: max(area.width, area.height)) {
                fill(area, 0xFF)
                context.draw(picture, in: CGRect(x: area.minX, y: size.height - area.maxY, width: area.width, height: area.height))
            } else {
                let reason = photo.problem ?? "The photo is not available."
                missing = reason
                fill(area, 0xD0)
                write(Self.fitted(Self.fitted(reason, area.width) == reason ? reason : "Not available", area.width), at: CGPoint(x: area.midX, y: area.midY), gray: 0x55, in: context)
            }
            write(Self.fitted(photo.id, cell.label.width), at: CGPoint(x: middle, y: cell.label.minY + Layout.line * 0.85), gray: 0x11, isBold: true, in: context)
            write(Self.fitted(photo.captured?.replacingOccurrences(of: "T", with: " ") ?? "No capture time", cell.label.width), at: CGPoint(x: middle, y: cell.label.minY + Layout.line * 1.85), gray: 0x44, in: context)
            let place: [(String, AgentValue)] = [("x", area.minX), ("y", area.minY), ("width", area.width), ("height", area.height)].map { ($0.0, AgentValue(.number(Double($0.1)))) }
            cells.append(.init(photo: photo.id, missing: missing, more: AgentMap(place)))
        }
        let type = format == .png ? UTType.png : .jpeg, data = NSMutableData()
        guard let drawn = context.makeImage(), let file = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { throw AgentFailure("AUTHORING_FAILED", "The photo sheet could not be drawn.") }
        CGImageDestinationAddImage(file, drawn, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(file) else { throw AgentFailure("AUTHORING_FAILED", "The photo sheet could not be written.") }
        let more: AgentMap<AgentValue> = ["columns": AgentValue(.number(Double(layout.columns))), "data": AgentValue(.text(ExactString((data as Data).base64EncodedString())))]
        return InspectBookResult.Image(width: Double(layout.width), height: Double(layout.height), mimeType: format == .png ? .imagePng : .imageJpeg, cells: cells, more: more)
    }

    /// Upright, and no larger than it is needed.
    private static func picture(of photo: Photo, longest: Double) -> CGImage? {
        for file in [longest <= 240 ? photo.thumbnail : nil, photo.file].compactMap({ $0 }) {
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: longest.rounded(.up)]
            if let source = CGImageSourceCreateWithURL(file as CFURL, nil), let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) { return image }
        }
        return nil
    }
    private static func gray(_ value: Int) -> CGColor { CGColor(srgbRed: Double(value) / 255, green: Double(value) / 255, blue: Double(value) / 255, alpha: 1) }
    /// Centred, on a baseline that is measured from the top.
    private func write(_ text: String, at point: CGPoint, gray: Int, isBold: Bool = false, in context: CGContext) {
        let font = CTFontCreateWithName((isBold ? "Helvetica-Bold" : "Helvetica") as CFString, Layout.textSize, nil)
        let attributes = [kCTFontAttributeName: font, kCTForegroundColorAttributeName: Self.gray(gray)] as CFDictionary
        guard let string = CFAttributedStringCreate(nil, text as CFString, attributes) else { return }
        let line = CTLineCreateWithAttributedString(string), width = CTLineGetTypographicBounds(line, nil, nil, nil)
        context.textPosition = CGPoint(x: point.x - width / 2, y: Double(layout.height) - point.y)
        CTLineDraw(line, context)
    }
}
