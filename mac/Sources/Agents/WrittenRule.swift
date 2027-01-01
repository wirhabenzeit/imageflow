import ImageFlowBookCore

/// The rules between fields and on texts that JSON Schema has no keyword for. The last three are those between the arguments of a tool, which have messages of their own.
enum WrittenRule {
    case notInherited, batchReference, sideOrPage, someDraft, somePage, contactSheetEdge, boxOrElement, coverFixture, address, coverWithoutPages, someEnd, boxSource, parameterTarget
    case inspectBook, checkBook, importSources

    func issues(_ value: Value, _ message: String) -> [ArgumentIssue] {
        switch self {
        case .inspectBook: return value.record.map(Self.inspectBook) ?? []
        case .checkBook: return value.record.map(Self.checkBook) ?? []
        case .importSources: return value.record.map(Self.importSources) ?? []
        default: return holds(value) ? [] : [ArgumentIssue(message: message, effect: .goesOn)]
        }
    }

    private func holds(_ value: Value) -> Bool {
        if let text = value.string {
            switch self {
            case .notInherited: return !Self.inheritedNames.contains(ExactString(text))
            case .batchReference: return Self.isIdentifier(String(text.unicodeScalars.dropFirst()))
            default: return true
            }
        }
        guard let fields = value.record else { return true }
        switch self {
        case .sideOrPage: return !(fields.has("side") && fields.has("page"))
        case .someDraft: return fields.has("operations") || fields.has("template")
        case .somePage: return fields.has("left") || fields.has("right")
        case .contactSheetEdge: return fields["target"]?.record?.has("spreads") != true || (fields.number("maxEdge") ?? 0) >= 128
        case .boxOrElement: return !(Self.isGiven(fields["box"]) && Self.isGiven(fields["element"]))
        case .coverFixture: return !fields.has("cover") || !["layouts", "formats", "preview"].contains(where: fields.has)
        case .address: return Self.hasAddress(fields)
        case .coverWithoutPages: return !(fields.has("cover") && fields["to"]?.record?.has("page") == true)
        case .someEnd: return fields.has("from") || fields.has("to")
        case .boxSource:
            let photo = Self.isGiven(fields["photo"])
            return !(photo && Self.isGiven(fields["text"])) && (!(fields.has("crops") || fields.has("focus")) || photo)
        case .parameterTarget:
            let scope = fields.string("scope"), isPlain = !fields.has("spread") && !fields.has("owner") && !fields.has("page")
            switch scope {
            case "document": return isPlain && !fields.has("cover")
            case "cover": return isPlain
            case "spread": return fields.has("spread") && !fields.has("cover") && !fields.has("owner")
            default: return Self.hasAddress(fields) && fields.has("owner")
            }
        default: return true
        }
    }

    // MARK: Between the arguments of a tool

    private static func inspectBook(_ request: Record) -> [ArgumentIssue] {
        var issues: [ArgumentIssue] = []
        func refuse(_ message: String, at path: String...) { issues.append(ArgumentIssue(path: path.map { .key($0) }, message: message, effect: .goesOn)) }
        let view = request.string("view"), kind = request.string("kind")
        if kind != nil && view != "sources" { refuse("Kind filtering requires the sources view.", at: "kind") }
        for option in ["photos", "unplaced", "captured", "sheet"] where request.has(ExactString(option)) {
            if view != "sources" { refuse(option + " requires the sources view.", at: option) }
            else if let kind, kind != "photo" { refuse(option + " is about photos; use kind photo or omit it.", at: option) }
        }
        if request.has("sheet"), let limit = request.number("limit"), limit > Double(ContractLimits.sheetPhotos) { refuse("A sheet shows at most " + String(ContractLimits.sheetPhotos) + " photos.", at: "limit") }
        let hasSpread = isGiven(request["spread"]), hasPage = request.has("page"), hasCover = request.has("cover")
        let hasBox = isGiven(request["box"]), hasElement = isGiven(request["element"])
        if hasPage && view != "elements" { refuse("Page filtering requires the elements view.") }
        if view == "elements" && (hasCover ? hasSpread || hasPage : !hasSpread) { refuse("Element inspection requires one spread or cover: true.") }
        if hasCover && view != "elements" { refuse("For saved cover state, use view: cover.") }
        if (hasBox || hasElement) && view != "elements" { refuse("Box and element filters require the elements view.") }
        if hasBox && hasElement { refuse("Choose either a box or an element.") }
        return issues
    }

