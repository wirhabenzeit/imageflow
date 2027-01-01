import Foundation
import ImageFlowBookCheck
import ImageFlowBookCore

/// What of a check is told to an agent (`compactRender`, `compactDiagnostics` and `compactFixtures` of desktop/authoring-service.ts). What goes on for a whole book is
/// counted, and listed for the spreads the call is about.
enum CheckReply {
    /// The places that a finding of many names.
    private static let shownPlaces = 3

    static func findings(_ findings: [Value]) -> [Value] {
        findings.map { finding in
            guard let fields = finding.record, let places = fields["occurrences"]?.list, places.count > shownPlaces else { return finding }
            return .record(fields.with(["occurrences": .list(Array(places.prefix(shownPlaces))), "details": .record(fields.record("details").with(["places": .count(places.count)]))]))
        }
    }

    /// One that passed is named by its layout, case and format alone.
    static func fixtures(_ report: Record) -> Record {
        report.with(["cells": .list(report.list("cells").map { cell in
            guard let fields = cell.record, fields.string("state") == "passed" else { return cell }
            return .record(Record(["layout": fields["layout"], "case": fields["case"], "format": fields["format"], "state": fields["state"]]))
        })])
    }

    /// `affected`: the spreads a draft changed; nil without one.
    static func render(_ status: Record, image: Record?, affected: [ExactString]?, include: Set<ExactString>) -> Record {
        func spread(_ value: Value) -> ExactString? { value.record?["spread"]?.text }
        let units = status.list("units"), flow = status.record("flow"), anchors = status.list("anchors"), drawn = Set(units.compactMap(spread))
        // A document setting affects every spread: that addresses none of them.
        let isEverywhere = affected.map { all in all.count > 1 && units.allSatisfy { spread($0).map { $0.text.isEmpty || all.contains($0) } ?? true } } ?? false
        var addressed = Set((image?.list("cells") ?? []).compactMap(spread) + [image?["spread"]?.text, status.record("inspection")["spread"]?.text].compactMap { $0 })
        // A removed spread has no units left to list.
        if !isEverywhere { addressed.formUnion((affected ?? []).filter(drawn.contains)) }
        addressed = addressed.filter { !$0.text.isEmpty && !$0.text.starts(withBytesOf: "$") }

        func listed(_ key: ExactString, _ all: Value, _ some: () -> Value) -> Value? { include.contains(key) ? all : addressed.isEmpty ? nil : some() }
        func own(_ list: [Value]) -> Value { .list(list.filter { spread($0).map(addressed.contains) ?? false }) }
        return status.without("template", "errors", "warnings", "units", "flow", "anchors").with([
            "counts": .record(Record(["units": .count(units.count), "flow": .count(flow.count), "anchors": .count(anchors.count)])),
            "units": listed("units", .list(units)) { own(units) },
            // By "<spread>:<box>".
            "flow": listed("flow", .record(flow)) { .record(flow.filter { key, _ in addressed.contains(ExactString(String(decoding: key.text.utf8.prefix { $0 != UInt8(ascii: ":") }, as: UTF8.self))) }) },
            "anchors": listed("anchors", .list(anchors)) { own(anchors) }])
    }
}

/// The resolution at which photos print (src/photo-resolution.ts).
enum PhotoResolution {
    /// `mergeResolution`: the interior's and the cover's together.
    static func merged(_ a: Record?, _ b: Record?) -> Record? {
        guard let a, let b else { return a ?? b }
        func ppi(_ found: Record) -> Double { found["ppi"]?.number ?? .infinity }
        func sum(_ key: ExactString) -> Value { .number((a[key]?.number ?? 0) + (b[key]?.number ?? 0)) }
        let lowest = [a["lowest"]?.record, b["lowest"]?.record].compactMap { $0 }
        let least = lowest.count == 2 && ppi(lowest[1]) < ppi(lowest[0]) ? lowest[1] : lowest.first
        let minimum = [a["minimumPpi"], b["minimumPpi"]].compactMap { $0 }.first { $0 != .null } ?? .null
        return Record(["minimumPpi": minimum, "measured": sum("measured"), "notMeasured": sum("notMeasured"), "lowest": least.map(Value.record)])
    }

    /// `inspectionPrints`: an inspection with what each photo box prints at as it was measured, or estimated by the size of the photo's original. `sizes`: those of the originals
    /// whose sources say.
    static func printing(_ inspection: Record, sizes: [ExactString: PhotoOriginal?]) -> Record {
        inspection.with(["items": .list(inspection.list("items").map { item in
            guard let fields = item.record, let print = fields.truthy("print")?.record else { return item }
            return .record(fields.with(["print": .record(estimated(print, fields["source"]?.text.flatMap { sizes[$0] ?? nil }))]))
        })])
    }
    /// `estimatedPrint`: as the page measures it, the smaller of the crop's pixels per inch across and down of the box's own size.
    private static func estimated(_ print: Record, _ size: PhotoOriginal?) -> Record {
        if print.truthy("measured") != nil { return print.without("placement", "boxMm") }
        guard let width = size.map({ Double($0.width) }), let height = size.map({ Double($0.height) }), width > 0, height > 0, let placement = print["placement"]?.record, let zoom = placement["zoom"]?.number,
              let box = print["boxMm"]?.record, let across = box["width"]?.number, let down = box["height"]?.number, across > 0, down > 0 else {
            return Record(["ppi": .null, "measured": .bool(false)])
        }
        // `getCrop`: how much of the photo fills the box.
        let aspect = across / down / (width / height), shownWidth = min(1, aspect) / zoom, shownHeight = min(1, 1 / aspect) / zoom
        let ppi = min(width * shownWidth / (across / 25.4), height * shownHeight / (down / 25.4))
        return Record(["widthPx": .number(width), "heightPx": .number(height), "ppi": .number((ppi + 0.5).rounded(.down)), "measured": .bool(false)])
    }
}
