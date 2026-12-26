import AppKit
import Observation
import SwiftUI

/// One line of a list of content that is set aside.
struct KeptContentRow: Equatable {
    /// A box it can go to, by its place among all of them.
    struct Target: Equatable {
        let index: Int
        let title: String
    }
    let name: String
    /// Where it was.
    let place: String
    /// The photo whose thumbnail shows; nil for a text.
    let photo: String?
    let targets: [Target]
    /// What the menu says instead of the boxes when there are none.
    let noTarget: String
}

/// Content that a layout change set aside: each photo or text with a menu of the boxes it can go to, and Discard. The section shows while there is some.
@MainActor @Observable
final class KeptContents {
    @ObservationIgnored var onPlace: ((_ row: Int, _ target: Int) -> Void)?
    @ObservationIgnored var onDiscard: ((_ row: Int) -> Void)?
    @ObservationIgnored var thumbnailPath: ((String) -> String?)?
    let fold: PanelFold
    /// Whether a choice counts: not while one is carried out, after which the list is another.
    var isEnabled = true
    private(set) var title = ""
    private(set) var rows: [KeptContentRow] = []
    private(set) var thumbnails: [NSImage?] = []

    init(_ preference: String) { fold = PanelFold(preference) }

    func apply(title next: String, rows nextRows: [KeptContentRow]) {
        if title != next { title = next }
        guard rows != nextRows else { return }
        thumbnails = nextRows.map { $0.photo.flatMap { thumbnailPath?($0) }.flatMap(NSImage.init(contentsOfFile:)) }
        rows = nextRows
    }
}

struct KeptContentsView: View {
    let model: KeptContents

    var body: some View {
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
