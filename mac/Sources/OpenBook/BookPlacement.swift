import Foundation
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowEditing

/// Where on a sheet photos and texts are to go. It names the spread and the box by their IDs, never by where they are in the book, so it means the same place after the
/// book has changed, or none.
public struct PlacementDestination: Equatable, Sendable {
    /// A box, a photo set or an item of one, as the sheet shows it.
    public struct Box: Equatable, Sendable {
        public enum Kind: Equatable, Sendable { case photo, text, set }
        public let id: String, kind: Kind
        /// The page it is on, of a sheet that is shown as two pages.
        public let page: PageSide?
        public init(_ id: String, _ kind: Kind, page: PageSide? = nil) { (self.id, self.kind, self.page) = (id, kind, page) }
    }
    /// The ID of the spread, or of the cover (`coverID`).
    public let spread: String
    /// The page that is meant beside the boxes, of a sheet that is shown as two pages.
    public let half: PageSide
    /// None beside the boxes.
    public let box: Box?
    public init(spread: String, half: PageSide = .left, box: Box? = nil) { (self.spread, self.half, self.box) = (spread, half, box) }

    /// The page this is about, of a sheet that is shown as two pages.
    public func page(in book: LiveBook) -> PageSide? { book.sheet(sheet)?.isSplit == true ? box?.page ?? half : nil }
    var sheet: ExactString { ExactString(spread) }
}

extension LiveBook {
    /// What goes where; nil if nothing would. Beside the boxes the sources fill those that are empty.
    public func plan(dropping sources: [DroppedSource], at place: PlacementDestination) -> DropPlan? {
        let plan = plan(dropping: sources, on: place.sheet, page: place.page(in: self), box: place.box.map { ExactString($0.id) })
        return plan?.count ?? 0 > 0 ? plan : nil
    }
    /// Of files that are dropped on a box only the first that fits is placed; on a photo set all photos are.
    public func plan(placing sources: [DroppedSource], in place: PlacementDestination) -> DropPlan? {
        guard let box = place.box else { return nil }
        let fitting = sources.filter { $0.isPhoto == (box.kind != .text) }
        guard let first = fitting.first, let one = plan(dropping: [first], at: place) else { return nil }
        return one.set == nil ? one : plan(dropping: fitting, at: place)
    }
    /// What has to be so for `plan`, of a drop on a box, to mean the same place: the layout there, and what the box holds.
    func expectation(of plan: DropPlan, at place: PlacementDestination) -> EditRequest.Expectation? {
        let page = place.page(in: self)
        guard let layout = sheet(place.sheet)?.state(page)?["definition"]?.text else { return nil }
        let box = plan.boxes.first.map { placed in
            let held = content(of: placed.box, on: place.sheet, page: page).source
            return placed.source.isPhoto ? EditRequest.Expectation.Box(placed.box, photo: held) : .init(placed.box, text: held)
        }
        return .init(sheet: place.sheet, page: page, layout: layout, box: box)
    }
    /// Canonical layout, box content (including rotation/mirror/focus/crop), and photo-set snapshot captured when a gesture begins.
    public func destinationSnapshot(at place: PlacementDestination, sourceCount: Int = 1) -> DestinationSnapshot? {
        let page = place.page(in: self)
        if let box = place.box {
            let key = ExactString(box.id)
            if let setID = photoSetID(for: key, on: place.sheet, page: page) {
                guard let current = photoSetItems(of: setID, on: place.sheet, page: page) else { return nil }
                return DestinationSnapshot(sheet: place.sheet, page: page, scope: .photoSet(setID, layout: current.layout, items: current.items))
            }
            if sourceCount <= 1 {
                guard let current = boxContent(of: key, on: place.sheet, page: page) else { return nil }
                return DestinationSnapshot(sheet: place.sheet, page: page, scope: .box(key, layout: current.layout, content: current.content))
            }
        }
        guard let state = destinationState(on: place.sheet, page: page) else { return nil }
        return DestinationSnapshot(sheet: place.sheet, page: page, scope: .wholePage(state))
    }
    /// Why nothing goes where `expected` was taken; nil if it is as it was.
    func problem(with expected: DestinationSnapshot) -> PlacementProblem? {
        if matches(expected) { return nil }
        let isThere = switch expected.scope {
        case .wholePage: destinationState(on: expected.sheet, page: expected.page) != nil
        case .box(let key, _, _): boxContent(of: key, on: expected.sheet, page: expected.page) != nil
        case .photoSet(let setID, _, _): photoSetItems(of: setID, on: expected.sheet, page: expected.page) != nil
        }
        return isThere ? .changed : .noPlace
    }
    func matches(_ expected: DestinationSnapshot) -> Bool {
        switch expected.scope {
        case .wholePage(let state):
            return destinationState(on: expected.sheet, page: expected.page) == state
        case .box(let key, let layout, let content):
            guard let current = boxContent(of: key, on: expected.sheet, page: expected.page) else { return false }
            return current.layout == layout && current.content == content
        case .photoSet(let setID, let layout, let items):
            guard let current = photoSetItems(of: setID, on: expected.sheet, page: expected.page) else { return false }
            return current.layout == layout && current.items == items
        }
    }
}

