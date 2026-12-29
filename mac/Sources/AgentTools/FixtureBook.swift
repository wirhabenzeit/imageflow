import Foundation
import ImageFlowBookCore

/// The synthetic book of some fixtures (`fixtureProject` of src/fixtures.ts, `fixtureDraft` of desktop/fixtures.ts): the saved one with a spread for each fixture, or a cover,
/// in place of its own. The document's settings stay as saved, so that the layouts look as in the user's book. The app has the two photos (`SyntheticPhotos`).
struct FixtureBook {
    let project: Record, photos: Record
    /// Its own texts and files, by path.
    let documents: [String: Data]
    /// `FixtureMarking`: the banner that says what it is, and the label of each spread.
    let marking: Record

    /// `coverPages`: it is the exterior cover for so many pages that is filled, for the only cell.
    init(of saved: (project: Record, photos: Record), _ template: Record, _ format: ExactString, _ cells: [FixtureCell], _ values: FixtureValues, coverPages: Value? = nil) throws {
        var content = FixtureContent(values: values.params), texts = saved.project.record("texts"), files = saved.project.record("files")
        let formats = template.record("formats")
        var project = saved.project.without("cover").with(["params": .record(saved.project.record("params").with(values.document)), "spreads": .list([])])
        if !formats.isEmpty { project.set("format", .text(format)) }
        if coverPages == nil {
            let layouts = template.record("spreads"), isFacing = FixturePlan.hasFacingPages(format, in: template)
            project.set("spreads", .list(cells.map { .record(content.spread($0, FixtureLayout(layouts.record($0.layout)), isFacing: isFacing)) }))
        } else if let cell = cells.first {
            project.set("cover", .record(content.state(cell, FixtureLayout(template.record("coverLayouts").record(cell.layout)), text: "", path: "-cover").without("id")))
        }
        var documents: [String: Data] = [:]
        for text in content.texts {
            texts.set(text.id, .string(text.path))
            documents[text.path] = Data((text.isLong ? FixtureText.long : FixtureText.typical).utf8)
        }
        for file in content.files.filter({ $0.variant == .malformed }) + content.files.filter({ $0.variant != .malformed }) {
            files.set(file.id, .string(file.path))
            documents[file.path] = Data(file.text.utf8)
        }
        let photos = saved.photos.with([
            FixtureContent.landscape: .record(Record(["path": .text("synthetic/landscape-3x2.jpg"), "title": .text("Synthetic landscape photo (3:2)"), "altText": .text("Synthetic landscape photo (3:2)")])),
            FixtureContent.portrait: .record(Record(["path": .text("synthetic/portrait-2x3.jpg"), "title": .text("Synthetic portrait photo (2:3)"), "altText": .text("Synthetic portrait photo (2:3)")]))])
        // The book as it would be read from its files: in the format that holds it.
        let read: BookManifests
        do { read = try BookSchema.load(project: JSONText.compact(.record(project.with(["texts": .record(texts), "files": .record(files)]))), photos: JSONText.compact(.record(photos))) } catch {
            throw AgentFailure("AUTHORING_FAILED", error.localizedDescription)
        }
        (self.project, self.photos, self.documents) = (Record(read.project), Record(read.photos), documents)
        let label = formats.string(format) ?? template.record("format").string("label") ?? "", tested = values.label
        marking = Record(["banner": .string("SYNTHETIC FIXTURES · " + label + (tested.isEmpty ? "" : " · " + tested) + " · not the saved book"),
                          "labels": .record(AgentFailure.record(cells.map { ($0.spread, .string($0.label)) })), "coverPages": coverPages])
    }
}

/// Fills layouts, and remembers the texts and files they then need.
private struct FixtureContent {
    static let landscape: ExactString = "fixture-photo-landscape", portrait: ExactString = "fixture-photo-portrait"
    /// Those of a request for the settings it names, where they are declared.
    let values: Record
    private(set) var texts: [(id: ExactString, path: String, isLong: Bool)] = []
    private(set) var files: [FixtureFiles.File] = []
    init(values: Record) { self.values = values }

    /// One spread. A page layout is drawn on each side it allows, with a text of its own, so that none flows from the left fixture into the right one.
    mutating func spread(_ cell: FixtureCell, _ layout: FixtureLayout, isFacing: Bool) -> Record {
        if !layout.isPage || !isFacing { return state(cell, layout, text: "", path: "") }
        let sides = layout.declared["sides"]?.list
        var pages = Record()
        for side in ["left", "right"] as [ExactString] where sides?.contains(.text(side)) ?? true { pages.set(side, .record(state(cell, layout, text: "-" + side.text, path: "-" + side.text).without("id"))) }
        return Record(["id": .text(cell.spread), "definition": .text(cell.layout), "params": .record(Record()), "boxes": .record(Record()), "elements": .record(Record()), "split": .bool(true),
                       "pages": .record(pages)])
    }

