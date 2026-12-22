/// `replace_source`: one photo takes the place of another in every box, shown or not. A crop stays if both have the same
/// shape, which only their originals tell (`PhotoOriginal`); without those it is reset.
struct ReplaceSource: BookCommand {
    static let name = "replace_source"
    static let shape = OperationShape([OperationShape.required("source", .id), OperationShape.required("with", .id)])

    private let old: String, new: String
    init(_ fields: OperationFields) throws { old = try fields.text("source"); new = try fields.text("with") }

    func run(in run: inout CommandRun) throws {
        try run.requireSource(.photo, old)
        try run.requireSource(.photo, new)
        if sameBytes(old, new) { return }
        let oldID = ExactString(old), newID = ExactString(new)
        let places = run.places(of: .photo, [oldID]), before = run.originals[oldID], after = run.originals[newID]
        var isSameShape = false
        if let before, let after { isSameShape = before.hasShape(of: after) }

        // What became of the crop of each box.
        var kept: [String] = [], reset: [String] = [], none: [String] = []
        for place in places {
            for stored in place.boxes {
                let box = stored.state, hasCrop = box.has("crops") || box.has("focus")
                box["photo"] = .string(new)
                // How the box turned the photo goes with its crop.
                if !isSameShape { for key in ["rotation", "mirror", "crops", "focus"] { box[key] = nil } }
                let sheet = place.id == coverID ? "cover" : place.id.text, page = stored.location == .spread ? "" : " " + stored.location.name
                let name = sheet + page + " " + stored.box + (stored.isAside ? " (set aside)" : "")
                if !hasCrop { none.append(name) } else if isSameShape { kept.append(name) } else { reset.append(name) }
            }
            try run.save(place.sheet, asSheet: place.id)
        }

        // The caption goes along if the new photo has none, neither in the book nor by itself.
        let caption = run.book.photos[oldID]?["caption"]?.text?.text ?? "", entry = run.book.photos[newID]
        let isCaptioned = !caption.isEmpty && entry?["caption"] == nil && (after?.caption ?? "").isEmpty
        if isCaptioned, let entry { try run.save(photo: entry.setting(["caption"], .text(ExactString(caption))).object, as: newID) }
        if places.isEmpty && !isCaptioned { return }
        let resetting = "crop reset, as the shapes " + (before != nil && after != nil ? "differ" : "are not known")
        let message = Self.listed("Replaced photo " + old + " with " + new + " in " + SourcePlace.counted(places),
                                  [("crop kept", kept), (resetting, reset), ("no crop saved", none)], isCaptioned ? "; caption copied" : "")
        run.changed(message, places.map(\.id) + (isCaptioned ? run.users(of: newID) : []))
    }

    /// `listedPlaces`: `head; crop kept: one hero, two left photo1 and 3 more`, with as many names as fit into 280 characters.
    /// Each group keeps at least its count.
    private static func listed(_ head: String, _ groups: [(what: String, places: [String])], _ tail: String) -> String {
        let shown = groups.filter { !$0.places.isEmpty }
        var room = 280 - head.utf16.count - tail.utf16.count
        for group in shown {
            // Room for the "and N more" of every group, so that the names stop early enough for them.
            let more = " and \(group.places.count) more"
            room -= group.what.utf16.count + 4 + more.utf16.count
        }
        var message = head
        for (what, places) in shown {
            var names: [String] = []
            for place in places {
                let cost = place.utf16.count + (names.isEmpty ? 0 : 2)
                if cost > room { break }
                names.append(place)
                room -= cost
            }
            let more = places.count - names.count
            message += "; " + what + ": "
            if names.isEmpty { message += "\(more)" + (more == 1 ? " box" : " boxes") } else { message += names.joined(separator: ", ") + (more > 0 ? " and \(more) more" : "") }
        }
        return message + tail
    }
}

extension PhotoOriginal {
    /// Whether a crop shows the same part of both: their proportions differ by at most a hundredth.
    fileprivate func hasShape(of other: PhotoOriginal) -> Bool {
        let mine = Double(width) / Double(height), others = Double(other.width) / Double(other.height)
        return abs(mine - others) <= 0.01 * mine
    }
}
