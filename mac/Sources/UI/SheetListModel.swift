import ImageFlowBookCheck
import Observation
import SwiftUI

/// The list of sheets in the sidebar: which are in sight, which are selected, what it is scrolled to, and the drag of one. What can be done with a sheet is `SidebarModel`'s.
/// What changes with every step of the pointer (`pointer`) is read by the picture under it alone, so a drag draws no tile anew.
@MainActor @Observable
public final class SheetListModel {
    struct Sheet: Identifiable {
        let id: String
        let item: SheetItem
        /// The printed pages, and the layout or the title that names it.
        let pages: String, name: String
        let isMovable: Bool, isSwappable: Bool
        /// What VoiceOver offers for it: all that a drag can do with it alone.
        var actions: [Action] = []
        var isCover: Bool { id == ".cover" }
        var spoken: String { name.isEmpty ? pages : pages + ", " + name }
    }
    struct Action { let title: String, command: SpreadCommand }
    /// A sheet whose tile is made.
    struct Made: Identifiable {
        let sheet: Sheet, index: Int, row: SheetListLayout.Row
        /// How far above or below its place it was before the sheets were ordered anew, for a tile that is made only then.
        let slide: CGFloat
        /// Its picture is needed: it is in sight or will be soon.
        let isNear: Bool
        var id: String { sheet.id }
    }

    private(set) var sheets: [Sheet] = []
    /// What can be done with a sheet, for VoiceOver. Not looked up in `sheets`: a tile is drawn once more after its sheet is gone.
    func hint(for sheet: Sheet, at index: Int) -> String {
        let hints = [sheet.isSwappable ? "Drag a page half onto the opposite half to swap pages." : nil, sheet.isMovable ? "Drag to reorder." : nil].compactMap { $0 }
        return hints.isEmpty ? "Sheet \(index + 1) of \(sheets.count)." : hints.joined(separator: " ")
    }
    /// What the tiles say to VoiceOver, for the checks.
    public var descriptions: [String] { sheets.enumerated().flatMap { [$1.spoken, hint(for: $1, at: $0)] } }
    private(set) var layout = SheetListLayout()
    private(set) var made: [Made] = []
    /// Has the selection and the mode of the sidebar.
    private let workspace: BookWorkspace
    /// The IDs of the selected sheets.
    public var selection: Set<String> { workspace.selectedSheetIDs }
    /// The one of them that was chosen last, which the window shows or is about to.
    public var current: String? { workspace.requestedSheetID }
    /// The sheets the Book check found something on.
    public var marks: [String: BookCheckRow.Level] = [:]
    /// A rail of pictures alone.
    public var isCompact: Bool { workspace.lastSidebarMode == .compact }
    /// Keys go to the list.
    public var hasKeys = false
    var position = ScrollPosition()
    /// While the sidebar turns into its rail or back.
    public private(set) var slide: PanelSlide?
    /// What the list was before it turned: its tiles go from there to where `layout` has them.
    @ObservationIgnored private var former: Former?
    private struct Former {
        let layout: SheetListLayout, offset: CGFloat
        /// Where the list began in the sidebar.
        let top: CGFloat
    }
    /// What the full list was scrolled to as it became a rail, and the rail then: unless the user goes elsewhere in the rail, the list comes back as it was.
    @ObservationIgnored private var left: (offset: CGFloat, rail: CGFloat, current: String?)?
    /// Of what stands above the list in the sidebar that is no rail.
    @ObservationIgnored var headerHeight: CGFloat = 0

    /// Several spreads can be selected together.
    @ObservationIgnored var selectsSeveral = false
    /// This sheet was chosen, one of these that are selected now. The window requests it of the workspace.
    @ObservationIgnored var onChoose: (String, Set<String>) -> Void = { _, _ in }
    @ObservationIgnored var onMove: (Int, Int) -> Void = { _, _ in }
    @ObservationIgnored var onSwap: (Int) -> Void = { _ in }
    @ObservationIgnored var onAction: (SpreadCommand, String) -> Void = { _, _ in }
    /// A sheet is being dragged, or not any more.
    @ObservationIgnored public var onDragging: ((Bool) -> Void)?

