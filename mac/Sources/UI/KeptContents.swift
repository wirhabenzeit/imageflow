import CoreGraphics
import Observation
import SwiftUI

/// One line of a list of content that is set aside.
public struct KeptContentRow: Equatable, Sendable {
    /// A box it can go to, by its place among all of them.
    public struct Target: Equatable, Sendable {
        public let index: Int
        public let title: String
        public init(index: Int, title: String) { (self.index, self.title) = (index, title) }
    }
    public let name: String
    /// Where it was.
    public let place: String
    /// The photo whose thumbnail shows; nil for a text.
    public let photo: String?
    public let targets: [Target]
    /// What the menu says instead of the boxes when there are none.
    public let noTarget: String

    public init(name: String, place: String, photo: String?, targets: [Target], noTarget: String) {
        (self.name, self.place, self.photo, self.targets, self.noTarget) = (name, place, photo, targets, noTarget)
    }
}

/// Content that a layout change set aside: each photo or text with a menu of the boxes it can go to, and Discard. The section shows while there is some.
@MainActor @Observable
public final class KeptContents {
    @ObservationIgnored public var onPlace: ((_ row: Int, _ target: Int) -> Void)?
    @ObservationIgnored public var onDiscard: ((_ row: Int) -> Void)?
    @ObservationIgnored public var thumbnailPath: ((String) -> String?)?
    public let fold: PanelFold
    /// Whether a choice counts: not while one is carried out, after which the list is another.
    public var isEnabled = true
    public private(set) var title = ""
    public private(set) var rows: [KeptContentRow] = []
    public private(set) var thumbnails: [CGImage?] = []

    public init(_ preference: String) { fold = PanelFold(preference) }

    public func apply(title next: String, rows nextRows: [KeptContentRow]) {
        if title != next { title = next }
        guard rows != nextRows else { return }
        thumbnails = nextRows.map { $0.photo.flatMap { thumbnailPath?($0) }.flatMap(ThumbnailLoader.load(contentsOfFile:)) }
        rows = nextRows
    }
}

public struct KeptContentsView: View {
    public let model: KeptContents
    public init(model: KeptContents) { self.model = model }

    public var body: some View {
        @Bindable var fold = model.fold
        PanelSection(title: model.title, isOpen: $fold.isOpen) {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(Array(zip(model.rows, model.thumbnails).enumerated()), id: \.offset) { index, entry in
                    let (row, image) = entry
                    HStack(alignment: .top, spacing: 8) {
                        PanelThumbnail(image: image, symbol: row.photo == nil ? "doc.text" : "photo")
                        VStack(alignment: .leading, spacing: 1) {
                            PanelLabel(row.name).help(row.name)
                            Text(row.place).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                            HStack(spacing: 6) {
                                Menu(row.targets.isEmpty ? row.noTarget : "Place in…") {
                                    ForEach(row.targets, id: \.index) { target in Button(target.title) { model.onPlace?(index, target.index) } }
                                }
                                .lineLimit(1)
                                .disabled(row.targets.isEmpty)
                                .help(row.targets.isEmpty ? row.noTarget : "")
                                .accessibilityLabel("Place " + row.name + " in")
                                Button("Discard") { model.onDiscard?(index) }.fixedSize().accessibilityLabel("Discard " + row.name)
                            }
                            .padding(.top, 4)
                        }
                    }
                }
            }
            .disabled(!model.isEnabled)
            .panelControls()
        }
    }
}
