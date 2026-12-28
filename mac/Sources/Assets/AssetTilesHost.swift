import AppKit
import ImageFlowUI
import SwiftUI
import UniformTypeIdentifiers

/// `AssetTilesView` in the strip, with the keys and the context menu: the menu is AppKit's, as a right click selects its tile first.
final class AssetTilesHost: NSHostingView<AssetTilesView> {
    /// The menu at a point from the upper left corner.
    var menuAt: ((CGPoint) -> NSMenu?)?
    /// Whether it took the key.
    var onKey: ((NSEvent) -> Bool)?

    convenience init(_ model: AssetTilesModel) { self.init(rootView: AssetTilesView(model: model)) }
    required init(rootView: AssetTilesView) { super.init(rootView: rootView) }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var acceptsFirstResponder: Bool { true }
    override func keyDown(with event: NSEvent) { if onKey?(event) != true { super.keyDown(with: event) } }
    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        return menuAt?(CGPoint(x: point.x, y: isFlipped ? point.y : bounds.height - point.y))
    }
}

/// The icons that the system has for the assets.
@MainActor
enum AssetAppIcons {
    /// Of the apps that photos come from, where they are on this Mac, asked for once.
    static let images: [AssetSource: CGImage] = {
        // Lightroom Classic where its installer puts it, as desktop/main.ts looks for it.
        let apps = [(AssetSource.lightroom, "/Applications/Adobe Lightroom Classic/Adobe Lightroom Classic.app"), (.photos, "/System/Applications/Photos.app")]
        return Dictionary(uniqueKeysWithValues: apps.compactMap { source, path in
            guard FileManager.default.fileExists(atPath: path) else { return nil }
            return NSWorkspace.shared.icon(forFile: path).pixels(32).map { (source, $0) }
        })
    }()

    /// Of a file, or of its kind where it is not here.
    static func icon(of file: FileAsset) -> CGImage? {
        let icon = file.originalPath.map { NSWorkspace.shared.icon(forFile: $0) }
            ?? NSWorkspace.shared.icon(for: UTType(filenameExtension: (file.fileName as NSString).pathExtension) ?? .data)
        return icon.pixels(192)
    }
}

private extension NSImage {
    /// The one of its pictures that is sharp at this many pixels.
    func pixels(_ size: CGFloat) -> CGImage? {
        var rect = NSRect(x: 0, y: 0, width: size, height: size)
        return cgImage(forProposedRect: &rect, context: nil, hints: [.interpolation: NSImageInterpolation.high.rawValue])
    }
}
