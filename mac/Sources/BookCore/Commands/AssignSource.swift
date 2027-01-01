/// `assign_source`: puts a photo or a text into a box, or another photo into an item of a photo set. The crops and turns of
/// what was there go; the parameters of the box stay.
struct AssignSource: OperationCommand {
    static let shape = OperationShape(OperationShape.box.fields + [
        OperationShape.required("kind", .oneOf("photo", "text")), OperationShape.required("source", .id)], rule: OperationShape.addressProblem)

    private let target: BoxAddress, content: Content, source: String
    init(_ source: BoxSource, to place: BoxPlace) throws {
        target = try BoxAddress(place)
        switch source {
        case .photo(let id): (content, self.source) = (.photo, try Check.id.take(id))
        case .text(let id): (content, self.source) = (.text, try Check.id.take(id))
        }
    }

    func run(in run: inout CommandRun) throws {
        let place = try run.locate(target.state), id = target.box, sheet = place.sheet.id
        try run.require(run.box(id, in: place), id, toAccept: content)
        try run.requireSource(content, source)
        let copy = StateCopy(place), boxes = copy.state.child("boxes"), box = boxes.object(id)
        let field = content == .photo ? "photo" : "text"
        let isAsImported = !["crops", "focus", "rotation", "mirror"].contains { box?.has($0) == true }
        if isAsImported, let held = box?.string(field), sameBytes(held, source) {
            run.leftUnchanged((content == .photo ? "Photo " : "Text ") + source + " was already in " + id + " on " + sheet.text)
            return
        }
        boxes[id] = BoxContent.box(box, holding: BoxContent(of: JObject([(field, .string(source))])))
        try copy.save(in: &run)
        run.changed("Assigned " + field + " " + source + " to " + id, [sheet], reflow: content == .text)
    }
}
