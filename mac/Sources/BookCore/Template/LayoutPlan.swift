// `planLayoutChange` of src/layouts.ts: what a layout switch does to a spread (ADR 0009 §3).

/// One of the states a spread keeps: its own, or one of its pages'.
enum StateLocation: Hashable {
    case spread, page(PageSide)
    var name: String {
        switch self {
        case .spread: return "spread"
        case .page(let side): return side.rawValue
        }
    }
    init?(name: String) {
        if name == "spread" { self = .spread } else if let side = PageSide(rawValue: name) { self = .page(side) } else { return nil }
    }
    /// The state itself; nil for a page without one.
    func state(in spread: JObject) -> JObject? {
        switch self {
        case .spread: return spread
        case .page(let side): return spread.object("pages")?.object(side.rawValue)
        }
    }
    fileprivate var described: String { self == .spread ? "the spread" : "the " + name + " page" }
}

/// What a box can hold.
enum Content: Hashable {
    case photo, text
    /// `kindOf`: nil for an empty box.
    init?(of box: JObject?) {
        if box?.string("photo")?.isEmpty == false { self = .photo } else if box?.string("text")?.isEmpty == false { self = .text } else { return nil }
    }
    var boxKind: Box.Kind { self == .photo ? .photo : .markdown }
}

/// What a layout switch did.
struct LayoutChange {
    struct Counts { var photos = 0, texts = 0
        mutating func count(_ content: Content) { if content == .photo { photos += 1 } else { texts += 1 } }
    }
    struct Move: Hashable { let label: ExactString, from: StateLocation, to: StateLocation }
    struct Place { let label: ExactString, location: StateLocation }

    var spread = JObject()
    /// Content that no layout shows any more.
    var kept = Counts()
    /// Content and values that went to another state.
    var moves: [Move] = []
    /// Content left in a state that no longer shows, and content set aside because other content took its box.
    var keptIn: [Place] = [], replaced: [Place] = []
    /// Labels of the parameters whose value the new layout does not allow, so that it shows its default.
    var fallbacks: [ExactString] = []
    /// The page that becomes blank.
    var blank: PageSide?
    /// Texts are shown, or were.
    var reflow = false

    /// `describeLayoutChange`: "Hero and Title move to the left page · Story kept on the spread".
    var summary: String {
        var parts = grouped(moves.map { Place(label: $0.label, location: $0.to) }).map { location, labels in
            list(labels) + (labels.count == 1 ? " moves to " : " move to ") + location.described
        }
        // Content kept in a state that still has a layout is counted; content left in a state no longer shown is named.
        let amounts = [(kept.photos, "photo"), (kept.texts, "text")].filter { $0.0 > 0 }.map { "\($0.0) " + $0.1 + ($0.0 == 1 ? "" : "s") }
        if keptIn.isEmpty && !amounts.isEmpty { parts.append(amounts.joined(separator: ", ") + " set aside") }
        parts += grouped(keptIn).map { location, labels in list(labels) + " kept on " + location.described }
        if let blank { parts.append(blank.rawValue + " page becomes blank") }
        parts += grouped(replaced).map { location, labels in list(labels) + " on " + location.described + " replaced" }
        parts += fallbacks.map { $0.text + " will reset" }
        return parts.joined(separator: " · ")
    }
    private func list(_ labels: [ExactString]) -> String {
        guard let last = labels.last, labels.count > 1 else { return labels.first?.text ?? "" }
        return labels.dropLast().map(\.text).joined(separator: ", ") + " and " + last.text
    }
    /// The labels of each location, in the order both first came.
    private func grouped(_ places: [Place]) -> [(StateLocation, [ExactString])] {
        unique(places.map(\.location)).map { location in (location, unique(places.filter { $0.location == location }.map(\.label))) }
    }
}

/// The items without repeats, in the order they first came.
func unique<T: Hashable>(_ items: [T]) -> [T] {
    var seen = Set<T>()
    return items.filter { seen.insert($0).inserted }
}

/// Something a layout declares that has a value in a state.
private enum Unit: Hashable {
    case parameter(ExactString), box(ExactString), set(ExactString), element(ExactString, parameter: ExactString)

