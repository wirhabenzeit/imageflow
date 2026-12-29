import CoreGraphics
import Foundation
import Observation
import SwiftUI

/// What a photo tile shows besides its picture: the badges View settings and the book's own sources decide.
public struct AssetTileDetail: Equatable, Sendable {
    /// The badge for where the photo comes from, only while the book's assets come from several sources (C-2).
    public var showSourceBadge = false
    /// Whether the capture time chip shows at all (View → Show Capture Time).
    public var showCaptureTime = false
    /// The time alone, the day's heading already naming the date (C-11).
    public var timeOnly = false
    /// The tile is taller than its thumbnail is sharp at.
    public var isLarge = false
    public var hiddenMarks: Set<AssetViewOptions.Mark> = []

    public init(showSourceBadge: Bool = false, showCaptureTime: Bool = false, timeOnly: Bool = false, isLarge: Bool = false, hiddenMarks: Set<AssetViewOptions.Mark> = []) {
        (self.showSourceBadge, self.showCaptureTime, self.timeOnly) = (showSourceBadge, showCaptureTime, timeOnly)
        (self.isLarge, self.hiddenMarks) = (isLarge, hiddenMarks)
    }
}

/// Everything a photo tile says of its photo, in words and symbols: what is drawn, read out and checked.
public struct AssetPhotoBadges: Equatable, Sendable {
    /// How often the book uses it, "✓" once and "3×" oftener; nil while it is not used.
    public var count: String?
    /// Where it comes from; nil while the badge is not shown.
    public var source: AssetSource?
    /// What is wrong with it, above the time.
    public var state: String?
    public var time: String?
    /// The SF symbol of the one mark that is shown: flag first, then favourite, then stars.
    public var mark: String?
    public var color: AssetColorLabel?
    /// As Lightroom Classic shows a rejected photo.
    public var isDimmed = false
    /// "Harbour, Page 3, Missing, 14:05"
    public var label = ""
    /// Names, never the place on the disk: that may be a preview in a cache.
    public var help = ""

    public init() {}

    public init(_ photo: PhotoAsset, detail: AssetTileDetail) {
        if let uses = photo.places?.count, uses > 0 { count = uses == 1 ? "✓" : "\(uses)×" }
        if detail.showSourceBadge { source = AssetSource(provider: photo.provider) }
        state = assetStateLabel(photo.sourceState, isPending: photo.sourcePending == true, problem: photo.sourceProblem, isOutOfDate: photo.sourceOutOfDate == true)
        if detail.showCaptureTime, let captured = detail.timeOnly ? AssetListing.captureTimeOnly(photo.captured) : AssetListing.captureLabel(photo.captured) {
            time = (photo.capturedEstimated == true ? "~" : "") + captured
        }

        let hidden = detail.hiddenMarks, flag = hidden.contains(.flag) ? nil : photo.flag
        if flag == "pick" { mark = "flag.fill" }
        else if flag == "reject" { mark = "xmark.circle.fill" }
        else if photo.favorite == true, !hidden.contains(.heart) { mark = "heart.fill" }
        else if let rating = photo.rating, rating > 0, !hidden.contains(.stars) { mark = rating >= 5 ? "star.fill" : "\(rating).circle.fill" }
        if !hidden.contains(.color) { color = photo.color.flatMap(AssetColorLabel.init(rawValue:)) }
        isDimmed = flag == "reject"

        let isPlaced = !photo.unused && !photo.usage.isEmpty, usage = isPlaced ? photo.usage : "Not placed"
        label = [photo.title, isPlaced ? usage : "not placed", state, time].compactMap { $0 }.joined(separator: ", ")
        help = [photo.title, photo.fileName == photo.title ? nil : photo.fileName, usage, time, state.map { photo.sourceProblem ?? $0 }]
            .compactMap { $0 }.joined(separator: "\n")
    }
}

/// One photo tile: what it says and its picture, which it reads itself. A tile can be given another photo, as the strip does when it scrolls.
@MainActor @Observable
public final class AssetPhotoTileModel {
    public enum LoadState: String { case loading, loaded, failed }

    public private(set) var badges = AssetPhotoBadges()
    public private(set) var image: CGImage?
    public private(set) var loadState = LoadState.loading
    public var isSelected = false
    /// Place on Current Spread is among what VoiceOver, Switch Control and Voice Control offer for the tile.
    public private(set) var canPlace = false
    @ObservationIgnored private var onPlace: (() -> Void)?

