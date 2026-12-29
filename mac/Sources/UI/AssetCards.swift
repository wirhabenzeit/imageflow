import CoreGraphics
import Foundation
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// What a text's card says.
public struct AssetTextWords: Equatable, Sendable {
    public enum Tone: Sendable { case text, nothing, absent }
    public var title = ""
    /// Empty where it is the title.
    public var fileName = ""
    public var excerpt = "", tone = Tone.text
    /// What is wrong with its source, before the last line.
    public var state: String?
    public var line = ""
    /// Nil while the badge is not shown.
    public var source: AssetSource?
    public var label = "", help = ""

    public init() {}

    public init(_ text: TextAsset, showSourceBadge: Bool) {
        title = text.title.isEmpty ? text.fileName : text.title
        fileName = title == text.fileName ? "" : text.fileName
        if showSourceBadge { source = AssetSource(provider: text.provider) }
        state = assetStateLabel(text.sourceState, isPending: false, problem: text.sourceProblem)
        // A text that is not here has no words to count, unless the book kept a copy.
        if text.words == 0, text.excerpt.isEmpty, let state = text.sourceState, state != "available" {
            (excerpt, tone) = (state == "missing" ? "Missing file" : "The file cannot be read here", .absent)
        } else if text.excerpt.isEmpty {
            (excerpt, tone) = (text.words == 0 ? "No text yet" : "", .nothing)
        } else {
            excerpt = text.excerpt
        }
        // The word count first, so truncation only ever cuts the pages (C-7).
        let isPlaced = !text.unused && !text.usage.isEmpty, usage = isPlaced ? text.usage : "Not placed"
        line = tone == .absent ? usage : (text.words == 1 ? "1 word" : "\(text.words) words") + " · " + usage
        label = title + ", " + (isPlaced ? usage : "not placed")
        help = [title, fileName.isEmpty ? nil : fileName, usage, state.map { text.sourceProblem ?? $0 }].compactMap { $0 }.joined(separator: "\n")
    }
}

/// What a file's card says.
public struct AssetFileWords: Equatable, Sendable {
    public var title = ""
    public var state: String?
    public var line = ""
    public var source: AssetSource?
    /// Its icon is pale while it is not on this device.
    public var isAbsent = false
    public var label = "", help = ""

    public init() {}

    public init(_ file: FileAsset, showSourceBadge: Bool) {
        title = file.fileName
        if showSourceBadge { source = AssetSource(provider: file.provider) }
        state = assetStateLabel(file.sourceState, isPending: false, problem: file.sourceProblem)
        let usage = file.unused || file.usage.isEmpty ? "Not used" : file.usage
        // Electron says the folder of a linked file beside its name.
        let folder = file.provider == "linked" ? file.originalPath.map { "in " + (($0 as NSString).deletingLastPathComponent as NSString).lastPathComponent } : nil
        line = [usage, folder].compactMap { $0 }.joined(separator: " · ")
        isAbsent = file.originalPath == nil
        label = [title, usage, state].compactMap { $0 }.joined(separator: ", ")
        help = [title, usage, state.map { file.sourceProblem ?? $0 }].compactMap { $0 }.joined(separator: "\n")
    }
}

/// Where the parts of a card are, by name, from its upper left corner. It changes nothing that is drawn.
@MainActor
public final class AssetCardParts {
    public fileprivate(set) var frames: [String: CGRect] = [:]
}

@MainActor @Observable
public final class AssetTextCardModel {
    public private(set) var words = AssetTextWords()
    public private(set) var canEdit = false
    public var isSelected = false
    /// Place on Current Spread is among what VoiceOver, Switch Control and Voice Control offer for the tile.
    public private(set) var canPlace = false
    @ObservationIgnored private var onPlace: (() -> Void)?
    @ObservationIgnored public let parts = AssetCardParts()
    @ObservationIgnored private var onEdit: (() -> Void)?

    public init() {}

