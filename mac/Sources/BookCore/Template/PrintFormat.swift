/// A length as a template declares it.
public struct Length: Equatable, Sendable {
    public enum Unit: String, Sendable { case millimetres = "mm", points = "pt", inches = "in" }
    public let value: Double, unit: Unit

    /// `toMillimeters`
    public var millimetres: Double {
        switch unit {
        case .millimetres: return value
        case .points: return value * 25.4 / 72
        case .inches: return value * 25.4
        }
    }
    init?(_ json: JSON?) {
        guard let declared = json?.object, let value = declared.number("value"), let unit = declared.string("unit").flatMap(Unit.init) else { return nil }
        self.value = value; self.unit = unit
    }
}
/// A value for each edge of a page, a cover panel or a sheet.
public struct Edges<Value> {
    public let top: Value, bottom: Value, left: Value, right: Value
    func map<T>(_ change: (Value) -> T) -> Edges<T> { Edges<T>(top: change(top), bottom: change(bottom), left: change(left), right: change(right)) }
}
extension Edges: Equatable where Value: Equatable {}
extension Edges: Sendable where Value: Sendable {}
extension Edges where Value == Length {
    init?(_ json: JSON?, left: String = "left", right: String = "right") {
        guard let declared = json?.object, let top = Length(declared["top"]), let bottom = Length(declared["bottom"]),
              let left = Length(declared[left]), let right = Length(declared[right]) else { return nil }
        self.init(top: top, bottom: bottom, left: left, right: right)
    }
}

/// What a printer asks of a PDF (`printOutputSchema`).
public struct PrintOutput: Equatable, Sendable {
    public struct Resolution: Equatable, Sendable { public let min: Double, target: Double, max: Double }
    public let container: String, colorSpace: String
    public let allowsTransparency: Bool
    public let resolution: Resolution?
    public let minTextSize: Length?
    /// In bytes.
    public let maxFileSize: Int?

    init?(_ json: JSON?) {
        guard let declared = json?.object else { return nil }
        container = declared.string("container") ?? "pdf"
        colorSpace = declared.string("colorSpace") ?? "sRGB"
        allowsTransparency = declared.string("transparency") != "forbid"
        resolution = declared.object("resolution").flatMap { limits in
            guard let min = limits.number("min"), let target = limits.number("target"), let max = limits.number("max") else { return nil }
            return Resolution(min: min, target: target, max: max)
        }
        minTextSize = Length(declared["minTextSize"])
        maxFileSize = declared.count("maxFileSize")
    }
}

/// A print format a template offers (src/format.ts).
public struct PrintFormat: Sendable {
    public let label: String
    public let structure: Structure
    /// The page and its insets; nil only in declarations that `Template(reported:)` would refuse.
    public let measures: Measures?
    public let output: PrintOutput?
    /// The whole format as the template reported it, which names the drawings made in it (`LayoutTileKey`).
    let declared: Record
    /// Whether two pages face each other in a sheet.
    public var hasFacingPages: Bool { structure.hasFacingPages }
    /// The book opens on a single right page and closes on a single left one.
    public var hasSingleEnds: Bool { structure.hasSingleEnds }

    /// The page counts a printer takes: from `min` to `max` in steps.
    public struct PageCount: Equatable, Sendable {
        public let min: Int, max: Int, step: Int
        init?(_ json: JSON?) {
            guard let rule = json?.object, let min = rule.count("min"), let max = rule.count("max"), let step = rule.count("step"), step > 0 else { return nil }
            self.min = min; self.max = max; self.step = step
        }
    }
    public struct Structure: Equatable, Sendable {
        /// Whether a PDF page is a page or a whole spread.
        public enum Delivery: String, Sendable { case pages, spreads }
        public enum Ends: String, Sendable { case singlePages = "single-pages", insideCovers = "inside-covers" }
        public let hasFacingPages: Bool
        /// nil without facing pages.
        public let delivery: Delivery?, ends: Ends?
        /// nil only in declarations that `Template(reported:)` would refuse.
        public let pageCount: PageCount?
        /// As the template reported it.
        let declared: Value
        public var hasSingleEnds: Bool { hasFacingPages && delivery == .pages && ends == .singlePages }

