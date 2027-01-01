import ImageFlowBookCore

/// What a check says of a book that a page has drawn, or could not draw. Each finding is an `AuthoringDiagnostic`, as JSON.
package enum RenderFindings {
    enum Severity: String { case error, warning }

    /// One finding of a page.
    static func finding(_ issue: Issue, _ severity: Severity) -> Value {
        let location = Record.of((["spread", "cover", "box", "element", "page", "source", "parameter", "where"] as [ExactString]).compactMap { key in
            issue[key].flatMap { $0 == .text("") ? nil : (key, $0) }
        })
        return .record(Record(["code": issue["code"] ?? .string("layout-" + severity.rawValue), "stage": .text("render"), "severity": .string(severity.rawValue), "message": issue["message"],
                               "location": location.isEmpty ? nil : .record(location), "details": issue.details.isEmpty ? nil : issue["details"], "suggestion": issue.fields.truthy("suggestion")]))
    }

    /// Empty photo boxes as one finding with their places, where there are several. It stays where the first of them was.
    static func joiningEmptyBoxes(_ findings: [Value]) -> [Value] {
        func isEmptyBox(_ finding: Value) -> Bool { finding.record?.string("code") == "photo-box-empty" }
        let empty = findings.filter(isEmptyBox)
        guard empty.count > 1, let first = findings.firstIndex(where: isEmptyBox) else { return findings }
        let places = empty.map { finding in Value.record((finding.record ?? Record()).record("location").filter { key, _ in ["spread", "page", "box", "where"].contains(key) }) }
        let joined = Record(["code": .text("photo-box-empty"), "stage": .text("render"), "severity": .text("warning"), "message": .string("\(empty.count) photo boxes are empty, so they print nothing."),
                             "occurrences": .list(places), "suggestion": .text("Place photos in them, or choose layouts without those boxes.")])
        return findings.enumerated().compactMap { $0 == first ? .record(joined) : isEmptyBox($1) ? nil : $1 }
    }

    /// Placed photos that were drawn as empty frames because their previews are still being fetched.
    static func loadingPreviews(in project: Record, sources: Record) -> [Value] {
        let pending = Set(sources.entries.filter { $0.key.text.starts(withBytesOf: "photo:") && $0.value.record?.truthy("pending") != nil }.compactMap { $0.value.record?["id"]?.text })
        if pending.isEmpty { return [] }
        let count = PlacedPhotos.ids(in: project).intersection(pending).count
        if count == 0 { return [] }
        let message = count == 1 ? "The preview of a placed photo is still loading. It is drawn as an empty frame of its size."
            : "The previews of \(count) placed photos are still loading. They are drawn as empty frames of their size."
        return [.record(Record(["code": .text("photo-preview-loading"), "stage": .text("render"), "severity": .text("warning"), "message": .string(message), "details": .record(Record(["photos": .count(count)])),
                                "suggestion": .text("The layout is checked, the resolution of these photos is not. Check again once ImageFlow has loaded them.")]))]
    }

    /// Those of the errors and warnings a page found, without the previews that are still loading.
    static func all(_ errors: [Issue], _ warnings: [Issue]) -> [Value] {
        let found = AwayNote.take(from: errors, warnings)
        return found.errors.map { finding($0, .error) } + joiningEmptyBoxes(found.warnings.map { finding($0, .warning) }) + found.notes.map(\.diagnostic)
    }
    /// Of a book that was drawn.
    package static func all(of status: Record, project: Record, sources: Record) -> [Value] {
        all(Issue.all(status["errors"]), Issue.all(status["warnings"])) + loadingPreviews(in: project, sources: sources)
    }

    /// A book that could not be drawn: each layout that failed, or what is wrong with the template's declarations, or else the failure itself.
    static func failures(of status: Record, _ map: SourceMapResolver?) -> [Value] {
        let layouts = status.list("layoutFailures").compactMap(\.record), declared = status.list("declarationIssues").compactMap(\.record)
        return !layouts.isEmpty ? layoutFailures(layouts, map) : !declared.isEmpty ? declarations(declared) : [failure(status.string("message") ?? "", stack: status.string("stack"), map)]
    }
    /// A failure that names no spread. Where no line of the template is in its stack, the fault is ImageFlow's own, and the place in its code is all there is to report.
    package static func failure(_ message: String, code: String = "render-failed", stage: String = "render", stack: String?, _ map: SourceMapResolver?) -> Value {
        let place = map?.place(in: stack), own = place == nil ? stack?.firstMatch(of: #/\/assets\/([A-Za-z0-9_.\-]+\.js:[0-9]+:[0-9]+)/#).map { String($0.output.1) } : nil
        return .record(Record(["code": .string(code), "stage": .string(stage), "severity": .text("error"), "message": .string(message + (own.map { " (in ImageFlow itself, at \($0))" } ?? "")),
                               "location": place.map { .record($0.location) }]))
    }

    /// Each layout that failed, with its spread and the line of the template that threw.
    package static func layoutFailures(_ failures: [Record], _ map: SourceMapResolver?) -> [Value] {
        failures.map { failure in
            let place = map?.place(in: failure.string("stack"))
            var location = Record(["spread": failure["spread"], "page": failure.truthy("page")])
            if let place { location = location.with(place.location) }
            return .record(Record(["code": .text("layout-render-failed"), "stage": .text("render"), "severity": .text("error"), "message": failure["message"], "location": .record(location),
                                   "suggestion": .string("Fix the layout code" + (place.map { " at \($0.path):\($0.line)" } ?? "") + " so it renders one <Spread> for this content; "
                                       + "guard empty, long or malformed inputs, or change the spread's parameters or layout.")]))
        }
    }

    /// What the template declares against its API.
    package static func declarations(_ issues: [Record]) -> [Value] {
        issues.map { issue in
            let path = issue.string("path") ?? "", isID = path == "id"
            return .record(Record(["code": .string(isID ? "template-id-mismatch" : "template-declaration-invalid"), "stage": .text("template"), "severity": .text("error"),
                                   "message": .string((path.isEmpty ? "" : path + ": ") + (issue.string("message") ?? "")),
                                   "location": .record(Record(["path": .text("template/index.tsx"), "declaration": path.isEmpty ? nil : .string(path)])),
                                   "suggestion": .string(isID ? "Use the template ID that project.json names, or, for a fork with an ID of its own, name that template as basedOn: { id, version }."
                                       : "Change the declaration at " + (path.isEmpty ? "the template root" : path) + " in the default export of template/index.tsx so it satisfies the template API.")]))
        }
    }
}

/// The photos a book uses anywhere: in a box, shown or set aside, or as the value of a parameter (`assetUsage` of src/asset-usage.ts).
private enum PlacedPhotos {
    /// With every text a parameter holds, which may name one.
    static func ids(in project: Record) -> Set<ExactString> {
        var ids = Set<ExactString>()
        func add(values: Record) {
            for value in values.entries.map(\.value) {
                if let text = value.text { ids.insert(text) }
                for item in (value.list ?? []).compactMap(\.record) { ids.formUnion(item.entries.filter { $0.key != "id" }.compactMap { $0.value.text }) }
            }
        }
        func add(box: Record) {
            if let photo = box.truthy("photo")?.text { ids.insert(photo) }
            add(values: box.record("params"))
        }
        add(values: project.record("params"))
        for sheet in (project.list("spreads") + [project["cover"] ?? .null]).compactMap(\.record) {
            for state in [sheet] + (["left", "right"] as [ExactString]).map(sheet.record("pages").record) {
                add(values: state.record("params"))
                for element in state.record("elements").entries.compactMap(\.value.record) { add(values: element.record("params")) }
                for box in state.record("boxes").entries.compactMap(\.value.record) { add(box: box) }
            }
            for item in sheet.list("displaced").compactMap(\.record) { add(box: item.record("state")) }
        }
        return ids
    }
}
