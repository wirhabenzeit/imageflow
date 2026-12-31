import CoreGraphics
import Foundation
import ImageFlowUI

/// A part of a sheet, drawn as sharp as the zoom shows it. It lies over the sheet's preview, which is too coarse for that zoom.
public struct SheetDetail {
    /// Of the preview it lies over: with another preview it is out of date.
    public let itemID: UUID
    /// In parts of the sheet, from its top left.
    public let part: CGRect
    /// How wide the whole sheet would be, as sharp as this.
    public let pixelWidth: CGFloat
    public let image: CGImage

    public init(itemID: UUID, part: CGRect, pixelWidth: CGFloat, image: CGImage) {
        (self.itemID, self.part, self.pixelWidth, self.image) = (itemID, part, pixelWidth, image)
    }
}

/// What is in view of a sheet whose preview is too coarse for the zoom.
public struct SheetDetailNeed: Equatable, Sendable {
    /// How much larger than its pixels a preview may be shown: a little shows only to who looks for it, and is not worth drawing anything.
    static let tolerated: CGFloat = 1.25
    /// So much more than is in view is drawn on each side, in parts of what is in view, so that a short scroll needs nothing new.
    static let margin: CGFloat = 0.1

    public let index: Int
    public let itemID: UUID
    /// What is in view, in parts of the sheet, from its top left.
    public let visible: CGRect
    /// How many pixels of the screen the whole sheet is wide.
    public let pixelWidth: CGFloat

    /// Nil where the preview will do, or nothing of the sheet is in view.
    init?(index: Int, item: SheetItem, frame: CGRect, visible: CGRect, pixelScale: CGFloat) {
        let shown = frame.intersection(visible), width = frame.width * pixelScale
        guard item.isReadable, frame.width > 0, frame.height > 0, !shown.isEmpty, width > item.pixelSize.width * Self.tolerated else { return nil }
        (self.index, itemID, pixelWidth) = (index, item.id, width)
        self.visible = CGRect(x: (shown.minX - frame.minX) / frame.width, y: (shown.minY - frame.minY) / frame.height,
                              width: shown.width / frame.width, height: shown.height / frame.height)
    }

    /// The part to draw.
    public var part: CGRect { around(Self.margin) }

    /// Whether nothing better can be drawn than this.
    public func isMet(by detail: SheetDetail?) -> Bool {
        detail.map { covers($0, visible) } ?? false
    }

    /// Whether a short scroll on would still find it sharp: half of the room is left on every side. Otherwise the next part is drawn before it is missed.
    public func isMetAhead(by detail: SheetDetail?) -> Bool {
        detail.map { covers($0, around(Self.margin / 2)) } ?? false
    }

    private func covers(_ detail: SheetDetail, _ place: CGRect) -> Bool {
        detail.itemID == itemID && detail.pixelWidth > pixelWidth * 0.99 && detail.part.insetBy(dx: -0.0005, dy: -0.0005).contains(place)
    }
    private func around(_ margin: CGFloat) -> CGRect {
        visible.insetBy(dx: -visible.width * margin, dy: -visible.height * margin).intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
    }
}
