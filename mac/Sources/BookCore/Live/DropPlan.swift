/// A photo or a text of the book that is dropped on a sheet.
public struct DroppedSource: Equatable, Sendable {
    public let id: ExactString, isPhoto: Bool
    public init(_ id: ExactString, isPhoto: Bool) { (self.id, self.isPhoto) = (id, isPhoto) }
}

/// Where sources that are dropped on a sheet go (`sourcePlan` of src/source-placement.ts): the first into the box it was dropped on, whatever that holds, the others
/// into empty boxes of their kind, in the order the layout declares them, and photos that are left over to the end of the first photo set with room. Dropped on a set
/// or on one of its items, all photos are added to it.
public struct DropPlan: Equatable, Sendable {
    public struct Placed: Equatable, Sendable {
        public let box: ExactString, source: DroppedSource
        /// What the layout calls the box.
        public let label: String?
    }
    public fileprivate(set) var boxes: [Placed] = []
    /// A set, and the photos it gets.
    public fileprivate(set) var set: ExactString?, photos: [ExactString] = []
    /// The set that had no room for them all: what the layout calls it, and how many photos it takes.
    public fileprivate(set) var full: Full?
    public struct Full: Equatable, Sendable { public let label: String, max: Int }
    public var count: Int { boxes.count + photos.count }

    /// What the user is told of `total` sources that were to be placed (`placementNotice` of src/source-placement.ts), without the full stop: how many found a place, or why none did.
    public func words(of total: Int, onCover: Bool) -> String {
        guard count > 0 else {
            guard let full else { return "There are no empty matching boxes " + (onCover ? "on the cover" : "in the spread") }
            return "Photo set " + full.label + " is full: it holds at most " + String(full.max) + (full.max == 1 ? " photo" : " photos")
        }
        return "Placed " + String(count) + " of " + String(total) + " assets" + (full.map { "; photo set " + $0.label + " is full" } ?? "")
    }
}

extension LiveBook {
    /// nil where the sheet shows no layout there (`page`: of a sheet shown as two pages), or `box` is none of its boxes, items or sets that take the first source.
    public func plan(dropping sources: [DroppedSource], on id: ExactString, page: PageSide?, box: ExactString?) -> DropPlan? {
        guard let sheet = sheet(id), sheet.isSplit == (page != nil), let state = sheet.state(page), let definition = state["definition"]?.text,
              let layout = (id == coverID ? context.template.coverLayouts(in: context.template.formatID) : context.template.layouts)[definition.text] else { return nil }
        let sets = PhotoSets(of: state), saved = state["boxes"]?.record
        var plan = DropPlan()
        func fill(_ set: String, _ photos: [ExactString]) {
            let room = layout.boxes[set]?.max.map { max(0, $0 - sets.items(of: set).count) } ?? .max
            if photos.count > room, let box = layout.boxes[set], let most = box.max { plan.full = .init(label: box.label, max: most) }
            if room > 0, !photos.isEmpty { (plan.set, plan.photos) = (ExactString(set), Array(photos.prefix(room))) }
        }
        /// Each into the first box of its kind that is free, `first` before all others.
        func place(_ sources: [DroppedSource], first: String?) {
            var free = layout.boxes.entries.filter { id, box in
                box.kind != .photoSet && !sameBytes(id, first ?? "") && saved?[ExactString(id)]?.record.map { $0["photo"]?.text != nil || $0["text"]?.text != nil } != true
            }
            if let first, let box = layout.boxes[first] { free.insert((first, box), at: 0) }
            for source in sources {
                guard let at = free.firstIndex(where: { $0.value.kind == (source.isPhoto ? .photo : .markdown) }) else { continue }
                let (key, box) = free.remove(at: at)
                plan.boxes.append(.init(box: ExactString(key), source: source, label: box.label))
            }
        }
        if let box {
            if let set = layout.boxes[box.text]?.kind == .photoSet ? box.text : sets.set(holding: box.text), layout.boxes[set]?.kind == .photoSet {
                guard sources.first?.isPhoto == true else { return nil }
                fill(set, sources.filter(\.isPhoto).map(\.id))
                return plan
            }
            guard let declared = layout.boxes[box.text], let first = sources.first, declared.kind == (first.isPhoto ? .photo : .markdown) else { return nil }
        }
        place(sources, first: box?.text)
        let left = sources.filter { source in source.isPhoto && !plan.boxes.contains { $0.source == source } }.map(\.id)
        let all = layout.boxes.entries.filter { $0.value.kind == .photoSet }
        if !left.isEmpty, let set = all.first(where: { id, box in box.max.map { sets.items(of: id).count < $0 } ?? true }) ?? all.first { fill(set.key, left) }
        return plan
    }
}

/// Canonical content state of a single box: the assigned photo or text together with every framing/orientation
/// property cleared by replacement (`photo`, `text`, `crops`, `focus`, `rotation`, `mirror`).
public struct BoxContentState: Equatable, Sendable {
    public let fields: [ExactString: Value]
    public static let empty = BoxContentState(fields: [:])
    public var isEmpty: Bool { fields.isEmpty }
    public var source: ExactString? { fields["photo"]?.text ?? fields["text"]?.text }