    @ObservationIgnored private var places: [String: Int] = [:]
    /// The `current` one that the list was last brought to, or that was chosen in it: another one is scrolled to.
    @ObservationIgnored private var revealed: String?
    /// Where the list is in the sidebar, from its upper left corner.
    @ObservationIgnored public internal(set) var frame = CGRect.zero
    /// The width that the tiles share, and the height of what is in sight.
    @ObservationIgnored private(set) var viewport = CGSize.zero
    /// What a scroll bar that is always shown takes of the width.
    @ObservationIgnored private var scroller: CGFloat = 0
    /// How far the list is scrolled, or will be once it is drawn.
    @ObservationIgnored private(set) var offset: CGFloat = 0
    @ObservationIgnored private var near = 0..<0
    /// The selected sheet stays in sight while the list becomes a rail or no longer is one, in many steps, until the user scrolls.
    @ObservationIgnored private var keepsCurrent = false
    @ObservationIgnored var reducesMotion = false
    /// Every tile is made, for VoiceOver, which finds only those.
    @ObservationIgnored var makesAll = false { didSet { if makesAll != oldValue { make() } } }
    /// Where the sheets were, while they slide to their new places.
    @ObservationIgnored private var before: [String: CGFloat] = [:]

    init(workspace: BookWorkspace) { self.workspace = workspace }

    public var ids: [String] { sheets.map(\.id) }
    func index(of id: String?) -> Int? { id.flatMap { places[$0] } }
    public var currentIndex: Int? { index(of: current) }
    /// In the order of the book.
    public var selectedIDs: [String] { ids.filter(selection.contains) }
    public var isGroup: Bool { selection.count > 1 }

    // MARK: - What is shown