    /// `onEdit`: the pencil's; nil while the text cannot be edited.
    public func show(_ text: TextAsset, isSelected: Bool, showSourceBadge: Bool, onEdit: (() -> Void)?) {
        self.onEdit = onEdit
        let words = AssetTextWords(text, showSourceBadge: showSourceBadge)
        if words != self.words { self.words = words }
        if canEdit != (onEdit != nil) { canEdit = onEdit != nil }
        if isSelected != self.isSelected { self.isSelected = isSelected }
    }
    public func edit() { onEdit?() }
    /// `action`: what a drag onto the sheet on show would do; nil where nothing can be placed.
    public func offerPlacing(_ action: (() -> Void)?) {
        onPlace = action
        if canPlace != (action != nil) { canPlace = action != nil }
    }
    public func place() { onPlace?() }
}

@MainActor @Observable
public final class AssetFileCardModel {
    public private(set) var words = AssetFileWords()
    /// The icon of its kind; a picture shows itself, as in Finder.
    public private(set) var icon: CGImage?
    public var isSelected = false
    @ObservationIgnored public let parts = AssetCardParts()
    private struct Shown: Equatable { let id: String, name: String, path: String? }
    @ObservationIgnored private var shown: Shown?
    @ObservationIgnored private let thumbnails: AssetThumbnailCache

    public init(thumbnails: AssetThumbnailCache = .shared) { self.thumbnails = thumbnails }

    /// `icon`: what the system shows for the file, asked for only when it is another one.
    public func show(_ file: FileAsset, isSelected: Bool, showSourceBadge: Bool, icon: (FileAsset) -> CGImage?) {
        let words = AssetFileWords(file, showSourceBadge: showSourceBadge)
        if words != self.words { self.words = words }
        if isSelected != self.isSelected { self.isSelected = isSelected }
        let now = Shown(id: file.id, name: file.fileName, path: file.originalPath)
        guard now != shown else { return }
        shown = now
        self.icon = icon(file)
        guard let path = file.originalPath, UTType(filenameExtension: (file.fileName as NSString).pathExtension)?.conforms(to: .image) == true else { return }
        thumbnails.request(path: path) { [weak self] image in
            guard let self, let image, shown == now else { return }
            self.icon = image
        }
    }
}

/// How tall the parts of a card are. All grow alike with the text size the reader chose, so a line always has room for its words.
private struct AssetCardMetrics: DynamicProperty {
    /// The name, which stands out, and the smaller words.
    @ScaledMetric(relativeTo: .caption) var title: CGFloat = 12
    @ScaledMetric(relativeTo: .caption) var words: CGFloat = 10
    @ScaledMetric(relativeTo: .caption) var pencil: CGFloat = 11
    @ScaledMetric(relativeTo: .caption) var heading: CGFloat = 17
    @ScaledMetric(relativeTo: .caption) var name: CGFloat = 16
    @ScaledMetric(relativeTo: .caption) var line: CGFloat = 14
    /// The words of the excerpt, and the least room for a line of them.
    @ScaledMetric(relativeTo: .caption) var serif: CGFloat = 10.5
    @ScaledMetric(relativeTo: .caption) var excerpt: CGFloat = 13
}

/// One text as a card, as Electron's `.source-text`: its name with the pencil, how it goes on in the book's serif face, and one plain line
/// "620 words · Pages 6–7, 14–15". Electron names the card by the file and begins the excerpt with the text's heading. Here the heading is the name, said once,
/// and the file's name stands small below it where the card is tall enough.
public struct AssetTextCard: View {
    let model: AssetTextCardModel
    let sourceIcon: ((AssetSource) -> CGImage?)?

    public init(model: AssetTextCardModel, sourceIcon: ((AssetSource) -> CGImage?)? = nil) { (self.model, self.sourceIcon) = (model, sourceIcon) }

    public var body: some View { AssetTextFace(model: model, sourceIcon: sourceIcon).compactTextSize() }
}

