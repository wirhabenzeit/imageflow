// `inspectorModel` of src/inspector-model.ts: which settings a selection has.

extension LiveBook {
    /// The Inspector of a selection. One that the book does not have is no error: `place.problem` says what is wrong.
    ///
    /// `onPage`: the settings of the layout that are edited on the page itself (`Layout.settings(markedBy:)`), which are left out
    /// of its section. `photos` is asked about the photos on the sheet only.
    public func inspector(of selection: InspectorSelection, onPage: [String] = [], photos: (ExactString) -> InspectorModel.PhotoFacts? = { _ in nil }) -> InspectorModel {
        let shown = InspectedState(selection, in: self), template = context.template, book = bookSettings()
        var sections: [InspectorModel.Section] = []
        func add(_ id: String, _ kind: InspectorModel.Section.Kind, _ title: String, _ items: [InspectorModel.Item], _ values: Record, _ editor: InspectorModel.Section.Editor? = nil) {
            if !items.isEmpty { sections.append(.init(id: id, kind: kind, title: title, items: items, values: values, editor: editor)) }
        }

        if let layout = shown.layout {
            // Settings that the editor of an element owns are edited there.
            let elsewhere = onPage + layout.elements.entries.flatMap { $0.value.editor?.layoutParameters ?? [] }, values = layout.parameters.resolved(shown.parameters(of: .layout))
            let items = layout.controls.items(for: layout.parameters, values) { key in elsewhere.contains { sameBytes($0, key) } ? nil : shown.address(.layout, key) }
            add("layout", shown.isCover ? .cover : .layout, shown.place.settingsTitle, items.facing(settings(facing: selection)), values)

            var marked: [InspectorModel.Item] = []
            let edited = shown.edited(by: selection, template)
            for (index, (address, parameter)) in edited.enumerated() {
                guard let declared = shown.declaration(of: address.owner) else {
                    let saved = address.sheet == nil ? parameters : shown.parameters(of: .layout)
                    marked.append(.field(.init(address, parameter, parameter.resolved(saved?[address.key]))))
                    continue
                }
                // The parameters of a box or element are one section, where the first of them comes.
                if edited[..<index].contains(where: { $0.address.owner == address.owner }) { continue }
                let keys = Set(edited.filter { $0.address.owner == address.owner }.map(\.address.key)), values = declared.parameters.resolved(shown.parameters(of: address.owner))
                add(declared.section, declared.kind, declared.label, declared.controls.items(for: declared.parameters, values, bar: declared.bar) { key in
                    keys.contains(ExactString(key)) ? shown.address(address.owner, key) : nil
                }, values)
            }
            add("marked", .marked, "On the page", marked, Record())
        }

        sections += book.sections
        if case .element(let id) = selection.owner, let layout = shown.layout, let element = layout.elements[id.text], let editor = element.editor {
            let own = element.parameters.resolved(shown.parameters(of: selection.owner)), ofLayout = layout.parameters.resolved(shown.parameters(of: .layout))
            // Of a key that is in both, the element's value counts.
            var values = Record()
            for key in editor.layoutParameters.map(ExactString.init) { if let value = ofLayout[key] { values.set(key, value) } }
            for entry in own.entries { values.set(entry.key, entry.value) }
            add("element-editor:" + id.text, .editorFallback, editor.label ?? element.label,
                element.parameters.plainItems(editor.parameters, own) { shown.address(selection.owner, $0.text) } + layout.parameters.plainItems(editor.layoutParameters, ofLayout) { shown.address(.layout, $0.text) },
                values, .init(kind: .element, id: id.text))
        }
        return InspectorModel(place: shown.place, family: shown.family(template), sections: sections, contents: contents(of: shown, photos), formats: book.formats,
                              selectedPhoto: selectedPhoto(selection.owner, of: shown, photos))
    }
}

