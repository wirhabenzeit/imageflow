import Foundation
import ImageFlowBook
import ImageFlowBookCore

/// `fixtures` of `check_book` (`fixtureCheck` of desktop/authoring-service.ts): synthetic books in place of the user's, which stays as it is.
extension BookCheck {
    typealias Saved = (project: Record, photos: Record)

    /// `report` with what the fixtures of `template` found.
    func fixtures(_ report: Record, _ template: Record, _ saved: Saved, _ request: FixtureRequest) async throws -> Record {
        let end = ContinuousClock.now + fixtureBudget
        if let cover = request.cover { return try await coverFixtures(report, template, saved, request, cover, until: end) }
        let plan = try FixturePlan(request, of: template)
        var tally = Tally(), reports: [Value] = [], skipped = plan.skipped, formats: [ExactString] = []
        for format in plan.cells.isEmpty ? [] : plan.formats {
            if .now >= end {
                skipped.append(FixturePlan.skip(format: format, "The fixture time budget ran out before this format; check it separately."))
                continue
            }
            formats.append(format)
            let layouts = template.record("spreads"), fitting = plan.cells.filter { FixturePlan.fits(FixtureLayout(layouts.record($0.layout)), format, in: template) }
            let sheet = plan.preview.flatMap { $0.format == format ? $0 : nil }, wanted = sheet?.cells.filter { cell in fitting.contains { $0.spread == cell.spread } } ?? []
            let run = FormatRun(template: template, saved: saved, format: format, values: request.values, sheet: sheet?.options, end: end)
            tally.outcomes = [:]
            try await draw(fitting, showing: wanted, run, &tally)
            // An image is still useful when fixtures that fail are left out of the sheet that was asked for.
            if tally.image == nil, .now < end {
                let shown = wanted.filter { ["passed", "warnings", "errors"].contains(tally.outcomes[$0.spread]?.string("state") ?? "") }
                if !shown.isEmpty { tally.image = try await check(run.subject(of: shown, book), preview: run.request(showing: shown))["image"] }
            }
            reports += fitting.compactMap { tally.outcomes[$0.spread].map(Value.record) }
        }
        return Self.filling(report, image: tally.image, matrix: (plan.layouts, formats, plan.cases, request.values), skipped, reports, FixtureFindings.joiningFormats(tally.findings),
                            notEvaluated: FixtureFindings.notEvaluated)
    }

    /// The drawings of one format.
    private struct FormatRun {
        let template: Record, saved: Saved, format: ExactString, values: FixtureValues
        /// Of the contact sheet; nil when it shows another format, or none is wanted.
        let sheet: Record?
        let end: ContinuousClock.Instant

        func subject(of cells: [FixtureCell], _ book: BookSnapshot, coverPages: Value? = nil) throws -> Subject {
            let made = try FixtureBook(of: saved, template, format, cells, values, coverPages: coverPages)
            // It has the files of the open book besides its own: what of them it does not name is not drawn.
            var documents = book.documents.merging(made.documents) { $1 }
            documents["project.json"] = Value.record(made.project).data
            documents["photos.json"] = Value.record(made.photos).data
            let synthetic = BookSnapshot(revision: book.revision, folder: book.folder, bookID: book.bookID, documents: documents, resources: book.resources)
            return Subject(project: made.project, mark: "fixture", synthetic: (synthetic, made.marking))
        }
        func request(showing cells: [FixtureCell]) -> Record? {
            guard let sheet, !cells.isEmpty else { return nil }
            return Record(["target": .record(Record(["spreads": .list(cells.map { .text($0.spread) }), "columns": sheet["columns"]])), "bounds": sheet["bounds"], "maxEdge": sheet["maxEdge"],
                           "format": sheet["format"], "guides": sheet["guides"], "labels": sheet["labels"]])
        }
    }
    private struct Tally {
        /// `FixtureCellReport` of each cell, by its spread.
        var outcomes: [ExactString: Record] = [:]
        var findings: [Value] = [], image: Value?
        /// How often a part of the fixtures was drawn on its own.
        var isolations = 0
    }