/// Canonical layout, box content, and photo-set state captured when the user initiates a placement or move,
/// preventing concurrent changes during editor settlement or commit from being silently overwritten.
public struct DestinationSnapshot: Equatable, Sendable {
    public enum Scope: Equatable, Sendable {
        case wholePage(DestinationState)
        case box(ExactString, layout: ExactString, content: BoxContentState)
        case photoSet(ExactString, layout: ExactString, items: [PhotoSetItemState])
    }
    public let sheet: ExactString
    public let page: PageSide?
    public let scope: Scope
}

/// Something that is to be placed, worked out on one state of the book and good for that one: `BookEditing.commit` carries it out, whole and as one step of Undo, or refuses it.
public struct PlannedPlacement: Equatable, Sendable {
    public let destination: PlacementDestination
    /// The book it was planned on.
    public let revision: BookRevision
    /// What Undo calls it, and what the user is told, without the full stop.
    public let label: String
    let expected: DestinationSnapshot
    let sourceExpected: DestinationSnapshot?
    let operations: [EditOperation]
}

/// Why there is nothing to place.
public enum PlacementProblem: LocalizedError, Equatable {
    /// The book has none of the sources, or not where they were, any more.
    case sourcesGone
    /// The book has no such spread any more, or it shows no layout or box there that takes the sources.
    case noPlace
    /// The place is there, but not as it was when the gesture began: something was entered there since, if only what the page had open.
    case changed
    /// Why no box and no set has room, without the full stop.
    case noRoom(String)

    public var errorDescription: String? {
        switch self {
        case .sourcesGone: "What you wanted to place is no longer there. The book was not changed."
        case .noPlace: "There is no place for this on the spread any more. The book was not changed."
        case .changed: "Nothing was placed: the place changed just then. Try again."
        case .noRoom(let words): words + "."
        }
    }
}