    static func declared(by layout: Layout?) -> [(unit: Unit, label: String)] {
        guard let layout else { return [] }
        return layout.parameters.entries.map { (.parameter(ExactString($0.key)), $0.value.label) }
            + layout.boxes.entries.map { ($0.value.kind == .photoSet ? .set(ExactString($0.key)) : .box(ExactString($0.key)), $0.value.label) }
            + layout.elements.entries.flatMap { id, element in element.parameters.entries.map { (.element(ExactString(id), parameter: ExactString($0.key)), $0.value.label) } }
    }
    func isDeclared(by layout: Layout?) -> Bool {
        guard let layout else { return false }
        switch self {
        case .parameter(let id): return layout.parameters.has(id.text)
        case .box(let id): return layout.boxes.has(id.text)
        case .set(let id): return layout.boxes[id.text]?.kind == .photoSet
        case .element(let id, let parameter): return layout.elements[id.text]?.parameters.has(parameter.text) ?? false
        }
    }
    /// Whether a state stores a value: content for a box (an empty box is none), or a parameter's saved value.
    func hasValue(in state: JObject?) -> Bool {
        guard let state else { return false }
        switch self {
        case .parameter(let id): return state.object("params")?.has(id.text) ?? false
        case .box(let id): return Content(of: state.object("boxes")?.object(id.text)) != nil
        case .set(let id): return !PhotoSets(of: state).items(of: id.text).isEmpty
        case .element(let id, let parameter): return state.object("elements")?.object(id.text)?.object("params")?.has(parameter.text) ?? false
        }
    }
}

/// A switch replaces the layout of one or more states and gives one or more targets a new one. For each thing a target's
/// new layout declares, the value comes from the first of:
/// 1. a replaced layout that shows it, empty boxes and defaults included. A value beats an empty box or a default, the
///    selected side wins between two values, and each value goes to one target only;
/// 2. the target's own memory;
/// 3. for a page, what the spread stores while no layout shows it.
/// A value that moves leaves its state. Content the target stored for a box is set aside, a parameter's value is
/// overwritten. A page that stays visible is neither a source nor a target.
struct LayoutPlanner {
    private struct Slot: Hashable { let location: StateLocation, unit: Unit }
    private let layouts: OrderedMap<Layout>, random: RandomBytes
    /// The spread before, which stays as it is, and the copy that becomes the spread after.
    private let spread: JObject, next: JObject
    /// The layout that showed each value a target holds after the change, to tell which values are rejected only now.
    private var origin: [Slot: Layout?] = [:]
    private var displaced: [JSON] = []
    private var change = LayoutChange()

    /// Plans the change without changing `spread`.
    static func plan(_ spread: JObject, _ target: LayoutTarget, _ layouts: OrderedMap<Layout>, random: RandomBytes) throws -> LayoutChange {
        let layout = target.definition.map { layouts[$0] } ?? (target.page == nil ? nil : Layout.blankPage)
        guard let layout else { throw CommandError("LAYOUT_NOT_FOUND", "The template has no layout " + (target.definition ?? "undefined") + ".") }
        var planner = LayoutPlanner(layouts: layouts, random: random, spread: spread, next: spread.clone())
        planner.run(target, layout)
        return planner.change
    }
    private init(layouts: OrderedMap<Layout>, random: RandomBytes, spread: JObject, next: JObject) {
        self.layouts = layouts; self.random = random; self.spread = spread; self.next = next
    }

    private mutating func run(_ target: LayoutTarget, _ layout: Layout) {
        var selected = target.side
        let replaced: [StateLocation]
        var targets: [(location: StateLocation, layout: Layout?)]
        let isSplit = spread["split"]?.bool == true
        if let page = target.page {
            selected = page
            targets = [(.page(page), layout)]
            if isSplit { replaced = [.page(page)] } else {
                // Splitting: the other side gets the layout it remembers, or the blank page.
                let other = StateLocation.page(page.opposite)
                replaced = [.spread]
                targets.append((other, layoutBefore(other)))
                if other.state(in: spread)?.string("definition") == nil { change.blank = page.opposite }
            }
        } else {
            targets = [(.spread, layout)]
            replaced = isSplit ? PageSide.allCases.map { .page($0) }.filter { $0.state(in: spread) != nil } : [.spread]
        }

        let shownBefore = shown(replaced.map { ($0, layoutBefore($0)) })
        fill(targets, replacing: replaced, selected: .page(selected))
        if let page = target.page {
            state(.page(page))["definition"] = target.definition.map { .string($0) }
            next["split"] = .bool(true)
        } else {
            next["definition"] = target.definition.map { .string($0) }
            next["split"] = nil
        }
        if !displaced.isEmpty { next["displaced"] = .list((next.array("displaced")?.items ?? []) + displaced) }

        change.spread = next
        change.moves = unique(change.moves)
        report(shownBefore, shown(targets), targets: targets.map(\.location))
        reportRejected(targets)
    }

