// How a box shows its photo: its crop for each layout and how it is turned. Both change the box in place.

/// The part of a photo a box shows: its centre, and how far it is zoomed in from filling the box.
struct PhotoPlacement {
    let centerX: Double, centerY: Double, zoom: Double

    /// `setPlacement` of src/spread.ts: saves the crop for one layout. Its centre becomes the focus that layouts without a crop go by. A centred
    /// fill is what a box shows without either, so it is not saved.
    func save(in box: JObject, for layout: String) {
        let crops = box.object("crops")?.shallowCopy() ?? JObject()
        // A crop that is saved again goes to the end.
        crops[layout] = nil
        if centerX == 0.5 && centerY == 0.5 && zoom == 1 { box["focus"] = nil } else {
            let centre: [(String, JSON)] = [("centerX", .number(centerX)), ("centerY", .number(centerY))]
            crops[layout] = .record(centre + [("zoom", .number(zoom))])
            box["focus"] = .record(centre)
        }
        box["crops"] = crops.isEmpty ? nil : .object(crops)
    }
}

/// How a photo is turned: mirrored left to right first, then turned clockwise.
struct PhotoOrientation: Equatable {
    /// 0, 90, 180 or 270 degrees.
    var rotation: Int
    var isMirrored: Bool

    init(of box: JObject) {
        rotation = box.number("rotation").map { Int($0) } ?? 0
        isMirrored = box["mirror"]?.bool == true
    }

    /// Turns the photo of a box step by step until it stands this way. The focus and all crops keep the same
    /// part of the picture in view.
    func apply(to box: JObject) {
        var current = PhotoOrientation(of: box)
        if current.isMirrored != isMirrored {
            current.rotation = (360 - current.rotation) % 360
            current.isMirrored = isMirrored
            Self.moveCentres(of: box) { x, y in (1 - x, y) }
        }
        while current.rotation != rotation {
            current.rotation = (current.rotation + 90) % 360
            Self.moveCentres(of: box) { x, y in (1 - y, x) }
        }
        box["rotation"] = rotation == 0 ? nil : .number(Double(rotation))
        box["mirror"] = isMirrored ? .bool(true) : nil
    }

    /// One step from how the photo of a box stands now (`turn`): a quarter turn, or a flip.
    enum Turn: String, CaseIterable { case left, right, flipHorizontal = "flip-horizontal", flipVertical = "flip-vertical" }
    static func turn(_ box: JObject, _ by: Turn) {
        let now = PhotoOrientation(of: box), rotation: Int, isMirrored: Bool
        switch by {
        case .right: (rotation, isMirrored) = ((now.rotation + 90) % 360, now.isMirrored); moveCentres(of: box) { x, y in (1 - y, x) }
        case .left: (rotation, isMirrored) = ((now.rotation + 270) % 360, now.isMirrored); moveCentres(of: box) { x, y in (y, 1 - x) }
        case .flipHorizontal: (rotation, isMirrored) = ((360 - now.rotation) % 360, !now.isMirrored); moveCentres(of: box) { x, y in (1 - x, y) }
        case .flipVertical: (rotation, isMirrored) = ((540 - now.rotation) % 360, !now.isMirrored); moveCentres(of: box) { x, y in (x, 1 - y) }
        }
        box["rotation"] = rotation == 0 ? nil : .number(Double(rotation))
        box["mirror"] = isMirrored ? .bool(true) : nil
    }

    /// Each step rounds, so the steps cannot be made at once.
    private static func moveCentres(of box: JObject, _ move: (Double, Double) -> (Double, Double)) {
        func moved(_ value: JSON) -> JSON {
            guard let point = value.object, let x = point.number("centerX"), let y = point.number("centerY") else { return value }
            let copy = point.shallowCopy(), centre = move(x, y)
            copy["centerX"] = .number(rounded(centre.0))
            copy["centerY"] = .number(rounded(centre.1))
            return .object(copy)
        }
        if let focus = box["focus"] { box["focus"] = moved(focus) }
        if let crops = box.object("crops") { box["crops"] = .record(crops.entries.map { ($0.key, moved($0.value)) }) }
    }
    /// To four places, as `Math.round` does it: a half goes up.
    private static func rounded(_ value: Double) -> Double {
        let scaled = value * 10000, whole = scaled.rounded(.down)
        return (scaled - whole >= 0.5 ? whole + 1 : whole) / 10000
    }
}