    /// Draws `cells` in one book, and those that fail apart from the others. `isolating`: why these are drawn on their own, which is their outcome where there is no time left.
    private func draw(_ cells: [FixtureCell], showing shown: [FixtureCell], isolating reason: String? = nil, _ run: FormatRun, _ tally: inout Tally) async throws {
        if cells.isEmpty { return }
        if let reason {
            if tally.isolations >= FixtureLimits.isolationRenders || .now >= run.end {
                for cell in cells { tally.outcomes[cell.spread] = FixtureFindings.report(cell, run.format).with(["state": .text("not-isolated"), "message": .string(reason)]) }
                return
            }
            tally.isolations += 1
        }
        let result = try await check(run.subject(of: cells, book), preview: run.request(showing: shown)), diagnostics = result.list("diagnostics")
        if result["state"] == .text("ready") {
            let found = FixtureFindings.own(diagnostics, cells, run.format)
            tally.findings += found
            for cell in cells { tally.outcomes[cell.spread] = FixtureFindings.report(cell, run.format, found) }
            tally.image = result["image"] ?? tally.image
            return
        }
        let failures = FixtureFindings.own(diagnostics.filter { $0.record?.string("code") == "layout-render-failed" }, cells, run.format)
        if !failures.isEmpty {
            tally.findings += failures
            for cell in cells {
                guard let failure = failures.last(where: { FixtureFindings.isOf(cell, $0) })?.record else { continue }
                tally.outcomes[cell.spread] = FixtureFindings.report(cell, run.format, failures).with(["state": .text("failed"), "message": failure["message"]])
            }
            func isLeft(_ cell: FixtureCell) -> Bool { tally.outcomes[cell.spread] == nil }
            let rest = cells.filter(isLeft), restShown = shown.filter(isLeft)
            return try await draw(rest, showing: restShown, isolating: "Rendered together with a failing fixture; the isolation budget ran out.", run, &tally)
        }
        // The book failed without naming a layout, for example in anchors(): half of it at a time.
        let message = diagnostics.first?.record?.string("message") ?? "The fixture book could not be rendered."
        if cells.count == 1 {
            let cell = cells[0]
            tally.outcomes[cell.spread] = FixtureFindings.report(cell, run.format).with(["state": .text("failed"), "errors": .number(1), "codes": .list([.text("fixture-render-failed")]), "message": .string(message)])
            tally.findings.append(.record(Record(["code": .text("fixture-render-failed"), "stage": .text("render"), "severity": .text("error"), "message": .string(message),
                                                  "location": .record(Record(["where": .string("Fixture · " + cell.label)])), "fixture": FixtureFindings.name(cell, run.format)])))
            return
        }
        let why = "A fixture book containing this fixture failed and the isolation budget ran out: " + message, half = (cells.count + 1) / 2
        try await draw(Array(cells.prefix(half)), showing: [], isolating: why, run, &tally)
        try await draw(Array(cells.dropFirst(half)), showing: [], isolating: why, run, &tally)
    }

    /// Each case of a cover is a book of its own.
    private func coverFixtures(_ report: Record, _ template: Record, _ saved: Saved, _ request: FixtureRequest, _ cover: FixtureRequest.Cover, until end: ContinuousClock.Instant) async throws -> Record {
        let plan = try FixturePlan(cover: cover, request, of: template), format = plan.formats[0]
        let run = FormatRun(template: template, saved: saved, format: format, values: request.values, sheet: nil, end: end)
        var reports: [Value] = [], findings: [Value] = []
        for cell in plan.cells {
            if .now >= end {
                reports.append(.record(FixtureFindings.report(cell, format).with(["state": .text("not-isolated"), "message": .text("The fixture time budget ran out.")])))
                continue
            }
            let result = try await check(run.subject(of: [cell], book, coverPages: cover.pages))
            let own = result.list("diagnostics").compactMap(\.record).filter { $0.string("code") != "photo-resolution-low" }.map { finding in
                Value.record(finding.with(["location": .record(finding.record("location").with(["cover": .bool(true), "where": .string("Fixture · " + cell.label)])), "fixture": FixtureFindings.name(cell, format)]))
            }
            findings += own
            let summary = FixtureFindings.report(cell, format, own)
            reports.append(.record(result["state"] == .text("error") ? summary.with(["state": .text("failed")]) : summary))
        }
        return Self.filling(report, cover: cover.pages, matrix: (plan.layouts, [format], plan.cases, request.values), plan.skipped, reports, findings,
                            notEvaluated: ["Interior layout and page sequence.", "Photo resolution with the book’s actual originals.", "Print preflight."])
    }