/// Photos and texts of the book are placed in two steps, so that a host can show what will come of it, or ask, in between. Whatever changes the book meanwhile, sync included,
/// a placement goes where it was planned or nowhere.
extension BookEditing {
    /// Plans to place `sources`, as they are in the book once the page has entered what it had open. `expecting`: the destination captured when the gesture began
    /// (if omitted, captured before `settlePage` so concurrent changes during settlement are never overwritten). `title`: what one source that is dropped is called;
    /// without it the label counts them. nil if the page keeps what it has open, which the user has been told; throws a `PlacementProblem`.
    public func planPlacement(of sources: [DroppedSource], at destination: PlacementDestination, expecting: DestinationSnapshot? = nil,
                              title: ((DroppedSource) -> String)? = nil) async throws -> PlannedPlacement? {
        guard !sources.isEmpty else { throw PlacementProblem.sourcesGone }
        let before = try await queue.book().book
        // Never silently drop a missing source and substitute another photo into its slot.
        guard sources.allSatisfy({ before.lists($0) }) else { throw PlacementProblem.sourcesGone }
        guard let expected = expecting ?? before.destinationSnapshot(at: destination, sourceCount: sources.count) else { throw PlacementProblem.noPlace }
        if await settlePages() != nil { return nil }
        let (book, snapshot) = try await queue.book()
        if let problem = book.problem(with: expected) { throw problem }
        guard sources.allSatisfy({ book.lists($0) }) else { throw PlacementProblem.sourcesGone }
        guard let first = sources.first else { throw PlacementProblem.sourcesGone }
        let page = destination.page(in: book)
        guard let plan = book.plan(dropping: sources, on: destination.sheet, page: page, box: destination.box.map { ExactString($0.id) }) else { throw PlacementProblem.noPlace }
        let words = plan.words(of: sources.count, onCover: destination.sheet == coverID)
        guard plan.count > 0 else { throw PlacementProblem.noRoom(words) }
        let named = sources.count == 1 ? title.map { $0(first) + " placed" + (plan.boxes.first?.label.map { " in " + $0 } ?? "") } : nil
        return PlannedPlacement(destination: destination, revision: snapshot.revision, label: named ?? words, expected: expected, sourceExpected: nil,
                                operations: EditOperation.place(plan, on: destination.sheet, page: page))
    }

    /// Plans to move `source` from a box to another one, which gives what it has in return, or to the end of a photo set. As `planPlacement` otherwise.
    public func planMove(of source: DroppedSource, from box: String, on spread: String, page side: PageSide?, to destination: PlacementDestination,
                         expecting: DestinationSnapshot? = nil, title: (DroppedSource) -> String) async throws -> PlannedPlacement? {
        let from = ExactString(spread), fromDestination = PlacementDestination(spread: spread, half: side ?? .left, box: .init(box, source.isPhoto ? .photo : .text, page: side))
        let before = try await queue.book().book
        guard before.content(of: ExactString(box), on: from, page: side).source == source.id else { throw PlacementProblem.sourcesGone }
        guard let sourceExpected = before.destinationSnapshot(at: fromDestination, sourceCount: 1),
              let expected = expecting ?? before.destinationSnapshot(at: destination, sourceCount: 1) else { throw PlacementProblem.noPlace }
        if await settlePages() != nil { return nil }
        let (book, snapshot) = try await queue.book()
        guard book.matches(sourceExpected), book.content(of: ExactString(box), on: from, page: side).source == source.id else { throw PlacementProblem.sourcesGone }
        if let problem = book.problem(with: expected) { throw problem }
        guard let target = destination.box, book.sheet(destination.sheet) != nil else { throw PlacementProblem.noPlace }
        let page = destination.page(in: book), there = book.content(of: ExactString(target.id), on: destination.sheet, page: page), isSet = target.kind == .set
        let other = isSet ? nil : there.source.map { title(DroppedSource($0, isPhoto: source.isPhoto)) }
        return PlannedPlacement(destination: destination, revision: snapshot.revision,
                                label: other.map { title(source) + " and " + $0 + " swapped" } ?? title(source) + " moved to " + (there.label ?? target.id),
                                expected: expected, sourceExpected: sourceExpected,
                                operations: [.dragContent(BoxPlace(ExactString(box), of: from, page: side), to: DropPlace(BoxPlace(ExactString(target.id), of: destination.sheet, page: page), isSet: isSet))])
    }

    /// Carries out what was planned, as one step of Undo. False if it was refused, which the user has been told: the spread is gone, or something that the placement is about has
    /// changed since.
    public func commit(_ placement: PlannedPlacement) async -> Bool {
        do {
            let current = try await queue.book().book
            if let sourceExpected = placement.sourceExpected, !current.matches(sourceExpected) { throw PlacementProblem.sourcesGone }
            if let problem = current.problem(with: placement.expected) { throw problem }
        } catch {
            refuse(error.localizedDescription)
            return false
        }
        return await edit(placement.operations, label: placement.label, basedOn: placement.revision)
    }
}
