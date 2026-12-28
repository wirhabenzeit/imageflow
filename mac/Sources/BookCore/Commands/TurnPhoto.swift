/// `turn_photo`: a quarter turn or a flip of the photo in a box, from how it stands now. The focus and the crops of every
/// layout keep the same part of the picture in view. `set_crop` says how the photo is to stand outright.
struct TurnPhoto: BookCommand {
    static let name = "turn_photo"
    static let shape = OperationShape(OperationShape.box.fields + [OperationShape.required("by", .oneOf("left", "right", "flip-horizontal", "flip-vertical"))], rule: OperationShape.addressProblem)

    private let target: BoxAddress, by: PhotoOrientation.Turn
    init(_ fields: OperationFields) throws {
        target = try BoxAddress(fields)
        guard let by = try fields.value("by").string.flatMap(PhotoOrientation.Turn.init(rawValue:)) else { throw CommandError(invalid: "The field by is no turn.") }
        self.by = by
    }

    func run(in run: inout CommandRun) throws {
        let place = try run.locate(target.state), id = target.box
        try run.require(run.box(id, in: place), id, toAccept: .photo)
        let copy = StateCopy(place)
        guard let box = copy.state.object("boxes")?.object(id), let photo = box.string("photo") else { throw CommandError("EMPTY_BOX", "Assign a photo before turning it.") }
        try run.requireSource(.photo, photo)
        PhotoOrientation.turn(box, by)
        try copy.save(in: &run)
        let how = switch by { case .left: "Turned photo of \(id) left"; case .right: "Turned photo of \(id) right"; case .flipHorizontal: "Flipped photo of \(id) horizontally"; case .flipVertical: "Flipped photo of \(id) vertically" }
        run.changed(how, [place.sheet.id])
    }
}
