import Observation
import SwiftUI

struct Sheet: Identifiable, Equatable {
    let id: String
    var title: String, aspect: CGFloat
    var movable = true, swappable = true
}

/// The list and the drag in it. What changes with each step of the pointer (`pointer`) is apart from what the tiles read, so a drag draws only the picture under the pointer anew.
@MainActor @Observable
final class SheetListModel {
    private(set) var sheets: [Sheet] = []
    private(set) var layout = SheetListLayout(aspects: [], width: 0)
    private(set) var shown: Range<Int> = 0..<0
    var selection: String?
    var position = ScrollPosition()

    struct Drag: Equatable {
        let id: String, half: PageHalf?
        /// From the corner of the picture to where it was grabbed.
        let grab: CGSize
        /// Let go where nothing happens, the picture goes back to its place.
        var isReturning = false
    }
    private(set) var drag: Drag?
    /// In the coordinates of what is in sight, so it stays the same while the list scrolls below it.
    private(set) var pointer = CGPoint.zero
    private(set) var target: SheetDrop?
    /// Where the list is in the window.
    var origin = CGPoint.zero
    /// The pointer rests at an edge: `tick` is called for each frame.
    private(set) var isAtEdge = false

    @ObservationIgnored var onMove: (Int, Int) -> Void = { _, _ in }
    @ObservationIgnored var onSwap: (Int) -> Void = { _ in }
    @ObservationIgnored private(set) var offset: CGFloat = 0
    @ObservationIgnored private(set) var viewport = CGSize.zero
    @ObservationIgnored private var edge: (since: Date, last: Date, y: CGFloat)?
    /// When the list was asked to scroll, until it has.
    @ObservationIgnored private var asked: Date?
    /// Escape ended the drag, but the button is still down.
    @ObservationIgnored private var ignoresRest = false
    /// For the check: how long each frame at an edge took.
    @ObservationIgnored var frames: [Double] = []

    func index(of id: String?) -> Int? { sheets.firstIndex { $0.id == id } }
    var source: Int? { index(of: drag?.id) }

    func show(_ next: [Sheet]) {
        guard next != sheets else { return }
        // The sheet that is dragged may be gone, or be elsewhere.
        if drag != nil { drop(); ignoresRest = true }
        sheets = next
        place()
    }
    func resized(to size: CGSize) {
        guard size != viewport else { return }
        // The same spot of the same sheet stays at the top edge.
        let top = layout.row(at: offset).map { ($0, (offset - layout.rows[$0].y) / layout.rows[$0].height) }
        let isOther = size.width != viewport.width
        viewport = size
        place()
        if isOther, let top, offset > 0 { position.scrollTo(y: layout.rows[top.0].y + top.1 * layout.rows[top.0].height) }
    }
    func scrolled(to y: CGFloat) {
        (offset, asked) = (y, nil)
        look()
        aim()
    }
    private func place() {
        layout = SheetListLayout(aspects: sheets.map(\.aspect), width: viewport.width)
        look()
    }
    private func look() {
        let next = layout.rows(from: offset, to: offset + viewport.height)
        if next != shown { shown = next }
    }

    func click(at point: CGPoint) { if let row = layout.row(at: point.y) { selection = sheets[row].id } }
    func step(_ by: Int) {
        guard !sheets.isEmpty else { return }
        let next = min(max((index(of: selection) ?? (by > 0 ? -1 : sheets.count)) + by, 0), sheets.count - 1), row = layout.rows[next]
        selection = sheets[next].id
        if row.y < offset { position.scrollTo(y: row.y) } else if row.y + row.height > offset + viewport.height { position.scrollTo(y: row.y + row.height - viewport.height) }
    }

    // MARK: The drag

    func dragged(from start: CGPoint, to point: CGPoint) {
        guard !ignoresRest else { return }
        if drag == nil || drag?.isReturning == true { begin(at: CGPoint(x: start.x, y: start.y + offset)) }
        guard drag != nil else { return }
        pointer = point
        aim()
    }
    private func begin(at point: CGPoint) {
        guard let row = layout.row(at: point.y) else { return ignoresRest = true }
        let sheet = sheets[row], art = layout.rows[row].art
        let half: PageHalf? = sheet.swappable && art.contains(point) ? (point.x < art.midX ? .left : .right) : nil
        guard sheet.movable || half != nil else { return ignoresRest = true }
        drag = Drag(id: sheet.id, half: half, grab: CGSize(width: point.x - art.minX, height: point.y - art.minY))
    }
    private func aim() {
        guard let drag, !drag.isReturning, let source else { return }
        let isInside = CGRect(origin: .zero, size: viewport).contains(pointer), point = CGPoint(x: pointer.x, y: pointer.y + offset)
        let next = isInside ? layout.drop(of: source, grabbed: drag.half, at: point, movable: sheets.map(\.movable)) : nil
        if next != target { target = next }
        // Over its own picture the pages are being swapped: that must not scroll away.
        let atEdge = isInside && pull != 0 && !layout.rows[source].art.contains(point)
        if atEdge != isAtEdge { isAtEdge = atEdge; edge = nil }
    }
    /// How strongly the list is pulled up (below 0) or down, from -1 to 1.
    private var pull: CGFloat {
        let zone = min(28, viewport.height / 4)
        if pointer.y < zone { return -(zone - pointer.y) / zone }
        if viewport.height - pointer.y < zone { return (zone - (viewport.height - pointer.y)) / zone }
        return 0
    }
    func tick(_ now: Date) {
        guard isAtEdge else { return }
        guard let (since, last, y) = edge else { return edge = (now, now, offset) }
        let passed = now.timeIntervalSince(last)
        frames.append(passed)
        // Only after a short rest, and then faster and faster, so that passing by an edge does nothing.
        let ramp = min(1, max(0, (now.timeIntervalSince(since) - 0.35) / 0.4))
        let next = min(max(0, y + pull * ramp * 600 * min(0.05, passed)), max(0, layout.height - viewport.height))
        edge = (since, now, next)
        // One step at a time: SwiftUI writes every position back into `position`, and with a second one on its way it writes the two in turns for ever, and the app hangs.
        guard abs(next - offset) >= 0.5, asked.map({ now.timeIntervalSince($0) > 0.1 }) ?? true else { return }
        asked = now
        position.scrollTo(y: next)
    }

    func dropped() {
        defer { ignoresRest = false }
        guard let source, drag?.isReturning == false else { return }
        guard let target else { return goBack() }
        drop()
        switch target {
        case .swap: onSwap(source)
        case .move(let to, _): onMove(source, to)
        }
    }
    /// Escape, or the system took the pointer away.
    func cancel() -> Bool {
        guard drag != nil, drag?.isReturning == false else { return false }
        ignoresRest = true
        goBack()
        return true
    }
    func pointerLetGo() {
        if drag?.isReturning == false { goBack() }
        ignoresRest = false
    }
    private func goBack() {
        (target, isAtEdge, edge) = (nil, false, nil)
        withAnimation(.snappy(duration: 0.25)) { drag?.isReturning = true } completion: { if self.drag?.isReturning == true { self.drag = nil } }
    }
    private func drop() { (drag, target, isAtEdge, edge) = (nil, nil, false, nil) }
}