    /// A state of the new spread; a page that has none gets one.
    private func state(_ location: StateLocation) -> JObject {
        if let state = location.state(in: next) { return state }
        let state = JObject([("params", .record()), ("boxes", .record()), ("elements", .record())])
        next.child("pages")[location.name] = .object(state)
        return state
    }
    /// The layout a state showed or remembered before the change.
    private func layoutBefore(_ location: StateLocation) -> Layout? {
        let definition = location.state(in: spread)?.string("definition")
        return definition.map { layouts[$0] } ?? (location == .spread ? nil : Layout.blankPage)
    }
    /// The boxes whose content the layouts show. A box that moves between states stays the same object, so the boxes
    /// before and after can be compared.
    private func shown(_ states: [(StateLocation, Layout?)]) -> [(box: JObject, content: Content)] {
        states.flatMap { location, layout -> [(JObject, Content)] in
            guard let state = location.state(in: next) else { return [] }
            let sets = PhotoSets(of: state)
            return (state.object("boxes")?.entries ?? []).compactMap { id, box in
                guard let box = box.object, let content = Content(of: box), sets.declaration(of: id, in: layout)?.kind == content.boxKind else { return nil }
                return (box, content)
            }
        }
    }

    // MARK: Moving values

    private mutating func fill(_ targets: [(location: StateLocation, layout: Layout?)], replacing replaced: [StateLocation], selected: StateLocation) {
        var claimed = Set<Unit>()
        for (location, layout) in targets {
            for (unit, label) in Unit.declared(by: layout) {
                let slot = Slot(location: location, unit: unit)
                // 1. A replaced layout that shows it: what that shows is final, including nothing.
                let showing = claimed.contains(unit) ? [] : replaced.filter { unit.isDeclared(by: layoutBefore($0)) }
                if !showing.isEmpty {
                    claimed.insert(unit)
                    let valued = showing.filter { unit.hasValue(in: $0.state(in: next)) }
                    let sources = (valued.isEmpty ? showing : valued).sorted { a, b in a == selected && b != selected }
                    // Of two values one wins, but the items of a set go with both pages, those of the selected side first.
                    if case .set(let set) = unit {
                        origin[slot] = .some((valued.isEmpty ? showing : sources).first.flatMap(layoutBefore))
                        moveItems(of: set.text, from: valued.isEmpty ? [] : sources, to: location, label)
                    } else if let source = sources.first { move(unit, from: source, to: location, label) }
                    continue
                }
                // 2. The target's own memory. 3. What the spread stores and no layout shows.
                if location != .spread && !unit.hasValue(in: location.state(in: next)) && unit.hasValue(in: next) { move(unit, from: .spread, to: location, label) }
                else { origin[slot] = .some(layoutBefore(location)) }
            }
        }
    }

    private mutating func move(_ unit: Unit, from: StateLocation, to: StateLocation, _ label: String) {
        origin[Slot(location: to, unit: unit)] = .some(layoutBefore(from))
        if from == to { return }
        if case .set(let set) = unit { moveItems(of: set.text, from: [from], to: to, label); return }
        let source = from.state(in: next), destination = state(to)
        if unit.hasValue(in: source) { change.moves.append(.init(label: ExactString(label), from: from, to: to)) }
        switch unit {
        case .set: break
        case .box(let id):
            let boxes = destination.child("boxes")
            if let old = boxes.object(id.text), Content(of: old) != nil {
                displaced.append(.record([("from", .string(to.name)), ("box", .string(id.text)), ("state", .object(old))]))
                change.replaced.append(.init(label: ExactString(label), location: to))
            }
            let box = source?.object("boxes")?[id.text]
            source?.object("boxes")?[id.text] = nil
            boxes[id.text] = box
        case .parameter(let id):
            let value = source?.object("params")?[id.text]
            source?.object("params")?[id.text] = nil
            destination.child("params")[id.text] = value
        case .element(let id, let parameter):
            let value = source?.object("elements")?.object(id.text)?.object("params")?[parameter.text]
            if let source, value != nil { setParameter(parameter.text, of: id.text, in: source.child("elements"), to: nil) }
            setParameter(parameter.text, of: id.text, in: destination.child("elements"), to: value)
        }
    }
    /// An element is kept only while it has a saved value.
    private func setParameter(_ parameter: String, of element: String, in elements: JObject, to value: JSON?) {
        if let value { elements.child(element).child("params")[parameter] = value; return }
        guard let params = elements.object(element)?.object("params") else { return }
        params[parameter] = nil
        if params.isEmpty { elements[element] = nil }
    }

