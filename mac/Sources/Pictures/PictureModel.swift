import CryptoKit
import Foundation

// What the app knows of a picture that is not a file (Apple Photos, Lightroom Classic): where it is (`PictureLocator`),
// what its library said of it (`PictureFacts`, `PictureRevisions`), and what the book records (`PictureFact`, one entry
// of assets-meta.json). The forms are the book format's (src/source-locator.ts, src/asset-facts.ts) and do not change.

/// A JSON value: what a provider keeps with a fact and the fields of a newer version are carried without being read.
enum PictureJSON: Equatable, Sendable {
    case null, bool(Bool), number(Double), string(String), array([PictureJSON]), object([String: PictureJSON])

    /// From what `JSONSerialization` read.
    init(any value: Any) {
        switch value {
        case let text as String: self = .string(text)
        case let number as NSNumber: self = CFGetTypeID(number) == CFBooleanGetTypeID() ? .bool(number.boolValue) : .number(number.doubleValue)
        case let items as [Any]: self = .array(items.map(PictureJSON.init(any:)))
        case let fields as [String: Any]: self = .object(fields.mapValues(PictureJSON.init(any:)))
        default: self = .null
        }
    }

    init(parsing data: Data) throws { self.init(any: try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])) }

    /// For `JSONSerialization` to write.
    var any: Any {
        switch self {
        case .null: return NSNull()
        case .bool(let value): return value
        case .number(let value): return value == value.rounded() && abs(value) < 9e15 ? NSNumber(value: Int64(value)) : NSNumber(value: value)
        case .string(let value): return value
        case .array(let items): return items.map(\.any)
        case .object(let fields): return fields.mapValues(\.any)
        }
    }

    func data() throws -> Data { try JSONSerialization.data(withJSONObject: any, options: [.fragmentsAllowed, .sortedKeys, .withoutEscapingSlashes]) }

    var string: String? { if case .string(let value) = self { return value }; return nil }
    var number: Double? { if case .number(let value) = self { return value }; return nil }
    var object: [String: PictureJSON]? { if case .object(let value) = self { return value }; return nil }
    var array: [PictureJSON]? { if case .array(let value) = self { return value }; return nil }
    /// A whole number, as the schemas' `int()` takes one.
    var integer: Int? { number.flatMap { $0 == $0.rounded() && abs($0) < 9e15 ? Int($0) : nil } }
    subscript(key: String) -> PictureJSON? { object?[key] }
}

enum PictureHash {
    static func sha256(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
    static func sha256(_ text: String) -> String { sha256(Data(text.utf8)) }
    static func isDigest(_ text: String) -> Bool { text.utf8.count == 64 && text.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) } }
}

public enum PictureProviderKind: String, Hashable, Sendable, CaseIterable { case photos, lightroom }

/// Where a picture is, as its photos.json entry records it.
enum PictureLocator: Hashable, Sendable {
    /// `cloud` names the photo on every Mac of the library; `local` is this Mac's own identifier and never syncs.
    case photos(cloud: String, local: String? = nil, name: String? = nil)
    case lightroom(catalog: String, uuid: String, name: String? = nil)

    var provider: PictureProviderKind { if case .photos = self { return .photos }; return .lightroom }

    /// The locator of a photos.json entry, or nil for an entry that is a file or that this version cannot read.
    init?(entry: PictureJSON) {
        func name(_ value: PictureJSON?) -> String? {
            guard let text = value?.string, !text.isEmpty, text.utf16.count <= 255,
                  !text.unicodeScalars.contains(where: { $0.value < 0x20 || $0 == "/" || $0 == "\\" }) else { return nil }
            return text
        }
        if let own = entry["lightroom"], let catalog = own["catalog"]?.string, let uuid = own["uuid"]?.string,
           Self.isLightroomIdentifier(catalog), Self.isLightroomIdentifier(uuid) {
            self = .lightroom(catalog: catalog, uuid: uuid, name: name(own["name"]))
        } else if let own = entry["photos"], let cloud = own["cloud"]?.string, Self.isPhotosIdentifier(cloud) {
            self = .photos(cloud: cloud, local: own["local"]?.string.flatMap { Self.isPhotosIdentifier($0) ? $0 : nil }, name: name(own["name"]))
        } else { return nil }
    }