    @ObservationIgnored private(set) var photo: PhotoAsset?
    @ObservationIgnored private var isLarge = false
    /// The file whose picture is wanted now: another one that is read by then is dropped.
    @ObservationIgnored private var path: String?
    @ObservationIgnored private let thumbnails: AssetThumbnailCache
    @ObservationIgnored private let large: AssetThumbnailCache

    public init(thumbnails: AssetThumbnailCache = .shared, large: AssetThumbnailCache = .large) { (self.thumbnails, self.large) = (thumbnails, large) }

    public func show(_ photo: PhotoAsset, isSelected: Bool, detail: AssetTileDetail) {
        let isOther = self.photo?.id != photo.id
        (self.photo, isLarge) = (photo, detail.isLarge)
        let badges = AssetPhotoBadges(photo, detail: detail)
        // Only what is another one now makes the tile draw again.
        if badges != self.badges { self.badges = badges }
        if isSelected != self.isSelected { self.isSelected = isSelected }
        if !(detail.isLarge && sharpen(photo)) { load(photo, isOther: isOther) }
    }

    /// `action`: what a drag onto the sheet on show would do; nil where nothing can be placed.
    public func offerPlacing(_ action: (() -> Void)?) {
        onPlace = action
        if canPlace != (action != nil) { canPlace = action != nil }
    }
    public func place() { onPlace?() }

    private func set(_ image: CGImage?, _ state: LoadState) {
        if image !== self.image { self.image = image }
        if state != loadState { loadState = state }
    }

    /// Same photo, same file: the picture stays. Same photo, new file (a refreshed preview): the old one stays until the new one is read. Another photo: a
    /// placeholder until then.
    private func load(_ photo: PhotoAsset, isOther: Bool) {
        path = photo.thumbnailPath ?? photo.originalPath
        // A photo whose preview is still being fetched shows as loading, not as failed.
        guard let path else { return set(isOther ? nil : image, photo.sourcePending == true ? .loading : .failed) }
        if let image = thumbnails.cachedImage(for: path) { return set(image, .loaded) }
        if isOther { set(nil, .loading) }
        guard !thumbnails.hasFailed(path) else {
            if isOther { set(nil, .failed) }
            return
        }
        thumbnails.request(path: path) { [weak self] image in
            guard let self, self.photo?.id == photo.id, self.path == path else { return }
            set(image, image == nil ? .failed : .loaded)
        }
    }

    /// The photo's own file over the thumbnail, which stands until that is read; true if it was read before. One that is not here (Lightroom's, Photos'), or
    /// whose format takes long, keeps the thumbnail.
    private func sharpen(_ photo: PhotoAsset) -> Bool {
        guard let path = photo.originalPath, photo.sourceState ?? "available" == "available",
              ["jpg", "jpeg", "png", "heic", "webp"].contains((path as NSString).pathExtension.lowercased()) else { return false }
        if let image = large.cachedImage(for: path) {
            self.path = path
            set(image, .loaded)
            return true
        }
        large.request(path: path) { [weak self] image in
            guard let self, let image, self.photo?.id == photo.id, self.photo?.originalPath == path, isLarge else { return }
            self.path = path
            set(image, .loaded)
        }
        return false
    }
}

/// One photo as a tile (C-1): the picture fills the tile edge to edge with rounded corners and the selection ring; no text under it. The badges it carries: the
/// use count top right, where it comes from top left (C-2), what is wrong with it and the capture time bottom left (C-11), and the curation marks bottom right.
public struct AssetPhotoTile: View {
    let model: AssetPhotoTileModel
    /// The icon of the app a photo is from, where that app is on this device.
    let sourceIcon: ((AssetSource) -> CGImage?)?

    public init(model: AssetPhotoTileModel, sourceIcon: ((AssetSource) -> CGImage?)? = nil) { (self.model, self.sourceIcon) = (model, sourceIcon) }

