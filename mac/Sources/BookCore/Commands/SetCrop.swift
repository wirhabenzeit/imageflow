/// `set_crop`: which part of its photo a box shows in the layout the state has now, and how the photo is turned. A turn
/// holds for every layout, so the crops saved for the others turn with it.
struct SetCrop: BookCommand {
    static let name = "set_crop"
    static let shape = OperationShape(OperationShape.box.fields + OperationShape.placementFields + [
        OperationShape.optional("rotation", .rotation), OperationShape.optional("mirror", .flag)], rule: OperationShape.addressProblem)

    private let target: BoxAddress, placement: PhotoPlacement
    /// nil leaves the photo as it is.
    private let rotation: Int?, mirror: Bool?
    init(_ fields: OperationFields) throws {
        target = try BoxAddress(fields)
        func number(_ key: String) throws -> Double {
            guard let number = try fields.value(key).number else { throw CommandError(invalid: "The field " + key + " is no number.") }
            return number
        }
        placement = PhotoPlacement(centerX: try number("centerX"), centerY: try number("centerY"), zoom: try number("zoom"))
        rotation = fields.has("rotation") ? Int(try number("rotation")) : nil
        mirror = fields.has("mirror") ? try fields.value("mirror").bool : nil
    }

    func run(in run: inout CommandRun) throws {
        let place = try run.locate(target.state), id = target.box
        try run.require(run.box(id, in: place), id, toAccept: .photo)
        let copy = StateCopy(place)
        guard let box = copy.state.object("boxes")?.object(id), let photo = box.string("photo") else { throw CommandError("EMPTY_BOX", "Assign a photo before setting its crop.") }
        try run.requireSource(.photo, photo)
        let before = Record(box)
        if rotation != nil || mirror != nil {
            var orientation = PhotoOrientation(of: box)
            if let rotation { orientation.rotation = rotation }
            if let mirror { orientation.isMirrored = mirror }
            orientation.apply(to: box)
        }
        placement.save(in: box, for: place.definition)
        // The order of the crops counts, as it is saved.
        if Record(box) == before { return }
        try copy.save(in: &run)
        run.changed("Updated crop of " + id, [place.sheet.id])
    }
}

extension Check {
    static let rotation = Check { value in
        if let number = value?.number, [0, 90, 180, 270].contains(number) { return nil }
        return "Invalid option: expected one of 0|90|180|270"
    }
    static let flag = Check { $0?.bool == nil ? expected("boolean", $0) : nil }
}