private struct AssetTextFace: View {
    let model: AssetTextCardModel
    let sourceIcon: ((AssetSource) -> CGImage?)?
    private let metrics = AssetCardMetrics()

    init(model: AssetTextCardModel, sourceIcon: ((AssetSource) -> CGImage?)?) { (self.model, self.sourceIcon) = (model, sourceIcon) }

    var body: some View {
        let words = model.words
        GeometryReader { card in
            let height = card.size.height, inset: CGFloat = height < 90 ? 6 : 8
            let namesFile = !words.fileName.isEmpty && height >= 100
            // What is left between the names and the last line. The text is cut to the lines that fit, and one that has no room for a line is not shown.
            let room = height - 2 * inset - metrics.heading - (namesFile ? metrics.line : 0) - metrics.line - 4
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 5) {
                    if let source = words.source { AssetSourceMark(source: source, icon: sourceIcon?(source)).assetMarkSize(14).help(source.title).part("source", of: model.parts) }
                    Text(words.title).font(.system(size: metrics.title, weight: .semibold).monospacedDigit()).lineLimit(1)
                        .part("title", of: model.parts)
                    Spacer(minLength: 0)
                    AssetEditButton(isEnabled: model.canEdit, metrics: metrics, edit: model.edit).part("edit", of: model.parts)
                }
                .frame(height: metrics.heading)
                if namesFile {
                    Text(words.fileName).font(.system(size: metrics.words)).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
                        .frame(height: metrics.line).part("file", of: model.parts)
                }
                if room >= metrics.excerpt, !words.excerpt.isEmpty {
                    AssetExcerpt(text: words.excerpt, tone: words.tone, size: metrics.serif)
                        .frame(maxWidth: .infinity, maxHeight: room, alignment: .topLeading)
                        .part("excerpt", of: model.parts).padding(.top, 2)
                }
                Spacer(minLength: 0)
                AssetCardLine(state: words.state, text: words.line, metrics: metrics).frame(height: metrics.line).part("line", of: model.parts)
            }
            .padding(EdgeInsets(top: inset, leading: 10, bottom: inset, trailing: 8))
            .frame(width: card.size.width, height: height)
            .coordinateSpace(.named(AssetCardParts.space))
        }
        .modifier(AssetCardGround(isSelected: model.isSelected))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(words.label)
        .accessibilityAddTraits(model.isSelected ? .isSelected : [])
        .placeAction(model.canPlace, model.place)
    }
}

/// A file of the book's file parameters, as the Finder shows one: its icon, its name below, and where the book uses it (and, for a linked file, its folder) with
/// what is wrong with it. Electron lists the files in rows and columns; here they are one row of tiles which scrolls sideways, as the photos and the texts do.
public struct AssetFileCard: View {
    let model: AssetFileCardModel
    let sourceIcon: ((AssetSource) -> CGImage?)?

    public init(model: AssetFileCardModel, sourceIcon: ((AssetSource) -> CGImage?)? = nil) { (self.model, self.sourceIcon) = (model, sourceIcon) }

    public var body: some View { AssetFileFace(model: model, sourceIcon: sourceIcon).compactTextSize() }
}

private struct AssetFileFace: View {
    let model: AssetFileCardModel
    let sourceIcon: ((AssetSource) -> CGImage?)?
    private let metrics = AssetCardMetrics()

    init(model: AssetFileCardModel, sourceIcon: ((AssetSource) -> CGImage?)?) { (self.model, self.sourceIcon) = (model, sourceIcon) }