    /// `local`: what Photos calls it on this Mac, as far as that is known besides.
    func on(thisMac local: String?) -> PictureLocator {
        guard case .photos(let cloud, nil, let name) = self, let local, Self.isPhotosIdentifier(local) else { return self }
        return .photos(cloud: cloud, local: local, name: name)
    }

    private static func isAlphanumeric(_ byte: UInt8) -> Bool { (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte) }
    /// Hex digits and hyphens in practice: anything else is refused where it enters, so it reaches no path or log.
    static func isLightroomIdentifier(_ text: String) -> Bool {
        let bytes = Array(text.utf8)
        return (8...64).contains(bytes.count) && isAlphanumeric(bytes[0]) && bytes.allSatisfy { isAlphanumeric($0) || $0 == 45 }
    }
    static func isPhotosIdentifier(_ text: String) -> Bool {
        let bytes = Array(text.utf8), others = Set(":/+=_.-".utf8)
        return (8...200).contains(bytes.count) && isAlphanumeric(bytes[0]) && bytes.allSatisfy { isAlphanumeric($0) || others.contains($0) }
    }
}

/// Two opaque tokens of a picture: `revision` moves with every change its library records, `contentRevision` only when
/// its pixels may have changed. Both are stored in books and compared as text, so a provider writes them as Electron does.
struct PictureRevisions: Hashable, Sendable {
    var revision: String
    var contentRevision: String?
    /// What previews follow.
    var contentKey: String { contentRevision ?? revision }
    /// What a picture for print follows. The hash of Lightroom's develop settings may miss an edit, so there any change counts (docs/decisions/0011-lightroom-classic.md, "never trust a
    /// stale print render"). In Photos the content revision moves with every visual edit (0013-apple-photos.md), and the revision adds only the caption.
    func printKey(in library: PictureProviderKind) -> String { library == .lightroom ? revision : contentKey }
}

struct PictureCapture: Hashable, Sendable {
    /// Wall clock, `YYYY-MM-DDTHH:mm:ss`.
    var dateTime: String
    /// `+02:00`, or nil when it is not known.
    var offset: String?

    /// The instant, where the offset is known.
    var instant: Date? {
        guard let offset else { return nil }
        let format = ISO8601DateFormatter()
        return format.date(from: dateTime + (offset == "Z" ? "Z" : offset))
    }
}

/// What a library reports of a picture.
struct PictureFacts: Equatable, Sendable {
    var width: Int
    var height: Int
    var captured: PictureCapture?
    var latitude: Double?
    var longitude: Double?
    var cameraMake: String?
    var cameraModel: String?
    /// `title`, `caption`, `credit`, `altText`.
    var provided: [String: String] = [:]
    /// The curation marks (ADR 0014) and whatever else the provider keeps.
    var extra: [String: PictureJSON]?

    init(width: Int, height: Int) { self.width = width; self.height = height }
    var isUsable: Bool { width > 0 && height > 0 }
}

/// One entry of assets-meta.json, for a picture without a file. `digest` is the name of its preview (`PictureDigest`).
struct PictureFact: Equatable, Sendable {
    var digest: String
    var facts: PictureFacts
    var revisions: PictureRevisions?
    /// When this Mac last observed it, as JavaScript's `toISOString`.
    var verified: String
    /// Fields this version does not know: a newer version's, carried into the next fact of the same preview.
    var unknown: [String: PictureJSON] = [:]

    private static let known: Set<String> = ["digest", "width", "height", "captured", "location", "camera", "verified", "revisions", "provided", "extra"]

    init(digest: String, facts: PictureFacts, revisions: PictureRevisions?, verified: String) {
        self.digest = digest; self.facts = facts; self.revisions = revisions; self.verified = verified
    }

    init?(json: PictureJSON) {
        guard let digest = json["digest"]?.string, PictureHash.isDigest(digest), let width = json["width"]?.integer, let height = json["height"]?.integer,
              width > 0, height > 0, let verified = json["verified"]?.string else { return nil }
        var facts = PictureFacts(width: width, height: height)
        if let captured = json["captured"], let time = captured["dateTime"]?.string { facts.captured = PictureCapture(dateTime: time, offset: captured["offset"]?.string) }
        facts.latitude = json["location"]?["latitude"]?.number
        facts.longitude = json["location"]?["longitude"]?.number
        facts.cameraMake = json["camera"]?["make"]?.string
        facts.cameraModel = json["camera"]?["model"]?.string
        facts.provided = (json["provided"]?.object ?? [:]).compactMapValues(\.string)
        facts.extra = json["extra"]?.object
        let revisions = json["revisions"].flatMap { own in own["revision"]?.string.map { PictureRevisions(revision: $0, contentRevision: own["contentRevision"]?.string) } }
        self.init(digest: digest, facts: facts, revisions: revisions, verified: verified)
        unknown = (json.object ?? [:]).filter { !Self.known.contains($0.key) }
    }