    public var body: some View {
        let badges = model.badges
        AssetTilePicture(image: model.image, hasFailed: model.loadState == .failed)
            .opacity(badges.isDimmed ? 0.45 : 1)
            .background(AssetTileColor.control)
            .clipShape(AssetTileRing.shape)
            .overlay { AssetTileRing(isSelected: model.isSelected) }
            .overlay(alignment: .topLeading) {
                if let source = badges.source { AssetSourceMark(source: source, icon: sourceIcon?(source)).assetMarkSize(16).help(source.title).padding(AssetTileRing.badgeInset) }
            }
            .overlay(alignment: .topTrailing) {
                if let count = badges.count { AssetCountMark(text: count).padding(AssetTileRing.badgeInset) }
            }
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 2) {
                    if let state = badges.state { AssetTextChip(text: state) }
                    if let time = badges.time { AssetTextChip(text: time) }
                }
                .padding(AssetTileRing.badgeInset)
            }
            .overlay(alignment: .bottomTrailing) {
                if badges.mark != nil || badges.color != nil { AssetMarkChip(symbol: badges.mark, color: badges.color).padding(AssetTileRing.badgeInset) }
            }
            .compactTextSize()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(badges.label)
            .accessibilityAddTraits(model.isSelected ? [.isImage, .isSelected] : .isImage)
            .placeAction(model.canPlace, model.place)
    }
}

/// The picture, which covers the tile: a slight mismatch of their shapes crops it. A sign on a quiet ground while it is read, and another where it cannot be.
private struct AssetTilePicture: View {
    let image: CGImage?
    let hasFailed: Bool

    var body: some View {
        Color.clear.overlay {
            if let image {
                Image(decorative: image, scale: 1).resizable().interpolation(.high).scaledToFill()
            } else {
                Rectangle().fill(.quaternary)
                    .overlay { Image(systemName: hasFailed ? "exclamationmark.triangle" : "photo.on.rectangle.angled").font(.title).foregroundStyle(.tertiary) }
            }
        }
        .clipped()
    }
}

/// The edge of a tile: a hairline, and around a selected one a ring as Photos has it, 3 pt in the accent colour, grey in a window that is not in use, with a line of
/// the panel's own colour inside it, which parts it from a picture of the same colour. It lies over the picture and under the badges.
struct AssetTileRing: View {
    static let shape = RoundedRectangle(cornerRadius: 6, style: .circular)
    static let width: CGFloat = 3, gap: CGFloat = 1
    /// The badges stay clear of the ring.
    static let badgeInset: CGFloat = 6
    let isSelected: Bool
    @Environment(\.appearsActive) private var isInUse

    var body: some View {
        if isSelected {
            ZStack {
                Self.shape.inset(by: Self.width).strokeBorder(AssetTileColor.window, lineWidth: Self.gap)
                Self.shape.strokeBorder(isInUse ? Color.accentColor : .gray, lineWidth: Self.width)
            }
        } else {
            Self.shape.strokeBorder(.primary.opacity(0.14), lineWidth: 1)
        }
    }
}

extension View {
    /// A photo or a text is placed without a drag. The Mac has ↩ and the context menu for it besides.
    func placeAction(_ isOffered: Bool, _ place: @escaping () -> Void) -> some View {
        accessibilityActions { if isOffered { Button("Place on Current Spread", action: place) } }
    }
    /// What lies in a tile grows with the text size the reader chose as far as the tile has room for it: a tile is as tall as the strip, whatever that size is.
    func compactTextSize() -> some View { dynamicTypeSize(...DynamicTypeSize.xxxLarge) }
    /// A square mark of this size, larger where text is.
    func assetMarkSize(_ side: CGFloat) -> some View { modifier(AssetMarkSize(side: side)) }
}

private struct AssetMarkSize: ViewModifier {
    @ScaledMetric private var side: CGFloat
    init(side: CGFloat) { _side = ScaledMetric(wrappedValue: side, relativeTo: .caption2) }
    func body(content: Content) -> some View { content.frame(width: side, height: side) }
}

/// A few words over a photo, white on black, cut where they are long.
private struct AssetTextChip: View {
    let text: String
    @ScaledMetric(relativeTo: .caption) private var longest: CGFloat = 96

    var body: some View {
        Text(text).font(.caption.monospacedDigit()).lineLimit(1).foregroundStyle(.white)
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(.black.opacity(0.7), in: .rect(cornerRadius: 3))
            .frame(maxWidth: longest, alignment: .leading)
    }
}

/// The marks a person curates by: a symbol in white, and the colour label's dot beside it.
struct AssetMarkChip: View {
    let symbol: String?
    let color: AssetColorLabel?
    @ScaledMetric(relativeTo: .caption2) private var glyph: CGFloat = 9
    @ScaledMetric(relativeTo: .caption2) private var height: CGFloat = 15

