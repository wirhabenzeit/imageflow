import Observation
import SwiftUI

/// The texts and photos of the selected sheet. A click on one selects it on the canvas, with the editor that a click there opens.
@MainActor @Observable
public final class SpreadContents {
    @ObservationIgnored public var onSelect: ((InspectorContentItem) -> Void)?
    /// Takes a photo out that its set does not show, as it has no place on the page to do it from. With the set.
    @ObservationIgnored public var onRemove: ((InspectorContentItem, InspectorContentItem) -> Void)?
    /// The local thumbnail file of a placed photo, or nil.
    @ObservationIgnored public var thumbnailPath: ((String) -> String?)?
    public let fold: PanelFold

    public private(set) var items: [InspectorContentItem] = []
    public private(set) var title = "On this spread"
    /// The photo sets that are open.
    private var openSets: Set<String> = []
    /// Counts the changes of the book's photos: one may have its thumbnail only now.
    fileprivate private(set) var photosTurn = 0

    public private(set) var isEnabled = true

    public init(_ preferences: PanelPreferences = PanelPreferences()) { fold = PanelFold("inspector.spreadContentsCollapsed", in: preferences) }

    public func apply(_ state: InspectorForm) {
        if isEnabled == state.readOnly { isEnabled = !state.readOnly }
        let next = state.contents, nextTitle = state.contentsTitle ?? "On this spread"
        if items != next { items = next }
        if title != nextTitle { title = nextTitle }
    }
    public func isOpen(_ set: InspectorContentItem) -> Bool { openSets.contains(set.id) }
    public func press(_ item: InspectorContentItem) {
        if !item.isSet { onSelect?(item) } else if openSets.remove(item.id) == nil { openSets.insert(item.id) }
    }
    public func reloadPhotos() { photosTurn += 1 }
}

public struct SpreadContentsView: View {
    public let model: SpreadContents
    public let isCompact: Bool
    let slide: PanelSlide?

    /// `slide`: while the Inspector turns into a rail or back.
    public init(model: SpreadContents, isCompact: Bool, slide: PanelSlide? = nil) {
        self.model = model
        self.isCompact = isCompact
        self.slide = slide
    }
    /// Between two lines of the rail.
    private static let spacing: CGFloat = 2

    public var body: some View {
        @Bindable var fold = model.fold
        PanelSection(title: model.title, opening: slide?.opening ?? (isCompact ? 0 : 1), isOpen: $fold.isOpen) {
            if isCompact {
                // A set shows its first photo, and selects it.
                VStack(spacing: Self.spacing) { ForEach(model.items) { item in ContentButton(model: model, item: item.isSet ? item.items.first ?? item : item, name: item, isCompact: true) } }
                    .frame(maxWidth: .infinity)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(model.items) { item in
                        ContentButton(model: model, item: item, name: item, isCompact: false, slide: slide)
                            .padding(.top, item.id == model.items.first?.id ? 0 : slide?.between(Self.spacing, 0) ?? 0)
                        if item.isSet, model.isOpen(item) {
                            ForEach(item.items) { photo in
                                HStack(spacing: 4) {
                                    ContentButton(model: model, item: photo, name: photo, isCompact: false)
                                    if photo.isOverLimit, let remove = model.onRemove {
                                        Button("Remove") { remove(photo, item) }.looksLikeLink().font(.caption).fixedSize().disabled(!model.isEnabled)
                                            .help("This layout has no place for the photo. It stays in the book’s assets.").accessibilityLabel("Remove " + photo.label)
                                    }
                                }
                                .padding(.leading, 18)
                                .unfolded(slide?.opening ?? 1)
                            }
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
    let item: InspectorContentItem
    /// What names it: the set, for the first photo of one.
    let name: InspectorContentItem
    let isCompact: Bool
    var slide: PanelSlide?
    @State private var isHovered = false

    private static let inset = CGSize(width: 6, height: 5)
    /// From its place in the full line to that in the middle of the rail.
    private var shift: CGFloat {
        guard let slide else { return 0 }
        return slide.between(slide.railEdge + (PanelMode.compactExtent - FileThumbnail.usualSize.width) / 2 - PanelMetrics.inset, 0)
    }

    var body: some View {
        Button { model.press(item) } label: {
            HStack(spacing: 8) {
                ContentThumbnail(model: model, photo: item.source ?? item.items.first?.source, symbol: symbol, isWarning: item.isOverLimit).offset(x: shift)
                if !isCompact {
                    VStack(alignment: .leading, spacing: 1) {
                        PanelLabel(item.label).font(.subheadline)
                        if !item.value.isEmpty {
                            Text(item.value).font(.caption).lineLimit(1).truncationMode(.tail).foregroundStyle(item.isOverLimit ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                        }
                    }
                    .offset(x: shift).opacity(Double(slide?.words ?? 1))
                    Spacer(minLength: 0)
                    if item.isSet {
                        Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.secondary).rotationEffect(.degrees(model.isOpen(item) ? 90 : 0)).opacity(Double(slide?.words ?? 1))
                    }
                }
            }
            .padding(.horizontal, Self.inset.width).padding(.vertical, Self.inset.height)
            .unfolded(slide?.opening ?? 1, least: FileThumbnail.usualSize.height + 2 * Self.inset.height)
            .contentShape(.rect)
        }
        .buttonStyle(PanelRowStyle(isHovered: isHovered))
        .onHover { isHovered = $0 }
        .help(name.value.isEmpty ? name.label : name.label + " · " + name.value)
        .accessibilityLabel(item.isSet ? "\(item.label), \(item.items.count) photos" : "Edit " + name.label)
    }
    private var symbol: String {
        switch item.kind {
        case .marked: "textformat"
        case .content(.photo): item.source == nil ? "photo.badge.plus" : "photo"
        case .content(.markdown): "doc.text"
        case .content(.photoSet): "photo.on.rectangle.angled"
        case .content(.element): "gearshape"
        }
    }
}

/// Apart from its button, so that a change of the book's photos draws only this anew, and the pointer over the line does not look for the file.
private struct ContentThumbnail: View {
    let model: SpreadContents
    let photo: String?, symbol: String, isWarning: Bool

    var body: some View {
        let turn = model.photosTurn
        FileThumbnail(path: photo.flatMap { model.thumbnailPath?($0) }, symbol: symbol, isWarning: isWarning, version: turn)
    }
}

/// A line that can be pressed, in a rounded highlight under the pointer.
private struct PanelRowStyle: ButtonStyle {
    let isHovered: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.background(.primary.opacity(configuration.isPressed ? 0.12 : isHovered ? 0.06 : 0), in: .rect(cornerRadius: 6))
    }
}