    init(box: Record?) {
        guard let box else { fields = [:]; return }
        var map: [ExactString: Value] = [:]
        for key in BoxContent.clearedKeys {
            if let value = box[key] { map[key] = value }
        }
        fields = map
    }
    init(fields: [ExactString: Value]) { self.fields = fields }
}

/// One ordered item of a photo set: its stable item box key and its canonical box content.
public struct PhotoSetItemState: Equatable, Sendable {
    public let key: ExactString
    public let content: BoxContentState
    public init(key: ExactString, content: BoxContentState) {
        self.key = key
        self.content = content
    }
}

/// Canonical layout, box content, and photo-set state of a destination sheet/page.
public struct DestinationState: Equatable, Sendable {
    public let layout: ExactString
    public let boxes: [ExactString: BoxContentState]
    public let sets: [ExactString: [PhotoSetItemState]]
}

extension LiveBook {
    private func destinationContext(on id: ExactString, page: PageSide?) -> (state: Record, definition: ExactString, layout: Layout)? {
        guard let sheet = sheet(id), sheet.isSplit == (page != nil), let state = sheet.state(page), let definition = state["definition"]?.text,
              let layout = (id == coverID ? context.template.coverLayouts(in: context.template.formatID) : context.template.layouts)[definition.text] else { return nil }
        return (state, definition, layout)
    }

    /// The photo or text in a box, and what the layout calls the box; of one that is an item of a photo set, what it calls the set.
    public func content(of box: ExactString, on id: ExactString, page: PageSide?) -> (source: ExactString?, label: String?) {
        guard let ctx = destinationContext(on: id, page: page) else { return (nil, nil) }
        let saved = ctx.state["boxes"]?.record?[box]?.record
        return (saved?["photo"]?.text ?? saved?["text"]?.text, ctx.layout.boxes[PhotoSets(of: ctx.state).set(holding: box.text) ?? box.text]?.label)
    }

    /// Canonical box content state (photo/text plus crops, focus, rotation, mirror) for a single box.
    public func boxContent(of box: ExactString, on id: ExactString, page: PageSide?) -> (layout: ExactString, content: BoxContentState)? {
        guard let ctx = destinationContext(on: id, page: page) else { return nil }
        return (ctx.definition, BoxContentState(box: ctx.state["boxes"]?.record?[box]?.record))
    }

    /// Resolves `box` to the owning photo set ID if it names a photo set or one of its item boxes.
    public func photoSetID(for box: ExactString, on id: ExactString, page: PageSide?) -> ExactString? {
        guard let ctx = destinationContext(on: id, page: page) else { return nil }
        if ctx.layout.boxes[box.text]?.kind == .photoSet { return box }
        if let owner = PhotoSets(of: ctx.state).set(holding: box.text), ctx.layout.boxes[owner]?.kind == .photoSet {
            return ExactString(owner)
        }
        return nil
    }

    /// Canonical ordered item identities and box contents for a photo set.
    public func photoSetItems(of set: ExactString, on id: ExactString, page: PageSide?) -> (layout: ExactString, items: [PhotoSetItemState])? {
        guard let ctx = destinationContext(on: id, page: page) else { return nil }
        let sets = PhotoSets(of: ctx.state), saved = ctx.state["boxes"]?.record
        let items = sets.items(of: set.text).map { key in
            let exact = ExactString(key)
            return PhotoSetItemState(key: exact, content: BoxContentState(box: saved?[exact]?.record))
        }
        return (ctx.definition, items)
    }

    /// Canonical layout, non-empty box contents, and non-empty photo sets for a whole sheet or page.
    public func destinationState(on id: ExactString, page: PageSide?) -> DestinationState? {
        guard let ctx = destinationContext(on: id, page: page) else { return nil }
        let saved = ctx.state["boxes"]?.record
        var boxes: [ExactString: BoxContentState] = [:]
        if let saved {
            for entry in saved.entries {
                let state = BoxContentState(box: entry.value.record)
                if !state.isEmpty { boxes[entry.key] = state }
            }
        }
        let photoSets = PhotoSets(of: ctx.state)
        var sets: [ExactString: [PhotoSetItemState]] = [:]
        var setNames = Set(ctx.layout.boxes.entries.filter { $0.value.kind == .photoSet }.map { ExactString($0.key) })
        if let storedSets = ctx.state["sets"]?.record {
            for entry in storedSets.entries { setNames.insert(entry.key) }
        }
        for setKey in setNames {
            let items = photoSets.items(of: setKey.text).map { key in
                let exact = ExactString(key)
                return PhotoSetItemState(key: exact, content: BoxContentState(box: saved?[exact]?.record))
            }
            if !items.isEmpty { sets[setKey] = items }
        }
        return DestinationState(layout: ctx.definition, boxes: boxes, sets: sets)
    }

    /// The photo of Apple Photos with this identifier, if the book has it.
    public func photo(cloud: String) -> ExactString? {
        photos.record.entries.first { entry in
            guard case .photos(cloud, _, _)? = entry.value.record.flatMap({ SourceLocator($0.object) }) else { return false }
            return true
        }?.key
    }
}
