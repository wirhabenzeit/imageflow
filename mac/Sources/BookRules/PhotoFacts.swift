import Foundation
import ImageFlowBook
import ImageFlowBookCore

/// The facts the core's rules take: `{ "originals": { "<photo>": { "width": 6000, "height": 4000, "caption": "…" } } }`. Width and height are
/// in pixels, upright; `caption` is the one the photo's own source gives it, if any (`loadedPhoto` of desktop/authoring-service.ts). `null` for a photo
/// says that its original cannot be read, and then its crop does not outlive a replacement. One that is not named is not known yet.
private struct PhotoFacts: RulesInput {
    let originals: [ExactString: PhotoOriginal?]
    var data: Data {
        let photos = originals.sorted { $0.key.text < $1.key.text }.map { id, original -> (String, JSON) in
            guard let original else { return (id.text, .null) }
            let caption = original.caption.map { [("caption", JSON.string($0))] } ?? []
            return (id.text, .record([("width", .number(Double(original.width))), ("height", .number(Double(original.height)))] + caption))
        }
        return Data(JSONText.compact(Value(.record([("originals", .record(photos))]))))
    }
}

extension RulesContext {
    public init(originals: [ExactString: PhotoOriginal?]) { self.init(PhotoFacts(originals: originals)) }

    /// Empty without facts. Throws when they are not of this form, or a size is none.
    func originals() throws -> [ExactString: PhotoOriginal?] {
        if let known = (input as? PhotoFacts)?.originals {
            guard known.values.allSatisfy({ $0.map { $0.width > 0 && $0.height > 0 } ?? true }) else { throw Self.unreadable }
            return known
        }
        let facts = facts
        if facts.isEmpty { return [:] }
        guard let photos = try JSONParser.parse(facts).object?.object("originals") else { throw Self.unreadable }
        return Dictionary(uniqueKeysWithValues: try photos.entries.map { id, value in
            if value.isNull { return (ExactString(id), nil) }
            guard let photo = value.object, let width = photo.number("width").flatMap(Int.init(exactly:)), let height = photo.number("height").flatMap(Int.init(exactly:)),
                  width > 0, height > 0 else { throw Self.unreadable }
            return (ExactString(id), PhotoOriginal(width: width, height: height, caption: photo.string("caption")))
        })
    }
    private static let unreadable = CommandError("INVALID_FACTS", "What is known of the photos’ originals cannot be read.")
}
