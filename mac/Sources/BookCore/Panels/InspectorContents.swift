// What the Inspector shows beside the settings: what is on the sheet, the print formats, and the photo in the
// selected box.

extension LiveBook {
    /// `inspectorContents`: the boxes and elements of the layout, in its order. A photo set is one entry, with its photos in it.
    func contents(of shown: InspectedState, _ facts: (ExactString) -> InspectorModel.PhotoFacts?) -> [InspectorModel.Content] {
        guard let layout = shown.layout else { return [] }
        let boxes = shown.state["boxes"]?.record, sets = shown.sets
        func source(_ box: String, _ content: Content) -> ExactString? { boxes?[ExactString(box)]?.record?[ExactString(content.key)]?.text.flatMap { $0.text.isEmpty ? nil : $0 } }
        func photo(_ box: String, _ label: String, isOverLimit: Bool = false) -> InspectorModel.Content {
            let photo = source(box, .photo)
            return .init(id: box, kind: .photo, label: label, value: photo.map { name(ofPhoto: $0, facts($0)) } ?? "Empty", source: photo, items: [], isOverLimit: isOverLimit)
        }
        return layout.boxes.entries.map { id, box in
            switch box.kind {
            case .photo: return photo(id, box.label)
            case .markdown:
                let text = source(id, .text)
                return .init(id: id, kind: .markdown, label: box.label, value: text.map(fileName(ofText:)) ?? "No text", source: text, items: [], isOverLimit: false)
            case .photoSet:
                // A fixed box keeps its ID if an item has the same.
                let items = sets.items(of: id).filter { !layout.boxes.has($0) }.enumerated().map { index, item in
                    photo(item, sets.declaration(of: item, in: layout, beyondMax: true)?.label ?? item, isOverLimit: index >= box.max ?? .max)
                }
                return .init(id: id, kind: .photoSet, label: box.label, value: items.isEmpty ? "Drop photos on the set to add them" : String(items.count), source: nil, items: items, isOverLimit: false)
            }
        } + layout.elements.entries.map { id, element in
            .init(id: id, kind: .element, label: element.label, value: element.editor.map { $0.label ?? "Custom editor" } ?? "Settings", source: nil, items: [], isOverLimit: false)
        }
    }
    /// `photoName`: the title the book gave it, or else its library's, or else the name of its file.
    private func name(ofPhoto id: ExactString, _ facts: InspectorModel.PhotoFacts?) -> String {
        guard let photo = photos[id] else { return id.text }
        if let title = photo["title"].map({ $0.text?.text }) ?? facts?.title, !title.isEmpty { return title }
        let name = SourceLocator(photo.object)?.name ?? id.text
        return !name.isEmpty ? name : facts?.isPending == true ? "Loading photo…" : "Missing photo"
    }
    private func fileName(ofText id: ExactString) -> String {
        guard let text = texts.value.record?[id] else { return "Missing text" }
        if let path = text.text ?? text.record?["path"]?.text { return BookSources.readable(path.text) }
        return SourceLocator.name(text.record?["linked"]?.record?.object["name"]) ?? id.text
    }

    /// `photoInBox`
    func selectedPhoto(_ owner: ParameterAddress.Owner, of shown: InspectedState, _ facts: (ExactString) -> InspectorModel.PhotoFacts?) -> InspectorModel.SelectedPhoto? {
        guard case .box(let id) = owner, let box = shown.sets.declaration(of: id.text, in: shown.layout, beyondMax: true), box.kind == .photo else { return nil }
        let photo = shown.state["boxes"]?.record?[id]?.record?["photo"]?.text.flatMap { $0.text.isEmpty ? nil : $0 }
        return .init(box: id, label: box.label, photo: photo.map { photo in
            let entry = photos[photo], known = facts(photo), title = entry?["title"]?.text?.text ?? ""
            let caption = entry.map { $0["caption"].map { $0.text?.text ?? "" } ?? known?.caption ?? "" }
            return .init(id: photo, title: title.isEmpty ? photo.text : title, caption: caption, isPending: known?.isPending == true)
        }, printsCaption: box.hasCaptionSwitch || !context.template.declaresCaptionSwitches)
    }
}

extension InspectorModel.Formats {
    /// `formatChoices`: nil for a template with one format, unless the book names another.
    init?(_ template: Template, chosen: ExactString?) {
        let options = template.formats, missing = chosen.flatMap { options.isEmpty || $0.text.isEmpty || options.has($0.text) ? nil : $0.text }
        guard options.keys.count > 1 || missing != nil else { return nil }
        self.init(current: missing ?? template.formatID, isMissing: missing != nil, options: options)
    }
}

private extension Box { var hasCaptionSwitch: Bool { parameters.entries.contains { $0.value.showsCaption } } }
private extension Template {
    var declaresCaptionSwitches: Bool {
        (layouts.entries + coverLayouts.entries).contains { $0.value.boxes.entries.contains { $0.value.kind != .markdown && $0.value.hasCaptionSwitch } }
    }
}