    /// `fixtureSpread`. `text` and `path` tell the texts of one cell apart.
    mutating func state(_ cell: FixtureCell, _ layout: FixtureLayout, text: String, path: String) -> Record {
        let isFilled = cell.fixture != .empty, textID = ExactString("fixture-text-" + cell.fixture.rawValue + "-" + cell.layout.text + text)
        if isFilled, layout.boxTypes.contains("markdown") { texts.append((textID, "synthetic/" + cell.fixture.rawValue + path + ".md", cell.fixture == .longText)) }
        let photo = Value.text(cell.fixture == .portraitPhotos ? Self.portrait : Self.landscape)
        var boxes = Record(), sets = Record(), elements = Record()
        let params = filled(layout.declared.record("parameters"), cell.fixture)
        for (id, box) in layout.boxes {
            let parameters = box.record("parameters")
            guard box.string("type") == "photoSet" else {
                boxes.set(id, .record(filled(parameters, cell.fixture).asParams.with(!isFilled ? [:] : box.string("type") == "photo" ? ["photo": photo] : ["text": .text(textID)])))
                continue
            }
            // A set in use: as many as it asks for, at least three where it takes them. An empty one has no entry.
            let count = isFilled ? max(box.count("min") ?? 0, min(3, box.count("max") ?? 3)) : 0
            let items = (0..<max(0, count)).map { ExactString(id.text + "-fixture\($0 + 1)") }
            for item in items { boxes.set(item, .record(filled(parameters, cell.fixture).asParams.with(["photo": photo]))) }
            if !items.isEmpty { sets.set(id, .list(items.map(Value.text))) }
        }
        for (id, element) in layout.elements { elements.set(id, .record(filled(element.record("parameters"), cell.fixture).asParams)) }
        return Record(["id": .text(cell.spread), "definition": .text(cell.layout), "params": .record(params), "boxes": .record(boxes), "elements": .record(elements), "sets": sets.isEmpty ? nil : .record(sets)])
    }
    private mutating func filled(_ parameters: Record, _ fixture: FixtureCase) -> Record { samples(parameters, fixture).with(values.filter { key, _ in parameters[key] != nil }) }

    /// `sampleValues`: of texts, files and lists. All others keep their defaults.
    private mutating func samples(_ parameters: Record, _ fixture: FixtureCase) -> Record {
        var values = Record()
        for entry in parameters.entries {
            guard let parameter = entry.value.record else { continue }
            let most = parameter.count("maxLength")
            switch parameter.string("type") {
            case "string" where fixture == .longText: values.set(entry.key, .string(FixtureText.line(most, isMultiline: parameter.truthy("multiline") != nil)))
            case "string" where fixture == .empty: values.set(entry.key, .text(""))
            case "string":
                let sample = (parameter.truthy("default") ?? parameter.truthy("placeholder")).map(Value.written) ?? ""
                values.set(entry.key, .string(most.map(sample.firstUnits) ?? sample))
            case "file":
                let file: FixtureFiles.File?
                switch fixture {
                case .empty: file = nil
                case .malformedFiles: file = parameter.list("accept").first?.text.map { FixtureFiles.File(extension: $0.text, variant: .malformed) }
                default: file = FixtureFiles.sampleExtension(parameter).map { FixtureFiles.File(extension: $0, variant: fixture == .alternateFiles ? .alternate : .typical) }
                }
                guard let file else { continue }
                if !files.contains(file) { files.append(file) }
                values.set(entry.key, .text(file.id))
            case "list":
                // An empty list is as short as it may be; in the others a field of an item is tested as well.
                let least = max(0, parameter.count("min") ?? 0)
                values.set(entry.key, .list((0..<(fixture == .empty ? least : max(1, least))).map { index in
                    .record(Record(["id": .string("fixture\(index + 1)")]).with(samples(parameter.record("item"), fixture)))
                }))
            default: break
            }
        }
        return values
    }
}
private extension Record {
    var asParams: Record { Record(["params": .record(self)]) }
    /// A whole number of things a template declares.
    func count(_ key: ExactString) -> Int? { self[key]?.number.flatMap(Int.init(exactly:)) }
}

/// Files for file parameters: valid ones for the types there are samples of, and broken ones for all.
enum FixtureFiles {
    enum Variant: String { case malformed, typical, alternate }
    struct File: Equatable {
        /// With its dot.
        let `extension`: String
        let variant: Variant
        var id: ExactString { ExactString("fixture-file-" + (variant == .malformed ? "" : variant.rawValue + "-") + `extension`.dropFirst()) }
        var path: String {
            switch variant {
            case .malformed: return "synthetic/malformed" + `extension`
            case .typical: return "synthetic/synthetic" + `extension`
            case .alternate: return "synthetic/synthetic-alternate" + `extension`
            }
        }
        var text: String {
            switch variant {
            case .malformed: return "This synthetic fixture is not a valid " + `extension` + " file.\n<<< truncated \u{0} data\n{ \"unterminated\": [1, 2,\n"
            case .typical: return FixtureTrack.typical
            case .alternate: return FixtureTrack.alternate
            }
        }
    }
    static let extensions = [".gpx"]
    /// The first extension a parameter accepts that there are samples of.
    static func sampleExtension(_ parameter: Record) -> String? { parameter.list("accept").compactMap { $0.text?.text.lowercased() }.first(where: extensions.contains) }
}

