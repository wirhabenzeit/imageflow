import CoreGraphics
import CoreTransferable
import Foundation
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// The tiles of the asset strip: which are in sight, which are selected, and what the strip is scrolled to. What there is to show is `AssetStripModel`'s.
@MainActor @Observable
public final class AssetTilesModel {
    /// Photos, texts and files may have the same ID.
    public struct Key: Hashable, Sendable {
        public let kind: AssetKind, id: String
        public init(_ kind: AssetKind, _ id: String) { (self.kind, self.id) = (kind, id) }
    }
    public enum Content {
        case photo(AssetPhotoTileModel)
        case text(AssetTextCardModel)
        case file(AssetFileCardModel)

        @MainActor var isSelected: Bool {
            get { switch self { case .photo(let model): model.isSelected; case .text(let model): model.isSelected; case .file(let model): model.isSelected } }
            nonmutating set {
                guard newValue != isSelected else { return }
                switch self { case .photo(let model): model.isSelected = newValue; case .text(let model): model.isSelected = newValue; case .file(let model): model.isSelected = newValue }
            }
        }
    }
    /// A tile that is made.
    public struct Shown: Identifiable {
        public let id: Key
        /// In the whole list.
        public let index: Int
        public let place: AssetTileLayout.Tile
        public let content: Content

        /// Whether the pencil of a text is there, from the upper left corner of the tile.
        @MainActor public func isPencil(at point: CGPoint) -> Bool {
            if case .text(let card) = content { card.parts.frames["edit"]?.contains(point) == true } else { false }
        }
    }
    /// What a click does to the selection.
    public enum Click { case only, toggles, extends }

    public let list: AssetStripModel
    public private(set) var layout = AssetTileLayout()
    /// The tiles in sight and those a little beyond.
    public private(set) var shown: [Shown] = []
    /// The groups with a part there, whose headings are made.
    public private(set) var shownRuns: [AssetTileLayout.Run] = []
    public private(set) var selection: Set<String> = []
    var position = ScrollPosition()

    /// The user chose tiles, or none any more, or clicked one that was chosen before.
    @ObservationIgnored public var onChoose: (() -> Void)?
    /// A tile was clicked twice.
    @ObservationIgnored public var onOpen: (() -> Void)?
    /// Any click, also beside the tiles.
    @ObservationIgnored public var onClick: (() -> Void)?
    /// What the pencil of a text does; nil for one that cannot be edited.
    @ObservationIgnored public var editor: ((TextAsset) -> (() -> Void)?)?
    @ObservationIgnored public var sourceIcon: ((AssetSource) -> CGImage?)?
    @ObservationIgnored public var fileIcon: ((FileAsset) -> CGImage?)?

    @ObservationIgnored private var assets: [AssetStripModel.Asset] = []
    @ObservationIgnored public private(set) var viewport = CGSize.zero
    @ObservationIgnored private var scroller: CGFloat = 0
    /// How far the strip is scrolled, or is to be once it is drawn.
    @ObservationIgnored public private(set) var offset: CGFloat = 0
    /// How far it was scrolled when it was last drawn.
    @ObservationIgnored public private(set) var drawnOffset: CGFloat = 0
    /// The view has yet to come to `offset`.
    @ObservationIgnored private var isUnderway = false
    /// What stays in the middle while the strip changes its size or form. It is kept until the user scrolls or the list changes, not read anew with every step: a drag
    /// there and back ends where it began, also past an end of the list.
    @ObservationIgnored private var held: Held?
    private enum Held {
        /// The whole list was in view, with nothing in its middle that the user could mean: it stays at its beginning, also when it grows past the strip.
        case start
        case centre(AssetStripCentre)
    }
    /// The strip was scrolled, or its size changed by hand. Until then its list stays at the beginning, whatever size it gets as its book opens.
    @ObservationIgnored private var isMoved = false
    /// The tile that ⇧ keeps while the selection grows and shrinks from it, and the one it reaches to.
    @ObservationIgnored private var reach: (from: String, to: String)?

    public init(_ list: AssetStripModel) { self.list = list }

    // MARK: - What is shown

    /// The list has changed, or how its tiles look.
    public func changed(_ change: AssetStripModel.Change) {
        switch change {
        case .looks:
            layOut()
            makeTiles()
        case .list, .tab:
            held = nil
            layOut()
            let listed = Set(assets.map(\.id))
            // IDs are per kind, so a tab change cannot carry a selection over.
            selection = change == .tab ? [] : selection.intersection(listed)
            // The same place of the list, unless it got shorter.
            scroll(to: offset)
        }
    }

    /// Another size of the strip. `scroller`: as `AssetTileLayout` has it.
    public func resize(to size: CGSize, scroller: CGFloat = 0) {
        guard size != viewport || scroller != self.scroller, size.width > 0, size.height > 0 else { return }
        if isMoved, held == nil { held = whatToHold() }
        (viewport, self.scroller) = (size, scroller)
        layOut()
        placeCentre()
    }

