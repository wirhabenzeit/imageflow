import AppKit
import Observation
import SwiftUI

// What a sheet shows is the protocol's `SpreadContentItem`; the inline texts the layout marks on the page
// (`kind == "text"`) are added here, from the layout preview geometry. Clicking a row selects that element on the
// canvas, through the editor bridge (`__imageflowSelect`).
extension SpreadContentItem: Identifiable {
    var isSet: Bool { kind == "photoSet" }
    var isElement: Bool { kind == "element" }
    var isText: Bool { kind == "text" }
}

/// The texts and photos of the selected sheet. A click on one selects it on the canvas, with the editor that a click there opens.
@MainActor @Observable
final class SpreadContents {
    @ObservationIgnored var onSelect: ((SpreadContentItem) -> Void)?
    /// The local thumbnail file of a placed photo, or nil.
    @ObservationIgnored var thumbnailPath: ((String) -> String?)?
    let fold = PanelFold("inspector.spreadContentsCollapsed")

    private(set) var items: [SpreadContentItem] = []
    private(set) var title = "On this spread"
    /// The photo sets that are open.
    private var openSets: Set<String> = []
    @ObservationIgnored private var thumbnails: [String: NSImage] = [:]
    /// Counts the changes of the book's photos: one may have its thumbnail only now.
    private var photosTurn = 0

    func apply(_ state: InspectorForm, inlineTexts: [SpreadContentItem] = []) {
        let next = inlineTexts + state.contents, nextTitle = state.contentsTitle ?? "On this spread"
        if items != next { items = next }
        if title != nextTitle { title = nextTitle }
    }
    func isOpen(_ set: SpreadContentItem) -> Bool { openSets.contains(set.id) }
    func press(_ item: SpreadContentItem) {
        if !item.isSet { onSelect?(item) } else if openSets.remove(item.id) == nil { openSets.insert(item.id) }
    }
    func reloadPhotos() { photosTurn += 1 }
    /// Decoded once for each photo.
    func thumbnail(_ photo: String) -> NSImage? {
        _ = photosTurn
        if let known = thumbnails[photo] { return known }
        guard let path = thumbnailPath?(photo), let image = NSImage(contentsOfFile: path) else { return nil }
        thumbnails[photo] = image
        return image
    }
}

struct SpreadContentsView: View {
    let model: SpreadContents
    let isCompact: Bool

    var body: some View {
        @Bindable var fold = model.fold
        PanelSection(title: model.title, hasHeading: !isCompact, isOpen: $fold.isOpen) {
            if isCompact {
                // A set shows its first photo, and selects it.
                VStack(spacing: 2) { ForEach(model.items) { item in ContentButton(model: model, item: item.isSet ? item.items?.first ?? item : item, name: item, isCompact: true) } }
                    .frame(maxWidth: .infinity)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(model.items) { item in
                        ContentButton(model: model, item: item, name: item, isCompact: false)
                        if item.isSet, model.isOpen(item) {
                            ForEach(item.items ?? []) { ContentButton(model: model, item: $0, name: $0, isCompact: false).padding(.leading, 18) }
                        }
                    }
                }
                // The words stand where those of the headings do, with the highlight around them.
                .padding(.horizontal, -6)
            }
        }
    }
}

private struct ContentButton: View {
    let model: SpreadContents
    let item: SpreadContentItem
    /// What names it: the set, for the first photo of one.
    let name: SpreadContentItem
    let isCompact: Bool
    @State private var isHovered = false

    var body: some View {
        Button { model.press(item) } label: {
            HStack(spacing: 8) {
                PanelThumbnail(image: (item.source ?? item.items?.first?.source).flatMap(model.thumbnail), symbol: symbol, isWarning: item.overLimit == true)
                if !isCompact {
                    VStack(alignment: .leading, spacing: 1) {
                        PanelLabel(item.label).font(.subheadline)
                        if !item.value.isEmpty {
                            Text(item.value).font(.caption).lineLimit(1).truncationMode(.tail).foregroundStyle(item.overLimit == true ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                        }
                    }
                    Spacer(minLength: 0)
                    if item.isSet {
                        Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.secondary).rotationEffect(.degrees(model.isOpen(item) ? 90 : 0))
                    }
                }
            }
            .padding(.horizontal, 6).padding(.vertical, 5)
            .contentShape(.rect)
        }
        .buttonStyle(PanelRowStyle(isHovered: isHovered))
        .onHover { isHovered = $0 }
        .help(name.value.isEmpty ? name.label : name.label + " · " + name.value)
        .accessibilityLabel(item.isSet ? "\(item.label), \(item.items?.count ?? 0) photos" : "Edit " + name.label)
    }
    private var symbol: String {
        switch item.kind {
        case "text": "textformat"
        case "photo": item.source == nil ? "photo.badge.plus" : "photo"
        case "markdown": "doc.text"
        case "photoSet": "photo.on.rectangle.angled"
        default: "gearshape"
        }
    }
}

/// A line that can be pressed, in a rounded highlight under the pointer.
private struct PanelRowStyle: ButtonStyle {
    let isHovered: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.background(.primary.opacity(configuration.isPressed ? 0.12 : isHovered ? 0.06 : 0), in: .rect(cornerRadius: 6))
    }
}

/// A photo, or a sign for what is not one.
struct PanelThumbnail: View {
    let image: NSImage?
    let symbol: String
    var isWarning = false
    var size = CGSize(width: 36, height: 27)

    var body: some View {
        ZStack {
            if let image { Image(nsImage: image).resizable().scaledToFill() }
            else {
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