/// Synthetic GPX tracks in an invented, recognisably round area: a loop of about 25 km that climbs from 1,200 m to 2,100 m and back.
private enum FixtureTrack {
    private struct Point { let latitude: Double, longitude: Double, elevation: Double }
    private static let route = (0..<181).map { index -> Point in
        let t = Double(index) / 180, climb = sin(t * .pi)
        return Point(latitude: 46.5 + 0.06 * sin(t * .pi * 2) + 0.01 * sin(t * .pi * 12), longitude: 8 + 0.09 * (1 - cos(t * .pi * 2)) / 2 + 0.03 * t,
                     elevation: 1200 + 900 * (climb * climb) + 40 * sin(t * .pi * 9))
    }
    /// With elevation and times.
    static let typical = track([route[...]], isFull: true)
    /// Another common shape: several segments, without elevation or times.
    static let alternate = track([route[..<60], route[75..<130], route[140...]], isFull: false)

    private static func track(_ segments: [ArraySlice<Point>], isFull: Bool) -> String {
        var number = 0
        func written(_ point: Point) -> String {
            // A point each minute from 8 o'clock on.
            defer { number += 1 }
            let time = String(format: "2024-07-01T%02d:%02d:00.000Z", 8 + number / 60, number % 60)
            return String(format: "<trkpt lat=\"%.6f\" lon=\"%.6f\">", point.latitude, point.longitude)
                + (isFull ? String(format: "<ele>%.1f</ele>", point.elevation) + "<time>" + time + "</time>" : "") + "</trkpt>"
        }
        return "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<gpx version=\"1.1\" creator=\"ImageFlow synthetic fixture\" xmlns=\"http://www.topografix.com/GPX/1/1\">\n"
            + "<metadata><name>Synthetic fixture track</name></metadata>\n<trk><name>Synthetic fixture track</name>\n"
            + segments.map { "<trkseg>\n" + $0.map(written).joined(separator: "\n") + "\n</trkseg>" }.joined(separator: "\n") + "\n</trk>\n</gpx>\n"
    }
}

/// Synthetic copy, the same each time. Plain English sentences, so that measuring them is like measuring prose.
enum FixtureText {
    private static let sentences = [
        "The road follows the shoreline for a while before it climbs into the hills above the fjord.",
        "We stopped at a small harbour where the boats were tied up for the evening and the water was perfectly still.",
        "In the morning the light came in low across the bay, catching the tops of the mountains first.",
        "Nobody else was on the trail, so we took our time and stopped often to look back at the view.",
        "A narrow bridge crossed the river just below the waterfall, and the spray reached us even from the road.",
        "By the afternoon the clouds had cleared, and the beach was warm enough to sit on for an hour.",
        "Supper was fish soup and bread in a kitchen that smelled of woodsmoke and coffee.",
        "We wrote down the names of the places we passed so that we would remember them later.",
    ]
    /// Paragraphs of four sentences until there are so many words, each with an empty line after it.
    private static func prose(_ words: Int, from first: Int = 0) -> [String] {
        var lines: [String] = [], count = 0, index = first
        while count < words {
            var paragraph: [String] = []
            while paragraph.count < 4, count < words {
                let sentence = sentences[index % sentences.count]
                paragraph.append(sentence)
                count += sentence.split(separator: " ").count
                index += 1
            }
            lines += [paragraph.joined(separator: " "), ""]
        }
        return lines
    }
    static let typical = (["## A day on the coast", ""] + prose(180)).joined(separator: "\n")
    static let long = (["# An unusually long section heading that wraps across several lines in a narrow column", ""] + prose(700) + [
        "## Notes, lists and a very long unbreakable reference", "",
        "- A first item with a short note", "- A second item that continues long enough to wrap onto a following line in most column widths",
        "- https://example.org/a/very/long/path/that/contains/no/natural/break/points/at/all", "",
        "> A quotation that runs for more than one line, so its indentation and spacing are visible in the layout.", "",
    ] + prose(1500, from: 3)).joined(separator: "\n")

    /// `longString`: for a string parameter that takes `most` characters. One of several lines has line breaks and one blank line, as written prose does.
    static func line(_ most: Int?, isMultiline: Bool) -> String {
        let line = "An unusually long title that keeps going so the layout has to wrap, shrink or clip it somewhere", length = min(most ?? 240, 400)
        var text = isMultiline ? line + "\nA second line that is also fairly long\n\nAnd a third line" : line
        while text.utf8.count < length { text += (isMultiline ? "\n" : " ") + line }
        let cut = text.utf8.prefix(max(0, length)).reversed().drop { $0 == UInt8(ascii: " ") || $0 == UInt8(ascii: "\n") }
        return String(decoding: cut.reversed(), as: UTF8.self)
    }
}