    public func setCompact(_ isCompact: Bool) {
        guard isCompact != list.isCompact else { return }
        // While the tiles still lie as they did: the compact row has others, without groups.
        holdCentre()
        // The assets are the same, so what is in the middle stays there, although the list is another one.
        let kept = held
        list.isCompact = isCompact
        held = kept
        placeCentre()
    }

    private func layOut() {
        assets = list.sections.flatMap(\.assets)
        let layout = AssetTileLayout(list.sections, height: viewport.height, scroller: scroller, isCompact: list.isCompact, isGrouped: list.isGrouped)
        if layout != self.layout { self.layout = layout }
    }

    /// How far a scroll goes until the tiles are made anew. At least as much is made on either side of what is in sight.
    private static let step: CGFloat = 300
    @ObservationIgnored private var madeAt = 0

    private func makeTiles() {
        madeAt = Int((offset / Self.step).rounded(.down))
        let from = CGFloat(madeAt - 1) * Self.step, detail = self.detail
        let made = Dictionary(uniqueKeysWithValues: shown.map { ($0.id, $0.content) })
        let span = from...(from + viewport.width + 3 * Self.step), runs = layout.runs.filter { $0.x < span.upperBound && $0.x + $0.width > span.lowerBound }
        if runs != shownRuns { shownRuns = runs }
        shown = layout.tiles(in: span).map { index in
            let asset = assets[index], key = Key(asset.kind, asset.id), isSelected = selection.contains(asset.id)
            return Shown(id: key, index: index, place: layout.tiles[index], content: content(of: asset, made[key], isSelected, detail))
        }
    }

    private func content(of asset: AssetStripModel.Asset, _ made: Content?, _ isSelected: Bool, _ detail: AssetTileDetail) -> Content {
        switch asset {
        case .photo(let photo):
            let model = if case .photo(let model) = made { model } else { AssetPhotoTileModel() }
            model.show(photo, isSelected: isSelected, detail: detail)
            return .photo(model)
        case .text(let text):
            let model = if case .text(let model) = made { model } else { AssetTextCardModel() }
            model.show(text, isSelected: isSelected, showSourceBadge: detail.showSourceBadge, onEdit: editor?(text))
            return .text(model)
        case .file(let file):
            let model = if case .file(let model) = made { model } else { AssetFileCardModel() }
            model.show(file, isSelected: isSelected, showSourceBadge: detail.showSourceBadge) { [fileIcon] in fileIcon?($0) }
            return .file(model)
        }
    }

    /// What a photo shows besides its picture: the badges that the View settings and the book's own sources decide; the time alone while grouped by day.
    private var detail: AssetTileDetail {
        let options = list.viewOptions
        return AssetTileDetail(showSourceBadge: options.showSourceIndicators && list.hasMultipleSources, showCaptureTime: options.showCaptureTime,
                               timeOnly: options.grouping == .day, isLarge: layout.tileHeight > 150, hiddenMarks: options.hiddenMarks)
    }

    /// Those of `shown` that have a part in sight.
    public var inSight: [Shown] {
        let indices = layout.tiles(in: offset...(offset + viewport.width))
        return shown.filter { indices.contains($0.index) }
    }
    /// From the upper left corner of the strip as it is scrolled.
    public func frame(of tile: AssetTileLayout.Tile) -> CGRect { CGRect(x: tile.x - offset, y: layout.top, width: tile.width, height: layout.tileHeight) }
    /// `point`: from the upper left corner of the strip as it is scrolled.
    public func asset(at point: CGPoint) -> AssetStripModel.Asset? { layout.tile(at: CGPoint(x: point.x + offset, y: point.y)).map { assets[$0] } }
    public func shows(_ id: String) -> Bool { index(of: id) != nil }
    private func index(of id: String) -> Int? { assets.firstIndex { $0.id == id } }

    // MARK: - What it is scrolled to

    /// Where the view is now, whoever scrolled it.
    func scrolled(to x: CGFloat) {
        drawnOffset = x
        // What the view reports on its way to a place that it was given is no scroll of the user's. Anything else is, also what SwiftUI does not call so, as of the scroller.
        if position.isPositionedByUser || !isUnderway { move(to: x) } else if abs(x - offset) <= 1 { isUnderway = false }
    }
    /// The user began to scroll.
    func isScrolled() { move(to: drawnOffset) }

    private func move(to x: CGFloat) {
        isUnderway = false
        guard x != offset else { return }
        if abs(x - offset) > 0.5 { (isMoved, held) = (true, nil) }
        offset = x
        if Int((x / Self.step).rounded(.down)) != madeAt { makeTiles() }
    }

    /// A turn of the wheel beside the tiles.
    public func scroll(by distance: CGFloat) {
        (isMoved, held) = (true, nil)
        scroll(to: offset + distance)
    }

    private func scroll(to x: CGFloat) {
        offset = min(layout.farthest(in: viewport.width), max(0, x))
        isUnderway = abs(offset - drawnOffset) > 1
        position.scrollTo(x: offset)
        makeTiles()
    }