extension LiveBook {
    /// The settings that the other page of the selected one has now, but for those that an editor of its template owns.
    private func settings(facing selection: InspectorSelection) -> [InspectorModel.Field] {
        guard let page = selection.page else { return [] }
        let other = InspectedState(InspectorSelection(sheet: selection.sheet, page: page == .left ? .right : .left), in: self)
        guard let layout = other.layout else { return [] }
        let values = layout.parameters.resolved(other.parameters(of: .layout)), elsewhere = layout.elements.entries.flatMap { $0.value.editor?.layoutParameters ?? [] }
        return layout.controls.items(for: layout.parameters, values) { key in elsewhere.contains { sameBytes($0, key) } ? nil : other.address(.layout, key) }.visible(with: values).fields
    }
    /// The layout of a sheet or of one of its pages; nil for a blank one, or one the template does not have.
    public func layout(of sheet: ExactString, page: PageSide?) -> (id: String, layout: Layout)? {
        let shown = InspectedState(InspectorSelection(sheet: sheet, page: page), in: self)
        return shown.layout.flatMap { layout in shown.place.layout.map { ($0.text, layout) } }
    }
    /// A layout as the template declares it.
    public func layout(_ id: String) -> Layout? { context.template.layouts[id] }
    /// The sites that the template's pages may ask for (ADR 0006).
    public var declaredSites: [String] { context.template.network }
}

/// The state that is selected: a spread, one of its pages or the cover, with its layout.
struct InspectedState {
    let place: InspectorModel.Place
    /// nil if the place has a problem.
    let layout: Layout?
    let state: Record
    let sets: PhotoSets
    var isCover: Bool { place.isCover }

    init(_ selection: InspectorSelection, in book: LiveBook) {
        let isCover = selection.sheet == coverID, sheet = book.sheet(selection.sheet), page = isCover ? nil : selection.page, isSplit = sheet?.isSplit == true
        let found = sheet.flatMap { isCover || $0.isSplit == (page != nil) ? $0.state(page) : nil }
        let definition = found?["definition"]?.text.flatMap { $0.text.isEmpty ? nil : $0 }, template = book.context.template
        let layout = definition.flatMap { (isCover ? template.coverLayouts(fitting: template.formatID) : template.layouts)[$0.text] }
        let problem: InspectorModel.Problem?
        if sheet == nil { problem = isCover ? .noLayout : .missingSheet }
        else if !isCover, isSplit != (page != nil) { problem = isSplit ? .pageRequired : .noSuchPage }
        else { problem = definition == nil ? .noLayout : layout == nil ? .unknownLayout : nil }
        place = .init(sheet: selection.sheet, page: page, isCover: isCover, isSplit: isSplit, layout: definition, problem: problem)
        self.layout = layout
        state = found ?? Record()
        sets = PhotoSets(of: state)
    }

    func address(_ owner: ParameterAddress.Owner, _ key: String) -> ParameterAddress { ParameterAddress(sheet: place.sheet, page: place.page, owner: owner, key: ExactString(key)) }
    /// The values saved for the layout, a box or an element.
    func parameters(of owner: ParameterAddress.Owner) -> Record? {
        switch owner {
        case .layout: return state["params"]?.record
        case .box(let id): return state["boxes"]?.record?[id]?.record?["params"]?.record
        case .element(let id): return state["elements"]?.record?[id]?.record?["params"]?.record
        }
    }

    struct Declaration { let section: String, kind: InspectorModel.Section.Kind, label: String, parameters: OrderedMap<Parameter>, controls: [ControlItem]?, bar: [String]? }
    /// What the layout declares of a box or element; nil for the layout itself.
    func declaration(of owner: ParameterAddress.Owner) -> Declaration? {
        switch owner {
        case .layout: return nil
        case .box(let id):
            return sets.declaration(of: id.text, in: layout, beyondMax: true).map { .init(section: "box:" + id.text, kind: .box, label: $0.label, parameters: $0.parameters, controls: $0.controls, bar: $0.bar) }
        case .element(let id):
            return layout?.elements[id.text].map { .init(section: "element:" + id.text, kind: .element, label: $0.label, parameters: $0.parameters, controls: $0.controls, bar: $0.bar) }
        }
    }

    /// The parameters the selection edits, each once. One that an element's editor owns is edited in that editor.
    func edited(by selection: InspectorSelection, _ template: Template) -> [(address: ParameterAddress, parameter: Parameter)] {
        var addresses: [ParameterAddress] = []
        func add(_ paths: [String]) { addresses += paths.compactMap { ParameterAddress(path: $0, sheet: place.sheet, page: place.page) } }
        switch selection.edits {
        case .only(let paths): add(paths)
        case .all(let paths):
            addresses = (declaration(of: selection.owner)?.parameters.keys ?? []).map { address(selection.owner, $0) }
            add(paths)
        }
        return unique(addresses).compactMap { address in
            let key = address.key.text, parameters: OrderedMap<Parameter>?
            if case .element(let id) = address.owner, let editor = layout?.elements[id.text]?.editor, editor.parameters.contains(where: { sameBytes($0, key) }) { return nil }
            if address.sheet == nil { parameters = template.parameters } else { parameters = address.owner == .layout ? layout?.parameters : declaration(of: address.owner)?.parameters }
            return parameters?[key].map { (address, $0) }
        }
    }