    var body: some View {
        let words = model.words
        GeometryReader { card in
            let inset: CGFloat = card.size.height < 90 ? 6 : 8
            VStack(spacing: 0) {
                // A square, however wide a picture is.
                Color.clear.aspectRatio(1, contentMode: .fit).overlay { AssetFileIcon(image: model.icon).opacity(words.isAbsent ? 0.5 : 1) }
                    .frame(maxWidth: 96, maxHeight: 96).part("icon", of: model.parts)
                    .frame(maxWidth: .infinity, maxHeight: .infinity).padding(.bottom, 4)
                // Cut in the middle: the end of the name says what kind of file it is.
                Text(words.title).font(.system(size: metrics.title).monospacedDigit()).lineLimit(1).truncationMode(.middle)
                    .frame(height: metrics.name).part("title", of: model.parts)
                AssetCardLine(state: words.state, text: words.line, metrics: metrics).frame(height: metrics.line).part("line", of: model.parts)
            }
            .padding(EdgeInsets(top: inset, leading: 8, bottom: inset, trailing: 8))
            .frame(width: card.size.width, height: card.size.height)
            .overlay(alignment: .topTrailing) {
                if let source = words.source {
                    AssetSourceMark(source: source, icon: sourceIcon?(source)).assetMarkSize(16).help(source.title)
                        .part("source", of: model.parts).padding(EdgeInsets(top: inset, leading: 0, bottom: 0, trailing: 8))
                }
            }
            .coordinateSpace(.named(AssetCardParts.space))
        }
        .modifier(AssetCardGround(isSelected: model.isSelected))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(words.label)
        .accessibilityAddTraits(model.isSelected ? .isSelected : [])
    }
}

private struct AssetEditButton: View {
    let isEnabled: Bool
    let metrics: AssetCardMetrics
    let edit: () -> Void

    var body: some View {
        Button(action: edit) { Image(systemName: "square.and.pencil").font(.system(size: metrics.pencil)).frame(minWidth: 20).frame(height: metrics.heading).contentShape(.rect) }
            .buttonStyle(.plain).foregroundStyle(.secondary).disabled(!isEnabled)
            .help("Edit Text…").accessibilityLabel("Edit Text")
    }
}

/// In the book's serif face, Electron's `.source-excerpt`.
private struct AssetExcerpt: View {
    let text: String
    let tone: AssetTextWords.Tone
    let size: CGFloat

    var body: some View {
        Text(text).font(.custom("Georgia", fixedSize: size))
            .foregroundStyle(tone == .absent ? AnyShapeStyle(.red) : tone == .nothing ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.secondary))
    }
}

/// The last line of a card. What is wrong with the source comes first, as Electron's warning badge: in orange, as somebody has to act.
private struct AssetCardLine: View {
    let state: String?
    let text: String
    let metrics: AssetCardMetrics

    var body: some View { Text(words).font(.system(size: metrics.words).monospacedDigit()).foregroundStyle(.secondary).lineLimit(1) }

    private var words: AttributedString {
        guard let state else { return AttributedString(text) }
        var warning = AttributedString(state)
        warning.foregroundColor = .orange
        return warning + AttributedString(" · " + text)
    }
}

private struct AssetFileIcon: View {
    let image: CGImage?

    var body: some View {
        if let image { Image(decorative: image, scale: 1).resizable().interpolation(.high).scaledToFit() }
        else { Image(systemName: "doc").resizable().scaledToFit().fontWeight(.light).foregroundStyle(.secondary) }
    }
}

/// The ground of a card, tinted while it is selected, and the ring that all tiles have.
private struct AssetCardGround: ViewModifier {
    let isSelected: Bool

    func body(content: Content) -> some View {
        content
            .background(Color.accentColor.opacity(isSelected ? 0.1 : 0), in: AssetTileRing.shape)
            .background(AssetTileColor.control, in: AssetTileRing.shape)
            .overlay { AssetTileRing(isSelected: isSelected) }
    }
}

private extension AssetCardParts { nonisolated static let space = "card" }

private extension View {
    /// Tells where this part of a card is, while it is shown.
    func part(_ name: String, of parts: AssetCardParts) -> some View {
        onGeometryChange(for: CGRect.self) { $0.frame(in: .named(AssetCardParts.space)) } action: { parts.frames[name] = $0 }
            .onDisappear { parts.frames[name] = nil }
    }
}