    private func reveal(_ index: Int, inMiddle: Bool = false) {
        let tile = layout.tiles[index], seen = offset...(offset + viewport.width)
        if inMiddle { scroll(by: tile.x + tile.width / 2 - viewport.width / 2 - offset) }
        else if tile.x < seen.lowerBound { scroll(by: tile.x - seen.lowerBound) }
        else if tile.span.upperBound > seen.upperBound { scroll(by: min(tile.span.upperBound - seen.upperBound, tile.x - seen.lowerBound)) }
    }

    /// The user changes the strip's size or form: what is in the middle now is to stay there.
    public func holdCentre() {
        guard !assets.isEmpty else { return }
        isMoved = true
        if held == nil { held = whatToHold() }
    }
    private func whatToHold() -> Held? { layout.farthest(in: viewport.width) <= 0.5 ? .start : centre.map(Held.centre) }

    private var centre: AssetStripCentre? {
        let tiles = layout.tiles(in: offset...(offset + viewport.width)).map { (id: assets[$0].id, span: layout.tiles[$0].span) }
        return AssetStripCentre(at: offset + viewport.width / 2, of: tiles)
    }
    /// The asset in the middle of what is shown, for checks.
    public var centreID: String? { centre?.id }

    /// Scrolls what is held back into the middle, now that the tiles have their new places.
    private func placeCentre() {
        guard case .centre(let centre) = held, let index = index(of: centre.id) else { return scroll(to: offset) }
        scroll(to: centre.offset(tile: layout.tiles[index].span, viewport: viewport.width, content: layout.width))
    }

    // MARK: - What is selected

    /// In the order of the list.
    public var selected: [AssetStripModel.Asset] { selection.isEmpty ? [] : assets.filter { selection.contains($0.id) } }
    var selectedKeys: [Key] { selected.map { Key($0.kind, $0.id) } }

    /// Selects those of the list with these IDs, and brings the first into view.
    public func select(_ ids: Set<String>) {
        mark(Set(assets.lazy.map(\.id).filter(ids.contains)))
        if let first = assets.firstIndex(where: { selection.contains($0.id) }) { reveal(first) }
    }

    private func mark(_ ids: Set<String>) {
        guard ids != selection else { return }
        selection = ids
        for tile in shown { tile.content.isSelected = ids.contains(tile.id.id) }
    }

    public func selectAll() {
        guard !assets.isEmpty else { return }
        mark(Set(assets.map(\.id)))
        onChoose?()
    }

    /// As a click on the heading of a group does.
    public func selectSection(_ section: Int) {
        guard list.sections.indices.contains(section) else { return }
        mark(Set(list.sections[section].assets.map(\.id)))
        onChoose?()
    }

    public func click(_ id: String, _ click: Click = .only) {
        onClick?()
        guard let index = index(of: id) else { return }
        switch click {
        case .only:
            mark([id])
            reach = (id, id)
        case .toggles:
            mark(selection.symmetricDifference([id]))
            reach = (id, id)
        case .extends:
            let from = reach.flatMap { selection.contains($0.from) ? self.index(of: $0.from) : nil } ?? assets.firstIndex { selection.contains($0.id) } ?? index
            select(from: from, to: index)
        }
        onChoose?()
    }
    public func clickBeside() {
        onClick?()
        guard !selection.isEmpty else { return }
        mark([])
        onChoose?()
    }

    /// Arrows, Home and End.
    public func move(_ move: AssetListing.Move, extending: Bool) {
        // Whatever else was chosen since begins anew.
        let known = reach.flatMap { one in index(of: one.from).flatMap { from in index(of: one.to).map { (from: from, to: $0) } } }
            .flatMap { one in Set(assets[min(one.from, one.to)...max(one.from, one.to)].map(\.id)) == selection ? one : nil }
        let selected = assets.indices.filter { selection.contains(assets[$0].id) }, before = selection
        guard let next = AssetListing.moved(move, extending: extending, in: assets.count, selected: selected, reach: known) else { return }
        select(from: next.from, to: next.to)
        guard selection != before else { return }
        reveal(next.to, inMiddle: true)
        onChoose?()
    }
    private func select(from: Int, to: Int) {
        mark(Set(assets[min(from, to)...max(from, to)].map(\.id)))
        reach = (assets[from].id, assets[to].id)
    }

    /// What goes along when this tile is dragged, the selection it belongs to or it alone, as in the Finder.
    public func dragged(with key: Key) -> [Key] { selection.contains(key.id) ? selectedKeys : [key] }
}

/// A tile as it is dragged: its kind and its ID, in a type of its own, so that no text field takes it.
public struct AssetDragItem: Identifiable, Transferable {
    public static let type = "ch.wirhabenzeit.imageflow.asset"
    public let id: AssetTilesModel.Key
    public var text: String { id.kind.rawValue + ":" + id.id }

    public init(_ key: AssetTilesModel.Key) { id = key }
    public init?(text: String) {
        let parts = text.split(separator: ":", maxSplits: 1)
        guard parts.count == 2, let kind = AssetKind(rawValue: String(parts[0])) else { return nil }
        id = .init(kind, String(parts[1]))
    }

    public static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: UTType(exportedAs: type)) { Data($0.text.utf8) }
    }
}