    /// The picker of the layout's family. An option is what choosing it leads to if only the tags the picker chooses by count.
    func family(_ template: Template) -> InspectorModel.Family? {
        guard !isCover, let layout, let current = place.layout?.text, let id = template.pickerFamily(of: current), let family = template.families[id] else { return nil }
        let axes = family.axes
        return .init(id: id, label: family.label, hasComponent: family.picker?.hasComponent == true, axes: axes.map { axis in
            .init(label: axis.label, tag: axis.tag, current: layout.variant[axis.tag]?.tagText, options: axis.options.entries.compactMap { value, label in
                template.variant(of: id, from: current, choosing: value, for: axis.tag, among: axes.map(\.tag)).map { .init(value: value, label: label, layout: $0) }
            })
        })
    }
}

extension Layout {
    /// `markedSettings`: the settings that are edited on the page, by what is marked there: each with the box or element it is in and the
    /// paths it edits. An element with an editor of its own opens that instead.
    public func settings(markedBy marks: [(owner: ParameterAddress.Owner, edits: [String])]) -> [String] {
        marks.filter { mark in if case .element(let id) = mark.owner { return elements[id.text]?.editor == nil } else { return true } }
            .flatMap { $0.edits.filter { !$0.utf8.contains(UInt8(ascii: ".")) } }
    }
}

private extension InspectorModel.Field {
    init(_ target: ParameterAddress, _ parameter: Parameter, _ value: Value, label: String? = nil, description: String? = nil, when: ControlCondition? = nil, bar: BarPlace? = nil) {
        self.init(target: target, parameter: parameter, label: label ?? parameter.label, description: description.flatMap { $0.isEmpty ? nil : $0 }, value: value, when: when, bar: bar)
    }
}

private extension [InspectorModel.Item] {
    /// Each with its like among `others`, the settings of the other page. What a setting is called and its default may differ: it is the same if it can have the same values.
    func facing(_ others: [InspectorModel.Field]) -> Self {
        if others.isEmpty { return self }
        return map { item in
            switch item {
            case .group(let group): return .group(.init(label: group.label, description: group.description, when: group.when, items: group.items.facing(others)))
            case .field(var field):
                field.facing = others.first { $0.target.key == field.target.key && $0.parameter.kind == field.parameter.kind }.map { .init(target: $0.target, value: $0.value) }
                return .field(field)
            }
        }
    }
}

extension Optional where Wrapped == [ControlItem] {
    /// `controlTree`: the controls as they are arranged; one for each parameter if nothing is said of it. Those without an address are left
    /// out, and so is a group that has none left.
    func items(for parameters: OrderedMap<Parameter>, _ values: Record, bar: [String]? = nil, address: (String) -> ParameterAddress?) -> [InspectorModel.Item] {
        func items(_ controls: [ControlItem]) -> [InspectorModel.Item] {
            controls.compactMap { control in
                switch control {
                case .parameter(let key, let label, let description, let when):
                    guard let parameter = parameters[key], let target = address(key) else { return nil }
                    let place = bar.map { bar in bar.firstIndex { sameBytes($0, key) }.map(InspectorModel.Field.BarPlace.row) ?? .overflow }
                    return .field(.init(target, parameter, values[target.key] ?? parameter.defaultValue, label: label, description: description, when: when, bar: place))
                case .group(let label, let description, let controls, let when):
                    let inside = items(controls)
                    return inside.isEmpty ? nil : .group(.init(label: label, description: description.flatMap { $0.isEmpty ? nil : $0 }, when: when, items: inside))
                }
            }
        }
        return items(self ?? parameters.keys.map { .parameter($0, label: nil, description: nil, when: nil) })
    }
}
extension OrderedMap where Value == Parameter {
    /// `plainFields`: a control for each of these parameters, not arranged.
    func plainItems(_ keys: [String], _ values: Record, address: (ExactString) -> ParameterAddress) -> [InspectorModel.Item] {
        unique(keys.map(ExactString.init)).compactMap { key in self[key.text].map { .field(.init(address(key), $0, values[key] ?? $0.defaultValue)) } }
    }
}