    /// The items of a set go from each source in turn, in front of those the target remembers for the set. Nothing is
    /// replaced: an item whose key the target holds already gets a new one.
    private mutating func moveItems(of set: String, from sources: [StateLocation], to: StateLocation, _ label: String) {
        let destination = state(to)
        var held = (destination.object("boxes")?.keys ?? []) + PhotoSets(of: destination).allItems
        var incoming: [String] = []
        for from in sources where from != to {
            guard let source = from.state(in: next) else { continue }
            let items = PhotoSets(of: source).items(of: set)
            if items.isEmpty { continue }
            change.moves.append(.init(label: ExactString(label), from: from, to: to))
            for item in items {
                let box = source.object("boxes")?[item]
                PhotoSetEdit.remove(item, from: source)
                let isTaken = held.contains { sameBytes($0, item) }
                let key = isTaken ? PhotoSetEdit.newKey(in: set, layouts: layouts, spread: next, taken: held, random: random) : item
                destination.child("boxes")[key] = box
                held.append(key)
                incoming.append(key)
            }
        }
        if !incoming.isEmpty { PhotoSetEdit.setItems(incoming + PhotoSets(of: destination).items(of: set), of: set, in: destination) }
    }

    // MARK: Reporting

    private mutating func report(_ before: [(box: JObject, content: Content)], _ after: [(box: JObject, content: Content)], targets: [StateLocation]) {
        change.reflow = (before + after).contains { $0.content == .text }
        for (box, content) in before where !after.contains(where: { $0.box === box }) {
            change.kept.count(content)
            // Content left in a state that no longer shows: named with where it stays, unless that state is a target.
            for (location, id, stored) in storedBoxes(next) where stored === box && !targets.contains(location) {
                // Labels of a stored box: its own in the layout, or for a set item its set's.
                let set = PhotoSets(of: location.state(in: next)).set(holding: id)
                let label = layoutBefore(location)?.boxes[set ?? id]?.label ?? set ?? id
                change.keptIn.append(.init(label: ExactString(label), location: location))
            }
        }
    }

    /// Values the new layouts reject, judged against the layout that showed them before.
    private mutating func reportRejected(_ targets: [(location: StateLocation, layout: Layout?)]) {
        for (location, layout) in targets {
            guard let state = location.state(in: next), let layout else { continue }
            func before(_ unit: Unit) -> Layout? { origin[Slot(location: location, unit: unit)] ?? layoutBefore(location) }
            func check(_ was: Parameter?, _ now: Parameter?, _ value: JSON) {
                guard let now, !now.accepts(value), was?.accepts(value) ?? true else { return }
                change.fallbacks.append(ExactString(now.label))
            }
            for (id, value) in state.object("params")?.entries ?? [] { check(before(.parameter(ExactString(id)))?.parameters[id], layout.parameters[id], value) }
            let sets = PhotoSets(of: state)
            for (id, box) in state.object("boxes")?.entries ?? [] {
                // The parameters of a set's item are declared with the set.
                let set = sets.set(holding: id), was = before(set.map { .set(ExactString($0)) } ?? .box(ExactString(id)))
                func declared(_ layout: Layout?) -> Box? { set == nil ? layout?.boxes[id] : sets.declaration(of: id, in: layout, beyondMax: true) }
                for (key, value) in box.object?.object("params")?.entries ?? [] { check(declared(was)?.parameters[key], declared(layout)?.parameters[key], value) }
            }
            for (id, element) in state.object("elements")?.entries ?? [] {
                for (key, value) in element.object?.object("params")?.entries ?? [] {
                    check(before(.element(ExactString(id), parameter: ExactString(key)))?.elements[id]?.parameters[key], layout.elements[id]?.parameters[key], value)
                }
            }
        }
        change.fallbacks = unique(change.fallbacks)
    }
}

/// `storedBoxes`: every box a spread stores, in all its states and set aside.
func storedBoxes(_ spread: JObject) -> [(location: StateLocation, box: String, state: JObject)] {
    let locations: [StateLocation] = [.spread] + PageSide.allCases.map { .page($0) }
    let inStates = locations.flatMap { location in
        (location.state(in: spread)?.object("boxes")?.entries ?? []).compactMap { id, box in box.object.map { (location, id, $0) } }
    }
    let aside = (spread.array("displaced")?.items ?? []).compactMap { item -> (StateLocation, String, JObject)? in
        guard let item = item.object, let from = item.string("from").flatMap(StateLocation.init(name:)), let box = item.string("box"), let state = item.object("state") else { return nil }
        return (from, box, state)
    }
    return inStates + aside
}
