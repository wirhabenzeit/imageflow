import AppKit

/// How big a point is on a display: the basis of zoom relative to print size, where 100% shows a page at its
/// physical size.
public struct DisplayScale: Equatable, Sendable {
    /// Points per millimetre of the screen's surface.
    public let pointsPerMillimeter: CGFloat
    /// True when the display reported no usable size and the classic 72 points per inch stands in.
    public let approximate: Bool

    public static let fallback = DisplayScale(pointsPerMillimeter: 72 / 25.4, approximate: true)

    /// From the display's reported physical width and its width in points. A display that reports nothing, or
    /// a size that would make the screen implausibly dense or coarse, falls back.
    public static func make(widthMM: CGFloat, widthPoints: CGFloat) -> DisplayScale {
        guard widthMM > 0, widthPoints > 0 else { return fallback }
        let scale = widthPoints / widthMM
        // 36 to 360 points per inch.
        guard scale > 36 / 25.4, scale < 360 / 25.4 else { return fallback }
        return DisplayScale(pointsPerMillimeter: scale, approximate: false)
    }

    /// The scale of `screen` (the main one when nil), from `CGDisplayScreenSize`.
    @MainActor
    public static func of(_ screen: NSScreen?) -> DisplayScale {
        guard let screen = screen ?? NSScreen.main,
              let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return fallback }
        let size = CGDisplayScreenSize(CGDirectDisplayID(number.uint32Value))
        return make(widthMM: size.width, widthPoints: screen.frame.width)
    }
}
