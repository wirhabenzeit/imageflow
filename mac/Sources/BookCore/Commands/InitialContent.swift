/// What a new spread or page starts with: its layout, and values and assignments for the parameters, boxes and elements
/// of that layout.
struct InitialContent {
    static let fields = [
        OperationShape.optional("params", .parameterValues), OperationShape.optional("boxes", .records(of: box)),
        OperationShape.optional("elements", .records(of: OperationShape([OperationShape.optional("params", .parameterValues)]).check))]
    private static let box = OperationShape([
        OperationShape.optional("photo", .id), OperationShape.optional("text", .id), OperationShape.optional("params", .parameterValues),
        OperationShape.optional("crops", .records(of: OperationShape(OperationShape.placementFields).check)),
        OperationShape.optional("focus", OperationShape(OperationShape.centreFields).check)]) { box in
            let isAmbiguous = box.has("photo") && box.has("text"), isCropped = box.has("crops") || box.has("focus")
            return isAmbiguous || isCropped && !box.has("photo") ? "A box has one source, and only photos have crops or focus." : nil
        }.check

    let definition: String
    /// Each empty if it was left out.
    private let parameters: JObject, boxes: JObject, elements: JObject

    init(definition: String, _ fields: OperationFields) {
        self.definition = definition
        parameters = fields.parameterValues("params")
        boxes = fields.records("boxes") { box in
            // In the order of the operation's schema, which counts for reserved keys (`CommandRun.checked`).
            let read = JObject(), given = OperationFields(box)
            for key in ["photo", "text"] { read[key] = box[key] }
            read["params"] = .object(given.parameterValues("params"))
            if box.has("crops") { read["crops"] = .object(given.records("crops") { $0 }) }
            read["focus"] = box["focus"]
            return read
        }
        elements = fields.records("elements") { .init([("params", .object(OperationFields($0).parameterValues("params")))]) }
    }
    /// As a state of a spread.
    var state: JObject { JObject([("definition", .string(definition)), ("params", .object(parameters)), ("boxes", .object(boxes)), ("elements", .object(elements))]) }

    /// `validateInitialSpread`: whether the layout takes all of it. Returns the layout.
    func check(in run: CommandRun) throws -> Layout {
        let layout = try run.spreadLayout(definition)
        try run.check(parameters, against: layout.parameters)
        for (id, box) in boxes.entries {
            guard let box = box.object else { continue }
            let declared = try run.box(id, of: layout, definition)
            try run.check(box.object("params") ?? JObject(), against: declared.parameters)
            if let content = Content(of: box), let source = box.string(content == .photo ? "photo" : "text") {
                try run.require(declared, id, toAccept: content)
                try run.requireSource(content, source)
            }
            for crop in box.object("crops")?.keys ?? [] {
                let cropped = try run.spreadLayout(crop)
                if !sameBytes(crop, definition) && cropped.span != layout.span { throw CommandError("INCOMPATIBLE_LAYOUT", "Crop layout " + crop + " has a different page footprint.") }
                if cropped.boxes[id]?.kind != .photo { throw CommandError("BOX_TYPE_MISMATCH", "Crop layout " + crop + " has no photo box " + id + ".") }
            }
        }
        for (id, element) in elements.entries {
            guard let declared = layout.elements[id] else { throw CommandError("ELEMENT_NOT_FOUND", "Layout " + definition + " has no element " + id + ".") }
            try run.check(element.object?.object("params") ?? JObject(), against: declared.parameters)
        }
        return layout
    }
}