        init(_ json: JSON?) throws {
            guard let structure = json?.object else { throw TemplateError(problem: "a print format has no structure") }
            hasFacingPages = structure["facingPages"]?.bool != false
            delivery = structure.string("delivery").flatMap(Delivery.init)
            ends = structure.string("ends").flatMap(Ends.init)
            pageCount = PageCount(structure["pageCount"])
            declared = Value(.object(structure))
        }
    }
    public struct Measures: Equatable, Sendable {
        public let width: Length, height: Length
        /// Of the left page where pages face each other: `left` is the outside and `right` the binding, and on a right page
        /// they change places. Else of the page.
        public let bleed: Edges<Length>, safe: Edges<Length>

        init?(_ format: JObject, hasFacingPages: Bool) {
            let left = hasFacingPages ? "outside" : "left", right = hasFacingPages ? "binding" : "right"
            guard let trim = format.object("trim"), let width = Length(trim["width"]), let height = Length(trim["height"]),
                  let bleed = Edges(format["bleed"], left: left, right: right), let safe = Edges(format["safe"], left: left, right: right) else { return nil }
            self.width = width; self.height = height; self.bleed = bleed; self.safe = safe
        }
    }

    init(_ json: JSON?) throws {
        structure = try Structure(json?.object?["structure"])
        label = json?.object?.string("label") ?? ""
        measures = json?.object.flatMap { [structure] in Measures($0, hasFacingPages: structure.hasFacingPages) }
        output = PrintOutput(json?.object?["output"])
        declared = json?.object.map(Record.init) ?? Record()
    }
    /// This format under another label and with another structure.
    init(_ format: PrintFormat, label: String, structure: Structure) {
        self.label = label; self.structure = structure; measures = format.measures; output = format.output
        declared = format.declared.setting(["structure"], structure.declared)
    }
}

/// What a position in the book holds (`PrintSide`): a full spread, a single page at an end of the book, or a page of a
/// book without facing pages.
enum Position: Equatable {
    case spread, end(PageSide), page
    var side: PageSide? { if case .end(let side) = self { return side }; return nil }
    /// As the messages name it.
    var name: String {
        switch self {
        case .spread: return "spread"
        case .page: return "page"
        case .end(let side): return side.rawValue
        }
    }
}

extension PrintFormat {
    /// `spanRequiredAt`: with single ends, the first unit is a single right page and the last a single left one.
    func position(_ index: Int, of count: Int) -> Position { positionRule.position(index, of: count) }
    /// What of the format says which span a place takes.
    var positionRule: PositionRule { PositionRule(hasFacingPages: hasFacingPages, hasSingleEnds: hasSingleEnds) }
    /// `spanFits`: page layouts fit both kinds of format, spread layouts only facing pages.
    func fits(_ span: Span) -> Bool { span == .page || hasFacingPages }

    /// `spanAllowedAt`
    func allows(_ span: Span, sides: [PageSide]?, at index: Int, of count: Int) -> Bool { positionRule.allows(span, sides: sides, at: index, of: count) }
}

struct PositionRule: Equatable, Sendable {
    let hasFacingPages: Bool, hasSingleEnds: Bool

    func position(_ index: Int, of count: Int) -> Position {
        if !hasFacingPages { return .page }
        if !hasSingleEnds { return .spread }
        return index == 0 ? .end(.right) : index == count - 1 ? .end(.left) : .spread
    }
    func allows(_ span: Span, sides: [PageSide]?, at index: Int, of count: Int) -> Bool {
        switch position(index, of: count) {
        case .spread: return span == .spread
        case .page: return span == .page
        case .end(let side): return span == .page && sides?.contains(side) ?? true
        }
    }
}