    /// `report` with its `FixtureReport`.
    private static func filling(_ report: Record, cover: Value? = nil, image: Value? = nil, matrix: (layouts: [ExactString], formats: [ExactString], cases: [FixtureCase], values: FixtureValues), _ skipped: [Value],
                                _ cells: [Value], _ findings: [Value], notEvaluated: [String]) -> Record {
        func count(_ state: String) -> Int { cells.filter { $0.record?.string("state") == state }.count }
        let failed = count("failed"), notIsolated = count("not-isolated")
        let tested = Record(["layouts": .list(matrix.layouts.map(Value.text)), "formats": .list(matrix.formats.map(Value.text)), "cases": .list(matrix.cases.map { .string($0.rawValue) })]).with(matrix.values.record)
        let coverage = Record(["planned": .count(cells.count), "rendered": .count(cells.count - failed - notIsolated), "failed": .count(failed), "notIsolated": .count(notIsolated), "skipped": .list(skipped)])
        let fixtures = Record(["cover": cover.map { .record(Record(["interiorPages": $0])) }, "synthetic": .bool(true), "committed": .bool(false), "revision": .null, "matrix": .record(tested),
                               "coverage": .record(coverage), "cells": .list(cells), "diagnostics": .list(Array(findings.prefix(FixtureLimits.diagnostics))),
                               "diagnosticsTruncated": .bool(findings.count > FixtureLimits.diagnostics), "notEvaluated": .list(notEvaluated.map(Value.string))])
        let checked: Value = .text(cells.isEmpty ? "not-run" : notIsolated > 0 ? "failed" : "completed")
        return report.with(["image": image ?? report["image"], "checks": .record(report.record("checks").with(["fixtures": checked])), "fixtures": .record(fixtures)])
    }
}

/// What is said of fixtures (desktop/fixtures.ts). Their findings name the layout, the case and the format in place of a spread.
enum FixtureFindings {
    static let notEvaluated = [
        "Photo resolution: synthetic photos stand in for real originals, so photo-resolution-low findings are omitted.",
        "Page count, page sequence, book ends and layouts that do not fit the format: fixture books place layouts side by side regardless of span.",
        "Anchors declared on other spreads, document parameter and book-level findings: see the saved-book diagnostics.",
        "Parameters other than strings and files keep their declared defaults, or the values in params and document; crops use the default fill.",
        "File parameters get valid synthetic files only for types with built-in samples (" + FixtureFiles.extensions.joined(separator: ", ") + "); others stay unassigned except in malformed-files.",
        "Text continuation from the saved book: each fixture flows its own synthetic Markdown.",
        "Print preflight.",
    ]
    /// Of the arrangement of the synthetic book rather than of the layout under test.
    private static let ignored: Set<String> = ["page-sequence", "layout-format-mismatch", "photo-resolution-low", "anchor-missing", "anchor-ambiguous", "project-input", "format-unavailable"]

    static func name(_ cell: FixtureCell, _ format: ExactString) -> Value { .record(Record(["layout": .text(cell.layout), "case": .string(cell.fixture.rawValue), "format": .text(format)])) }
    static func isOf(_ cell: FixtureCell, _ finding: Value) -> Bool {
        let fixture = finding.record?.record("fixture")
        return fixture?["layout"] == .text(cell.layout) && fixture?.string("case") == cell.fixture.rawValue
    }