    /// The sheets of the book.
    func show(_ next: [Sheet]) {
        let old = sheets, last = index(of: revealed), group = isGroup
        sheets = next
        places = Dictionary(next.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        let isReordered = old.map(\.id) != next.map(\.id), known = Set(old.map(\.id))
        // Not for a new picture or a new name: they come while the user drags.
        if drag != nil, isReordered || !old.elementsEqual(next, by: { $0.isMovable == $1.isMovable && $0.isSwappable == $1.isSwappable }) { giveUp() }

        let isOther = revealed != current
        revealed = current

        // Those that move together are not slid: with others between them they would cross.
        let slides = isReordered && old.count == next.count && known == Set(next.map(\.id)) && !group && !reducesMotion
        if slides { slide(from: Dictionary(zip(old.map(\.id), layout.rows.map(\.y)), uniquingKeysWith: { first, _ in first })) } else { place() }
        if isOther || isReordered && last != currentIndex, let row = currentIndex { reveal(row) }
    }

    private func slide(from places: [String: CGFloat]) {
        before = places
        withAnimation(.easeInOut(duration: 0.3)) { place() } completion: {
            self.before = [:]
            self.make()
        }
    }

    private func place() {
        // On the way the list is as wide as the full one.
        let width = slide != nil && isCompact ? PanelMode.compactExtent - scroller : viewport.width
        let next = SheetListLayout(aspects: sheets.map(\.item.aspectRatio), width: width, isCompact: isCompact)
        if next.isCompact != layout.isCompact { keepsCurrent = true }
        if next != layout { layout = next }
        make()
    }

    /// The tiles in sight and a few around them; while sheets slide, also those that leave.
    private func make() {
        near = layout.rows(from: offset, to: offset + viewport.height, margin: 3)
        let old = Set(made.map(\.id)), all = makesAll ? layout.rows.indices : near
        var indices = Array(all)
        if let former, !makesAll {
            let seen = former.layout.rows(from: former.offset, to: former.offset + viewport.height + headerHeight, margin: 1).clamped(to: sheets.indices)
            indices = Set(indices).union(seen).sorted()
        }
        if !before.isEmpty { indices += old.compactMap { places[$0] }.filter { !all.contains($0) } }
        made = indices.map { index in
            let sheet = sheets[index], row = layout.rows[index]
            return Made(sheet: sheet, index: index, row: row, slide: old.contains(sheet.id) ? 0 : before[sheet.id].map { $0 - row.y } ?? 0, isNear: near.contains(index) || former != nil)
        }
    }

    /// The sidebar has become a rail, or is none any more.
    func modeChanged() {
        guard isCompact != layout.isCompact else { return }
        place()
        if let row = currentIndex { reveal(row) }
    }

    // MARK: - Between the list and the rail

    /// The sidebar is that far between its rail and its full form; nil once it is there. Said first when the workspace has the new mode already.
    public func slides(_ slide: PanelSlide?) {
        guard let slide else {
            (self.slide, former) = (nil, nil)
            return make()
        }
        self.slide = slide
        if isCompact != layout.isCompact { turn(width: slide.width - scroller) }
    }
    /// The list becomes the other one, scrolled so that the selected sheet, or the one in the middle if that is not in sight, stays where it is.
    private func turn(width: CGFloat) {
        let old = Former(layout: layout, offset: offset, top: frame.minY), back = former
        former = old
        frame.origin.y = isCompact ? 0 : headerHeight
        viewport = CGSize(width: width, height: max(1, viewport.height + old.top - frame.minY))
        place()
        let seen = old.layout.rows(from: old.offset, to: old.offset + viewport.height + frame.minY - old.top)
        if let back { scroll(to: back.offset) } else if !isCompact, let left, left.rail == old.offset, left.current == current { scroll(to: left.offset) } else if old.offset <= 0 { scroll(to: 0) } else if let kept = currentIndex.flatMap({ seen.contains($0) ? $0 : nil }) ?? (seen.isEmpty ? nil : (seen.lowerBound + seen.upperBound) / 2) {
            scroll(to: layout.rows[kept].middle + frame.minY - (old.layout.rows[kept].middle - old.offset + old.top))
        }
        if let row = currentIndex { reveal(row) }
        left = isCompact ? (old.offset, offset, current) : nil
        make()
    }

    /// A tile on its way, in the sidebar, and its picture's size; nil while the list is at rest.
    func spot(of index: Int) -> (frame: CGRect, art: CGSize)? {
        guard let slide, layout.rows.indices.contains(index) else { return nil }
        func place(_ layout: SheetListLayout, _ offset: CGFloat, _ top: CGFloat) -> (CGRect, CGSize) {
            let row = layout.rows[index], width = layout.isCompact ? PanelMode.compactExtent - scroller : slide.width - scroller
            return (CGRect(x: 0, y: row.y - offset + top, width: width, height: row.height), row.art.size)
        }
        let now = place(layout, offset, frame.minY)
        guard let former, former.layout.rows.count == layout.rows.count else { return now }
        let was = place(former.layout, former.offset, former.top), part = layout.isCompact ? 1 - slide.opening : slide.opening
        return (was.0.blended(with: now.0, part), CGSize(width: was.1.width.blended(with: now.1.width, part), height: was.1.height.blended(with: now.1.height, part)))
    }

    /// Whether the picture of a sheet is on show or will be soon.
    public func isNear(_ index: Int) -> Bool { viewport.height > 0 ? near.contains(index) : index < 8 }

    // MARK: - What it is scrolled to

    /// What the list needs of the height. With a scroll bar that takes its width from the sheets they can fit only beside it: then it has to stay, or it would come and go for ever.
    var height: CGFloat {
        guard scroller > 0, layout.height <= viewport.height else { return layout.height }
        let without = SheetListLayout(aspects: sheets.map(\.item.aspectRatio), width: viewport.width + scroller, isCompact: isCompact)
        return without.height > viewport.height ? viewport.height + 1 : layout.height
    }

    /// The sidebar gets another width. Said before it is laid out, so that the tiles and what the list is scrolled to are drawn for the same width.
    public func widthChanges(to width: CGFloat) { resize(to: CGSize(width: width - scroller, height: viewport.height)) }
    /// `width`: that of the tiles, which a scroll bar takes from that of the list.
    func resized(to size: CGSize, tiles width: CGFloat) {
        guard size.width > 0, size.height > 0, width > 0 else { return }
        scroller = max(0, size.width - width)
        resize(to: CGSize(width: width, height: size.height))
    }
    private func resize(to size: CGSize) {
        guard size != viewport, size.width > 0 else { return }
        let isFirst = viewport.width <= 0 || viewport.height <= 0, isOther = size.width != viewport.width
        // The same spot of the same sheet stays at the top edge.
        let top = layout.rows(from: offset, to: offset + 1).first.map { (row: $0, below: offset - layout.rows[$0].y) }
        viewport = size
        if isOther { place() } else { make() }
        guard size.height > 0 else { return }
        if isOther, !isFirst, offset > 0, let top { scroll(to: layout.rows[top.row].y + top.below) }
        if isFirst || keepsCurrent, let row = currentIndex { reveal(row) }
    }

    /// Where the view is now, whoever scrolled it.
    func scrolled(to y: CGFloat) {
        if position.isPositionedByUser { keepsCurrent = false }
        guard y != offset else { return }
        offset = y
        if layout.rows(from: offset, to: offset + viewport.height, margin: 3) != near { make() }
        aim()
    }
    /// Never within an update of the views, such as `onChange`: SwiftUI then writes this position and the one before into `position` in turns, for ever, and the app hangs.
    private func scroll(to y: CGFloat) {
        let next = min(max(0, y), max(0, height - viewport.height))
        guard next != offset else { return }
        position.scrollTo(y: next)
        scrolled(to: next)
    }

    /// Scrolls no further than it takes to see the whole row.
    public func reveal(_ index: Int) {
        guard viewport.height > 0, layout.rows.indices.contains(index) else { return }
        let row = layout.rows[index], end = SheetListLayout.Metrics.end
        let top = index == 0 ? 0 : row.y, bottom = index == layout.rows.count - 1 ? row.bottom + end : row.bottom
        if top < offset || bottom - top > viewport.height { scroll(to: top) } else if bottom > offset + viewport.height { scroll(to: bottom - viewport.height) }
    }
    private func isInSight(_ index: Int) -> Bool { layout.rows(from: offset, to: offset + viewport.height).contains(index) }
    /// Whether the one sheet that is selected is scrolled out of the list.
    public var isCurrentOutOfSight: Bool { !isGroup && currentIndex.map { !isInSight($0) } == true }
    /// The picture of a sheet as the list is scrolled, from the upper left corner of the sidebar.
    public func art(of index: Int) -> CGRect? { layout.rows.indices.contains(index) ? layout.rows[index].art.offsetBy(dx: frame.minX, dy: frame.minY - offset) : nil }
    /// `point`: from the upper left corner of the sidebar.
    public func row(at point: CGPoint) -> Int? { frame.contains(point) ? layout.row(at: point.y - frame.minY + offset) : nil }

    // MARK: - What is selected

    /// What a click does to the selection.
    public enum Click { case only, toggles, extends }
    /// The sheet that ⇧ keeps while the selection grows and shrinks from it, and the one it reaches to.
    @ObservationIgnored private var reach: (from: String, to: String)?

    private func choose(_ ids: Set<String>, _ index: Int) {
        revealed = sheets[index].id
        onChoose(sheets[index].id, ids)
    }
    /// The cover is no spread: it is selected alone.
    private func withoutCover(_ ids: Set<String>) -> Set<String> { ids.count > 1 ? ids.filter { $0 != ".cover" } : ids }

    public func click(_ index: Int, _ click: Click = .only) {
        guard sheets.indices.contains(index) else { return }
        let id = sheets[index].id
        switch selectsSeveral ? click : .only {
        case .only:
            reach = (id, id)
            choose([id], index)
        case .toggles:
            let next = withoutCover(selection.symmetricDifference([id]))
            guard !next.isEmpty, next != selection else { return }
            reach = (id, id)
            // Without the one that was on show the nearest of the others is.
            let from = next.contains(id) ? index : currentIndex.flatMap { next.contains(sheets[$0].id) ? $0 : nil } ?? nearest(to: index, of: next)
            choose(next, from)
        case .extends:
            extend(from: reach.flatMap { selection.contains($0.from) ? places[$0.from] : nil } ?? currentIndex ?? index, to: index)
        }
    }
    private func nearest(to index: Int, of ids: Set<String>) -> Int { ids.compactMap { places[$0] }.min { (abs($0 - index), $0) < (abs($1 - index), $1) } ?? index }

    private func extend(from: Int, to: Int) {
        let next = withoutCover(Set(sheets[min(from, to)...max(from, to)].map(\.id)))
        reach = (sheets[from].id, sheets[to].id)
        choose(next, nearest(to: to, of: next))
    }

    /// Arrows, Home and End.
    public func move(_ move: AssetListing.Move, extending: Bool = false) {
        guard !sheets.isEmpty else { return }
        if extending, selectsSeveral {
            // Whatever else was chosen since begins anew.
            let known = reach.flatMap { one in places[one.from].flatMap { from in places[one.to].map { (from: from, to: $0) } } }
                .flatMap { withoutCover(Set(sheets[min($0.from, $0.to)...max($0.from, $0.to)].map(\.id))) == selection ? $0 : nil }
            guard let next = AssetListing.moved(move, extending: true, in: sheets.count, selected: sheets.indices.filter { selection.contains(sheets[$0].id) }, reach: known) else { return }
            extend(from: next.from, to: next.to)
        } else {
            let last = sheets.count - 1, next: Int = switch move {
            case .first: 0
            case .last: last
            case .by(let step): currentIndex.map { min(last, max(0, $0 + step)) } ?? (step > 0 ? 0 : last)
            }
            guard next != currentIndex else { return }
            click(next)
        }
        if let row = currentIndex { reveal(row) }
    }
    /// How many sheets Page Up and Page Down go.
    public var page: Int { max(1, layout.rows(from: offset, to: offset + viewport.height).count - 1) }

    public func selectAll() {
        let all = Set(ids.filter { $0 != ".cover" })
        guard selectsSeveral, !all.isEmpty else { return }
        // The sheet on show stays.
        choose(all, current.map(all.contains) == true ? currentIndex! : sheets.firstIndex { !$0.isCover }!)
    }
    /// A sheet that something else than the list chose is meant alone: of several selected ones, the one on show stays.
    public func selectCurrentOnly() {
        guard isGroup, let row = currentIndex else { return }
        click(row)
        reveal(row)
    }
    /// A right click: the sheet is selected, unless it is one of those that are.
    func pick(_ index: Int) {
        guard sheets.indices.contains(index) else { return }
        if !selection.contains(sheets[index].id) {
            click(index)
            reveal(index)
        } else if current != sheets[index].id { choose(selection, index) }
    }

    /// Whether a sheet can go there: none that has to stay is in the way.
    func canMove(from source: Int, to target: Int) -> Bool {
        guard sheets.indices.contains(source), sheets.indices.contains(target), source != target else { return false }
        return sheets[min(source, target)...max(source, target)].allSatisfy(\.isMovable)
    }

    // MARK: - The drag

    struct Drag: Equatable {
        let id: String, half: PageHalf?
        /// From the corner of the picture to where it was grabbed.
        let grab: CGSize
        /// Let go where nothing happens, the picture goes back to its place.
        var isReturning = false
    }
    private(set) var drag: Drag? {
        didSet {
            let (was, now) = (oldValue?.isReturning == false, drag?.isReturning == false)
            if was != now { onDragging?(now) }
        }
    }
    /// From the upper left corner of the list, so it stays the same while the sheets scroll below it.
    private(set) var pointer = CGPoint.zero
    private(set) var target: SheetDrop?
    /// The pointer rests at an edge: `tick` is called for each frame.
    private(set) var isAtEdge = false
    @ObservationIgnored private var edge: (since: Date, last: Date, y: CGFloat)?
    /// The drag is over, but the button is still down.
    @ObservationIgnored private var ignoresRest = false

    private var isInside: Bool { CGRect(origin: .zero, size: CGSize(width: viewport.width + scroller, height: viewport.height)).contains(pointer) }

    /// Where the picture is drawn: with the pointer, but whole. nil once there is none.
    var dragged: (sheet: Sheet, frame: CGRect, half: PageHalf?, isInside: Bool)? {
        guard let drag, let source = places[drag.id] else { return nil }
        let art = layout.rows[source].art.offsetBy(dx: 0, dy: -offset)
        // Over its own sheet the page that was grabbed, as it can only change places there; anywhere else the sheet.
        let half = art.contains(pointer) ? drag.half : nil
        if drag.isReturning { return (sheets[source], art, half, true) }
        let width = half == nil ? art.width : art.width / 2, left = half == .right ? width : 0
        func within(_ place: CGFloat, _ size: CGFloat, _ room: CGFloat) -> CGFloat { max(4, min(place, room - size - 4)) }
        let place = CGPoint(x: within(pointer.x - drag.grab.width + left, width, viewport.width) - left, y: within(pointer.y - drag.grab.height, art.height, viewport.height))
        return (sheets[source], CGRect(origin: place, size: art.size), half, isInside)
    }

    /// The pointer went down at `start` and is now at `point`.
    func dragged(from start: CGPoint, to point: CGPoint) {
        guard !ignoresRest else { return }
        if drag?.isReturning != false { begin(at: CGPoint(x: start.x, y: start.y + offset)) }
        guard drag != nil else { return }
        pointer = point
        aim()
    }
    private func begin(at point: CGPoint) {
        // Several sheets are not dragged together.
        guard let row = layout.row(at: point.y), !(isGroup && selection.contains(sheets[row].id)) else { return ignoresRest = true }
        let sheet = sheets[row], art = layout.rows[row].art
        let half: PageHalf? = sheet.isSwappable && art.contains(point) ? (point.x < art.midX ? .left : .right) : nil
        guard sheet.isMovable || half != nil else { return ignoresRest = true }
        drag = Drag(id: sheet.id, half: half, grab: CGSize(width: point.x - art.minX, height: point.y - art.minY))
    }
    private func aim() {
        guard let drag, !drag.isReturning, let source = places[drag.id] else { return }
        let point = CGPoint(x: pointer.x, y: pointer.y + offset)
        let next = isInside ? layout.drop(of: source, grabbed: drag.half, at: point) { canMove(from: source, to: $0) } : nil
        if next != target { target = next }
        // Over its own picture its pages change places: that must not scroll away.
        let isAtEdge = isInside && pull != 0 && !layout.rows[source].art.contains(point)
        if isAtEdge != self.isAtEdge { (self.isAtEdge, edge) = (isAtEdge, nil) }
    }
    /// How strongly the list is pulled up (below 0) or down, from -1 to 1.
    private var pull: CGFloat {
        let zone = min(28, viewport.height / 4), below = viewport.height - pointer.y
        return pointer.y < zone ? -(zone - pointer.y) / zone : below < zone ? (zone - below) / zone : 0
    }
    func tick(_ now: Date) {
        guard isAtEdge else { return }
        guard let (since, last, y) = edge else { return edge = (now, now, offset) }
        // Only after a short rest, and then faster and faster, so that passing by an edge does nothing.
        let ramp = min(1, max(0, (now.timeIntervalSince(since) - 0.35) / 0.4))
        let next: CGFloat = min(max(0, y + pull * ramp * 600 * min(0.05, now.timeIntervalSince(last))), max(0, height - viewport.height))
        edge = (since, now, next)
        scroll(to: next)
    }

    func dropped() {
        defer { ignoresRest = false }
        guard let drag, !drag.isReturning, let source = places[drag.id] else { return }
        guard let target else { return goBack() }
        end()
        switch target {
        case .swap: onSwap(source)
        case .move(let to, _): onMove(source, to)
        }
    }
    /// Escape. Whether there was a drag to end.
    @discardableResult
    public func cancelDrag() -> Bool {
        guard drag?.isReturning == false else { return false }
        ignoresRest = true
        goBack()
        return true
    }
    /// The button is up, or the system took the pointer away.
    func letGo() {
        if drag?.isReturning == false { goBack() }
        ignoresRest = false
    }
    /// The sheets are others.
    private func giveUp() {
        if drag?.isReturning == false { ignoresRest = true }
        end()
    }
    private func goBack() {
        (target, isAtEdge, edge) = (nil, false, nil)
        withAnimation(reducesMotion ? nil : .snappy(duration: 0.25)) { drag?.isReturning = true } completion: { if self.drag?.isReturning == true { self.drag = nil } }
    }
    private func end() { (drag, target, isAtEdge, edge) = (nil, nil, false, nil) }
}