    var json: PictureJSON {
        var fields = unknown
        fields["digest"] = .string(digest)
        fields["width"] = .number(Double(facts.width))
        fields["height"] = .number(Double(facts.height))
        fields["verified"] = .string(verified)
        if let captured = facts.captured { fields["captured"] = .object(["dateTime": .string(captured.dateTime), "offset": captured.offset.map(PictureJSON.string) ?? .null]) }
        if let latitude = facts.latitude, let longitude = facts.longitude { fields["location"] = .object(["latitude": .number(latitude), "longitude": .number(longitude)]) }
        let camera = [("make", facts.cameraMake), ("model", facts.cameraModel)].reduce(into: [String: PictureJSON]()) { $0[$1.0] = $1.1.map(PictureJSON.string) }
        if !camera.isEmpty { fields["camera"] = .object(camera) }
        if let revisions {
            var own: [String: PictureJSON] = ["revision": .string(revisions.revision)]
            own["contentRevision"] = revisions.contentRevision.map(PictureJSON.string)
            fields["revisions"] = .object(own)
        }
        if !facts.provided.isEmpty { fields["provided"] = .object(facts.provided.mapValues(PictureJSON.string)) }
        if let extra = facts.extra { fields["extra"] = .object(extra) }
        return .object(fields)
    }

    static func now() -> String {
        let format = ISO8601DateFormatter()
        format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return format.string(from: Date())
    }

    /// Whether the book shows something of the picture differently, its pixels aside: its size, capture data, titles or
    /// the marks its provider declares. Any other key of `extra` moves nothing on screen.
    func showsDifferently(from before: PictureFact, provider: PictureProviderKind) -> Bool {
        var mine = facts, theirs = before.facts
        mine.extra = Self.marks(facts.extra, provider)
        theirs.extra = Self.marks(before.facts.extra, provider)
        return mine != theirs
    }

    /// The declared marks of `extra` (src/source-properties.ts), values outside the vocabulary left out.
    static func marks(_ extra: [String: PictureJSON]?, _ provider: PictureProviderKind) -> [String: PictureJSON] {
        var marks: [String: PictureJSON] = [:]
        guard let extra else { return marks }
        switch provider {
        case .photos:
            if extra["favorite"] == .bool(true) { marks["favorite"] = .bool(true) }
        case .lightroom:
            if let rating = extra["rating"]?.integer, (1...5).contains(rating) { marks["rating"] = extra["rating"] }
            if let flag = extra["flag"]?.string, flag == "pick" || flag == "reject" { marks["flag"] = extra["flag"] }
            if let color = extra["color"]?.string, LightroomProvider.colors.contains(color) {
                marks["color"] = extra["color"]
                if let label = extra["colorLabel"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty, label.lowercased() != color {
                    marks["colorLabel"] = .string(label)
                }
            }
        }
        return marks
    }
}

private extension Optional where Wrapped == String {
    func trimmingCharacters(in set: CharacterSet) -> String? { map { $0.trimmingCharacters(in: set) } }
}

/// Where the facts of a book's pictures are kept: the live session's assets-meta.json. Called from any thread.
protocol PictureFactStore: AnyObject, Sendable {
    func fact(_ id: String) -> PictureFact?
    func record(_ fact: PictureFact, for id: String)
}

/// Facts in memory: for tests, and for a book opened read-only.
final class PictureFactMemory: PictureFactStore, @unchecked Sendable {
    private let lock = NSLock()
    private var facts: [String: PictureFact]
    init(_ facts: [String: PictureFact] = [:]) { self.facts = facts }
    func fact(_ id: String) -> PictureFact? { lock.withLock { facts[id] } }
    func record(_ fact: PictureFact, for id: String) { lock.withLock { facts[id] = fact } }
}