    private static func checkBook(_ request: Record) -> [ArgumentIssue] {
        var issues: [ArgumentIssue] = []
        func refuse(_ message: String, at path: String...) { issues.append(ArgumentIssue(path: path.map { .key($0) }, message: message, effect: .goesOn)) }
        let hasRevision = isGiven(request["expectedRevision"]), hasDraft = request.has("draft")
        if request.has("fixtures") && (["cover", "preview", "inspect"].contains(where: request.has) || request["draft"]?.record?.has("operations") == true) {
            refuse("Fixture checks cannot be combined with cover, preview, inspect or draft operations.", at: "fixtures")
        }
        let target = request["preview"]?.record?["target"]?.record
        if let target, target.has("page"), !target.has("spread"), !hasRevision { refuse("Page-number previews require the inspected input revision.", at: "expectedRevision") }
        if hasDraft && !hasRevision { refuse("Draft checks require the inspected input revision.", at: "expectedRevision") }
        let references = (target?.string("spread").map { [$0] } ?? target?.list("spreads").compactMap(\.string) ?? []) + [request["inspect"]?.record?.string("spread")].compactMap { $0 }
        if !hasDraft && references.contains(where: { $0.utf8.first == UInt8(ascii: "$") }) {
            refuse("Batch references such as $chapter can only target spreads inserted by a draft.", at: "preview", "target", "spread")
        }
        return issues
    }

    private static func importSources(_ request: Record) -> [ArgumentIssue] {
        let isFile = request.string("kind") == "file", names = request.has("accept")
        if isFile == names { return [] }
        return [ArgumentIssue(path: [.key("accept")], message: isFile ? "Name the extensions the file parameter accepts." : "accept is only for kind file.", effect: .goesOn)]
    }

    // MARK: Pieces

    /// JavaScript's truth of a text that may be absent.
    private static func isGiven(_ value: Value?) -> Bool { value.map { $0.string != "" } ?? false }
    /// A spread with an optional page, or the cover.
    private static func hasAddress(_ fields: Record) -> Bool { fields.has("cover") ? !fields.has("spread") && !fields.has("page") : fields.has("spread") }

    private static func isIdentifier(_ text: String) -> Bool {
        func isLetterOrDigit(_ byte: UInt8) -> Bool { (0x30...0x39).contains(byte) || (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte) }
        guard let first = text.utf8.first, isLetterOrDigit(first), text.utf8.count <= 256 else { return false }
        return text.utf8.allSatisfy { isLetterOrDigit($0) || $0 == UInt8(ascii: "_") || $0 == UInt8(ascii: "-") } && !inheritedNames.contains(ExactString(text))
    }
    /// What every JavaScript object has (`Object.prototype`).
    private static let inheritedNames: Set<ExactString> = ["constructor", "__defineGetter__", "__defineSetter__", "hasOwnProperty", "__lookupGetter__", "__lookupSetter__",
                                                           "isPrototypeOf", "propertyIsEnumerable", "toString", "valueOf", "__proto__", "toLocaleString"]

    static func isRelativePath(_ path: String, in folders: [String]) -> Bool {
        if path.utf8.contains(where: { $0 == UInt8(ascii: "\\") || $0 == 0 }) { return false }
        let parts = path.utf8.split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: false).map { ExactString(String(decoding: $0, as: UTF8.self)) }
        return parts.count > 1 && folders.contains { ExactString($0) == parts[0] } && parts.allSatisfy { $0 != "" && $0 != "." && $0 != ".." }
    }

    /// `String.prototype.trim`
    static func trimmed(_ text: String) -> String {
        func isSpace(_ scalar: Unicode.Scalar) -> Bool {
            switch scalar.value {
            case 0x09...0x0D, 0x20, 0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF: return true
            default: return false
            }
        }
        let scalars = text.unicodeScalars
        guard let first = scalars.firstIndex(where: { !isSpace($0) }), let last = scalars.lastIndex(where: { !isSpace($0) }) else { return "" }
        return String(scalars[first...last])
    }
}