    /// `fixtureFindings`: those on the spreads of `cells`.
    static func own(_ diagnostics: [Value], _ cells: [FixtureCell], _ format: ExactString) -> [Value] {
        let bySpread = Dictionary(cells.map { ($0.spread, $0) }) { $1 }
        return diagnostics.compactMap(\.record).compactMap { diagnostic in
            let location = diagnostic.record("location")
            guard let cell = location["spread"]?.text.flatMap({ bySpread[$0] }), !ignored.contains(diagnostic.string("code") ?? "") else { return nil }
            var finding = diagnostic.with(["location": .record(location.without("spread", "where").with(["where": .string("Fixture · " + cell.label)])), "fixture": name(cell, format)])
            if diagnostic.string("code") == "text-overflow" {
                finding.set("suggestion", .text("Synthetic text overflowed this layout. In a book, continue the flow on another spread with a Markdown box; check how the overflowing box ends in the fixture image."))
                if let details = finding["details"]?.record { finding.set("details", .record(details.without("path"))) }
            }
            return .record(finding)
        }
    }

    /// `cellReport`.
    static func report(_ cell: FixtureCell, _ format: ExactString, _ findings: [Value] = []) -> Record {
        let own = findings.filter { isOf(cell, $0) && $0.record?.record("fixture")["format"] == .text(format) }.compactMap(\.record)
        let errors = own.filter { $0["severity"] == .text("error") }.count, warnings = own.count - errors
        return Record(["layout": .text(cell.layout), "case": .string(cell.fixture.rawValue), "format": .text(format), "label": .string(cell.label),
                       "state": .text(errors > 0 ? "errors" : warnings > 0 ? "warnings" : "passed"), "errors": .count(errors), "warnings": .count(warnings),
                       "codes": .list(own.compactMap { $0["code"]?.text }.unique.map(Value.text))])
    }

    /// `mergeFormatFindings`: a finding that is the same in several formats once, with the formats it was found in. What was measured differs from format to format: it is that of
    /// the first. Several findings of one format can be alike; each of another format joins the first of them that does not have it yet, so none is lost.
    static func joiningFormats(_ findings: [Value]) -> [Value] {
        var kinds: [[Record]] = [], places: [ExactString: Int] = [:]
        func formats(_ finding: Record) -> [Value] { finding.record("fixture")["formats"]?.list ?? [finding.record("fixture")["format"] ?? .null] }
        for finding in findings.compactMap(\.record) {
            let fixture = finding.record("fixture"), format = fixture["format"] ?? .null, details = finding.record("details")
            let measured = AgentFailure.record(details.entries.map { ($0.key, $0.value.number == nil ? $0.value : .number(0)) })
            let kind = ExactString(String(decoding: Value.list([.record(fixture.without("format", "formats")), .record(finding.without("fixture", "details", "message")),
                                                                .string(withoutNumbers(finding.string("message") ?? "")), .record(measured)]).data, as: UTF8.self))
            guard let place = places[kind] else {
                places[kind] = kinds.count
                kinds.append([finding])
                continue
            }
            // The same twice in one format is one.
            if kinds[place].contains(where: { formats($0).contains(format) && $0["message"] == finding["message"] && $0["details"] == finding["details"] }) { continue }
            guard let known = kinds[place].firstIndex(where: { !formats($0).contains(format) }) else { kinds[place].append(finding); continue }
            kinds[place][known] = kinds[place][known].setting(["fixture", "formats"], .list(formats(kinds[place][known]) + [format]))
        }
        return kinds.flatMap { $0 }.map(Value.record)
    }
    private static func withoutNumbers(_ message: String) -> String { message.replacing(#/[0-9]+(?:\.[0-9]+)?/#, with: "#") }
}
