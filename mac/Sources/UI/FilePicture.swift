import CoreGraphics
import SwiftUI

/// A picture from a file, read off the main thread and no larger than it is shown. Until it is there, and where there is none, `placeholder`.
struct FilePicture<Placeholder: View>: View {
    let file: URL?
    /// In pixels.
    var edge = 720
    /// Another picture may take the place of the one in the file: with another one of these it is read again.
    var version: AnyHashable?
    @ViewBuilder var placeholder: Placeholder
    @State private var picture: CGImage?

    private struct Source: Hashable { let file: URL?, version: AnyHashable? }

    var body: some View {
        ZStack {
            if let picture { Image(decorative: picture, scale: 1).resizable().scaledToFit() } else { placeholder }
        }
        .task(id: Source(file: file, version: version)) {
            guard let file else { return picture = nil }
            picture = await ThumbnailLoader.loadAsync(contentsOfFile: file.path, maxPixelSize: edge)
        }
    }
}
