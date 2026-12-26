import CoreGraphics
import Foundation
import ImageIO
import SwiftUI

/// Decodes a thumbnail file or image bytes into a platform-independent `CGImage` without AppKit or UIKit.
public enum ThumbnailLoader {
    public static func load(contentsOfFile path: String) -> CGImage? {
        let url = URL(fileURLWithPath: path)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    public static func load(data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }
}

/// A photo, or a sign for what is not one.
public struct PanelThumbnail: View {
    public let image: CGImage?
    public let symbol: String
    public var isWarning: Bool
    public var size: CGSize

    public init(image: CGImage?, symbol: String, isWarning: Bool = false, size: CGSize = CGSize(width: 36, height: 27)) {
        self.image = image
        self.symbol = symbol
        self.isWarning = isWarning
        self.size = size
    }

    public var body: some View {
        ZStack {
            if let image {
                Image(decorative: image, scale: 1).resizable().scaledToFill()
            } else {
                Rectangle().fill(.quaternary.opacity(0.6))
                Image(systemName: symbol).foregroundStyle(isWarning ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(.rect(cornerRadius: 4))
        .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(.separator, lineWidth: 0.5) }
        .accessibilityHidden(true)
    }
}
