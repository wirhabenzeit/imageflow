// The exterior cover of a print format, whose spine depends on the number of pages (src/cover.ts).

public struct CoverFormat: Equatable, Sendable {
    /// What lies around the trim: bleed that is cut off, or paper that wraps around the boards.
    public enum Outer: String, Sendable { case bleed, wrap }
    /// The back and the front of something.
    public struct Pair<Value: Equatable & Sendable>: Equatable, Sendable { public let back: Value, front: Value }
    public struct Widths: Equatable, Sendable { public let spine: Length, flaps: Pair<Length>? }
    public struct Band: Equatable, Sendable { public let from: Int, to: Int, widths: Widths }
    public enum Schedule: Equatable, Sendable { case fixed(Widths), pageBands([Band]) }

    public let height: Length
    public let panels: Pair<Length>
    public let widths: Schedule
    public let outer: Outer, outerInsets: Edges<Length>
    public let safe: Pair<Edges<Length>>, spineSafe: Edges<Length>
    /// nil for a cover without flaps.
    public let flapSafe: Pair<Edges<Length>>?
    /// How far from each fold of the spine nothing important should stand.
    public let foldAvoidance: Pair<Length>?
    public let output: PrintOutput

    init(_ json: JSON) throws {
        func required<T>(_ value: T?) throws -> T {
            guard let value else { throw TemplateError(problem: "a cover format is incomplete") }
            return value
        }
        func lengths(_ json: JSON?) -> Pair<Length>? {
            guard let back = Length(json?.object?["back"]), let front = Length(json?.object?["front"]) else { return nil }
            return Pair(back: back, front: front)
        }
        func edges(_ json: JSON?) -> Pair<Edges<Length>>? {
            guard let back = Edges(json?.object?["back"]), let front = Edges(json?.object?["front"]) else { return nil }
            return Pair(back: back, front: front)
        }
        func widths(_ json: JSON?) throws -> Widths { Widths(spine: try required(Length(json?.object?["spine"])), flaps: lengths(json?.object?["flaps"])) }

        let declared = try required(json.object), schedule = try required(declared.object("widths")), outer = try required(declared.object("outer"))
        height = try required(Length(declared["height"]))
        panels = try required(lengths(declared["panels"]))
        self.widths = schedule.string("kind") == "fixed" ? .fixed(try widths(schedule["value"])) : .pageBands(try required(schedule.array("bands")).items.map { band in
            Band(from: try required(band.object?.count("from")), to: try required(band.object?.count("to")), widths: try widths(band.object?["value"]))
        })
        self.outer = try required(outer.string("kind").flatMap(Outer.init))
        outerInsets = try required(Edges(outer["insets"]))
        safe = try required(edges(declared["safe"]))
        spineSafe = try required(Edges(declared.object("safe")?["spine"]))
        flapSafe = edges(declared.object("flaps")?["safe"])
        foldAvoidance = lengths(declared["foldAvoidance"])
        output = try required(PrintOutput(declared["output"]))
    }
}

/// The measures of a cover for one number of pages, in millimetres from the upper left corner of the trim (`ResolvedCover`).
public struct CoverGeometry: Equatable, Sendable {
    public enum Region: String, CaseIterable, Sendable { case backFlap, back, spine, front, frontFlap }
    public let sheet: Rectangle, trim: Rectangle
    /// From left to right. `safe` is nil where the insets leave nothing.
    public let regions: [(region: Region, area: Rectangle, safe: Rectangle?)]
    public let folds: [Double]
    /// Next to the folds of the spine.
    public let avoid: [Rectangle]

    public static func == (a: CoverGeometry, b: CoverGeometry) -> Bool {
        a.sheet == b.sheet && a.trim == b.trim && a.folds == b.folds && a.avoid == b.avoid && a.regions.elementsEqual(b.regions, by: ==)
    }
}

extension CoverFormat {
    /// The sizes for a number of pages; nil if no band has it.
    func widths(for pages: Int) -> Widths? {
        switch widths {
        case .fixed(let widths): return widths
        case .pageBands(let bands): return bands.first { $0.from <= pages && pages <= $0.to }?.widths
        }
    }
    func geometry(_ widths: Widths) -> CoverGeometry {
        let height = height.millimetres, outer = outerInsets.map(\.millimetres)
        var x = 0.0, folds: [Double] = []
        var regions: [(region: CoverGeometry.Region, area: Rectangle, safe: Rectangle?)] = []
        func add(_ region: CoverGeometry.Region, _ width: Length, _ insets: Edges<Length>) {
            if x > 0 { folds.append(x) }
            let area = Rectangle(x: x, y: 0, width: width.millimetres, height: height), inset = insets.map(\.millimetres)
            x += area.width
            let safe = Rectangle(x: area.x + inset.left, y: area.y + inset.top, width: area.width - inset.left - inset.right, height: area.height - inset.top - inset.bottom)
            regions.append((region, area, safe.width > 1e-9 && safe.height > 1e-9 ? safe : nil))
        }
        let flaps = flapSafe.flatMap { safe in widths.flaps.map { (width: $0, safe: safe) } }
        if let flaps { add(.backFlap, flaps.width.back, flaps.safe.back) }
        add(.back, panels.back, safe.back)
        let spine = x
        add(.spine, widths.spine, spineSafe)
        let front = x
        add(.front, panels.front, safe.front)
        if let flaps { add(.frontFlap, flaps.width.front, flaps.safe.front) }

        var avoid: [Rectangle] = []
        if let back = foldAvoidance?.back.millimetres, back > 0 { avoid.append(Rectangle(x: spine - back, y: 0, width: back, height: height)) }
        if let width = foldAvoidance?.front.millimetres, width > 0 { avoid.append(Rectangle(x: front, y: 0, width: width, height: height)) }
        return CoverGeometry(sheet: Rectangle(x: -outer.left, y: -outer.top, width: x + outer.left + outer.right, height: height + outer.top + outer.bottom),
                             trim: Rectangle(x: 0, y: 0, width: x, height: height), regions: regions, folds: folds, avoid: avoid)
    }
}

/// The cover of a book with some number of pages (`CoverResolution`).
public struct ResolvedCover: Equatable, Sendable {
    public let geometry: CoverGeometry
    /// The number of pages it is made for: the book's own, or the fewest the format takes while the book has a number that
    /// the format does not take.
    public let pages: Int
    public let isProvisional: Bool
}
extension Template {
    /// `resolveCover` in this format; nil when it has no cover, or none for this many pages.
    func resolvedCover(interiorPages: Int) -> ResolvedCover? {
        guard let cover = coverFormats[formatID], let rule = format.structure.pageCount else { return nil }
        let isAllowed = rule.allows(interiorPages), pages = isAllowed ? interiorPages : rule.min
        return cover.widths(for: pages).map { ResolvedCover(geometry: cover.geometry($0), pages: pages, isProvisional: !isAllowed) }
    }
}