    var body: some View {
        HStack(spacing: 3) {
            if let symbol { Image(systemName: symbol).font(.system(size: glyph, weight: .bold)).foregroundStyle(.white) }
            if let color { Circle().fill(color.color).strokeBorder(.white.opacity(0.5), lineWidth: 0.8).assetMarkSize(7) }
        }
        .padding(.horizontal, 4).frame(height: height)
        .background(.black.opacity(0.7), in: .rect(cornerRadius: 3))
    }
}

/// The use count (C-1), in the accent colour.
private struct AssetCountMark: View {
    let text: String
    @ScaledMetric(relativeTo: .caption2) private var side: CGFloat = 16

    var body: some View {
        Text(text).font(.caption2.weight(.medium).monospacedDigit()).foregroundStyle(Color.accentColor)
            .padding(.horizontal, 4).frame(minWidth: side).frame(height: side)
            .background(AssetTileColor.control, in: .rect(cornerRadius: 3))
    }
}

/// Where an asset comes from.
public enum AssetSource: String, Sendable {
    case package, linked, lightroom, photos, other

    public init(provider: String?) { self = provider.flatMap(AssetSource.init(rawValue:)) ?? .other }

    public var title: String {
        switch self {
        case .package: "In book"
        case .linked: "Linked file"
        case .lightroom: "Lightroom Classic"
        case .photos: "Apple Photos"
        case .other: "External source"
        }
    }
}

/// One small mark (C-2): a book for the package, a chain for a linked file, and for a photo of Lightroom Classic or Apple Photos that app's own icon, or "Lr" and
/// a flower where the app is not here. It fills the frame it is given.
struct AssetSourceMark: View {
    let source: AssetSource
    let icon: CGImage?

    // Never larger than the frame, also where that is of one size.
    var body: some View { AssetSourceFace(source: source, icon: icon).compactTextSize() }
}

private struct AssetSourceFace: View {
    let source: AssetSource
    let icon: CGImage?
    @ScaledMetric(relativeTo: .caption2) private var letters: CGFloat = 8.5
    @ScaledMetric(relativeTo: .caption2) private var glyph: CGFloat = 9

    var body: some View {
        if let icon {
            Image(decorative: icon, scale: 1).resizable().interpolation(.high)
        } else {
            switch source {
            case .lightroom:
                Text(verbatim: "Lr").font(.system(size: letters, weight: .bold)).foregroundStyle(Color(red: 0.19, green: 0.66, blue: 1))
                    .frame(maxWidth: .infinity, maxHeight: .infinity).background(Color(red: 0, green: 0.12, blue: 0.21), in: .rect(cornerRadius: 3))
            case .photos: symbol("camera.macro", .white, on: Color(white: 0.23))
            case .package: symbol("book.fill", .secondary, on: AssetTileColor.control)
            case .linked: symbol("link", Color.accentColor, on: AssetTileColor.control)
            case .other: symbol("externaldrive", .secondary, on: AssetTileColor.control)
            }
        }
    }

    private func symbol(_ name: String, _ style: some ShapeStyle, on ground: Color) -> some View {
        Image(systemName: name).font(.system(size: glyph, weight: .medium)).foregroundStyle(style)
            .frame(maxWidth: .infinity, maxHeight: .infinity).background(ground, in: .rect(cornerRadius: 3))
    }
}

enum AssetTileColor {
    /// The ground of the panel.
    static var window: Color {
        #if os(macOS)
        Color(nsColor: .windowBackgroundColor)
        #else
        Color(uiColor: .systemGroupedBackground)
        #endif
    }
    /// The ground of controls.
    static var control: Color {
        #if os(macOS)
        Color(nsColor: .controlBackgroundColor)
        #else
        Color(uiColor: .systemBackground)
        #endif
    }
}

// MARK: - What a tile says of its state

/// In a word or two, as the Electron strip's label; nil for a source that is as it should be.
public func assetStateLabel(_ state: String?, isPending: Bool, problem: String? = nil, isOutOfDate: Bool = false) -> String? {
    if isPending { return "Loading" }
    if isOutOfDate, state == nil || state == "available" { return "Out of date" }
    switch state {
    case nil, "available": return nil
    case "missing": return "Missing"
    case "offline": return "Offline"
    case "denied": return "No access"
    case "unapproved": return problem == "Original on another Mac" ? "On another Mac" : "Not approved"
    default: return "Unavailable"
    }
}
