import Foundation
import ImageFlowAgents
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowBookRules
import ImageFlowEditing

/// `check_book`, and what the other tools say of the drawn book (`check_book` in desktop/authoring-service.ts, desktop/check.ts).
extension AgentBook {
    /// What a check of the whole book as it is saved found, while that and what else its pages show stay the same.
    struct Baseline { let revision: String, looks: Int, report: Record, checks: AgentChecks, findings: [AgentDiagnostic] }

    public func check(_ asked: CheckBookArguments, by client: AgentCaller) async throws -> CheckBookResult {
        if asked.isByPageNumber, asked.expectedRevision == nil { throw AgentFailure("REVISION_REQUIRED", "Page-number previews require expectedRevision; spread IDs can be used without it.") }
        var result = try await inTurn { try await read { try await self.checked(asked, $0) } }
        await tellSuperseded(&result.superseded, result.revision)
        // A draft or fixtures are of another book than the one this agent asks about at other times.
        let isOther = asked.draft != nil || asked.fixtures != nil, findings = result.diagnostics
        if !isOther, asked.include?.contains(.occurrences) != true {
            let news = try reported.news(in: findings, for: client.session)
            result.diagnostics = news.listed
            if let unchanged = news.unchanged { result.more = AgentMap(result.more.entries.map { ($0.key.text, $0.value) } + [("diagnosticsUnchanged", unchanged)]) }
        }
        if !isOther { try reported.remember(findings, for: client.session) }
        return result
    }

    private func checked(_ asked: CheckBookArguments, _ reading: BookReading) async throws -> CheckBookResult {
        // Drafts follow the book like dry runs, except for a page number, whose page may now be in another spread.
        let follows = asked.draft != nil && !asked.isByPageNumber
        if let expected = asked.expectedRevision, !follows { try expect(expected, reading.book) }
        let types = asked.typescript == true ? await typecheck() : nil

        var reply: Record, draft: CheckBookResult.Draft?
        if !reading.isDrawable {
            reply = Record(["state": .text("error"), "diagnostics": .list(try reading.findings.map { try AgentValue(encoding: $0).value }), "checks": try AgentValue(encoding: reading.checks).value])
            if asked.draft != nil { draft = .init(applied: false) }
        } else {
            var book = reading.book, planned: EditReport?
            if let operations = asked.draft?.operations {
                let edit = ApplyBookChangesArguments(project: asked.project, expectedRevision: "", idempotencyKey: "", label: "", operations: operations, dryRun: true)
                do { (planned, book) = try await queue.draft(edit.edit, of: book, context: edit.facts(book, window)) } catch let refusal as EditRefusal { throw AgentFailure(refusal) }
            }
            draft = planned.map(CheckBookResult.Draft.init)
            reply = try await drawn(asked, book, planned, reading.revision).reply
        }
        reply.set("revision", .text(ExactString(reading.revision)))
        if let fixtures = reply["fixtures"]?.record { reply.set("fixtures", .record(fixtures.setting(["revision"], .text(ExactString(reading.revision))))) }
        var result: CheckBookResult = try AgentValue(.record(reply)).decoded()
        result.draft = draft
        if let types {
            result.typecheck = types.report
            result.checks.typescript = types.report.totalDiagnostics == 0 ? .passed : .failed
            result.diagnostics = types.diagnostics + result.diagnostics
        }
        if follows, let expected = asked.expectedRevision, expected != reading.revision {
            (result.revisionMoved, result.notice) = Self.moved(from: expected, to: reading.revision)
        }
        return result
    }
    /// For a plan of the book as it is, when the agent knows an older one.
    static func moved(from expected: String, to current: String) -> (AgentRevisionMoved, String) {
        (AgentRevisionMoved(expectedRevision: expected, revision: current),
         "The book changed after expectedRevision, for example through an edit in ImageFlow, so this was planned at the current revision. Review the result; to save, pass revision as expectedRevision.")
    }
    /// The book was saved again while it was drawn: the answer is of the revision it names.
    private func tellSuperseded(_ superseded: inout AgentSuperseded?, _ revision: String?) async {
        let now = await self.revision(of: session.current.snapshot)
        if now != revision { superseded = AgentSuperseded(revision: now) }
    }

    private func typecheck() async -> (report: CheckBookResult.Typecheck, diagnostics: [AgentDiagnostic]) {
        let started = ContinuousClock.now, types = await window.types()
        let elapsed = ((ContinuousClock.now - started) / .milliseconds(1)).rounded()
        return (.init(files: types.files, totalDiagnostics: Double(types.total), truncated: types.total > types.diagnostics.count, elapsedMs: elapsed), types.diagnostics)
    }

    // MARK: Drawing

    /// One check after the other: each draws a whole book. A call that is given up while it waits does not begin.
    private func inTurn<Answer>(_ work: () async throws -> Answer) async throws -> Answer {
        while isChecking { await withCheckedContinuation { waitingToCheck.append($0) } }
        isChecking = true
        defer {
            isChecking = false
            let waiting = waitingToCheck
            waitingToCheck = []
            for one in waiting { one.resume() }
        }
        try Task.checkCancellation()
        return try await work()
    }

    /// `book` is drawn, which is that of `revision` or, with `draft`, made from it.
    private func drawn(_ asked: CheckBookArguments, _ book: BookSnapshot, _ draft: EditReport?, _ revision: String) async throws -> BookCheck.Outcome {
        guard let looks = await window.looks() else { throw AgentFailure.closed }
        let known = baseline.flatMap { $0.revision == revision && $0.looks == looks ? $0 : nil }
        let facts = await window.originals(of: book).facts
        let originals = facts.isEmpty ? nil : try JSONParser.parse(facts).object?.object("originals").map(Record.init)
        func json(_ asked: (some Encodable)?) throws -> Record? { try asked.flatMap { try AgentValue(encoding: $0).value.record } }
        let call = BookCheck.Call(preview: try json(asked.preview), inspect: try json(asked.inspect), fixtures: try json(asked.fixtures), cover: asked.cover, include: Set((asked.include ?? []).map { ExactString($0.rawValue) }),
                                  includesTemplate: asked.includeTemplate == true, draft: draft.map(BookCheck.Draft.init), baseline: known?.report, sizes: originals ?? Record())
        let outcome = try await BookCheck(window: window, book: book).run(call)
        // What was drawn is what the pages show only if that stayed the same meanwhile.
        if let report = outcome.baseline, let findings = outcome.findings, await window.looks() == looks {
            baseline = Baseline(revision: revision, looks: looks, report: report, checks: try AgentValue(report["checks"] ?? .null).decoded(), findings: try AgentValue(.list(findings)).decoded())
        }
        return outcome
    }

    /// `reading` with what a check of the book has to say of it, which is made for it unless there is one. As it is where nothing can be drawn.
    func drawn(_ reading: BookReading, for project: String) async throws -> BookReading {
        guard reading.isDrawable, let looks = await window.looks() else { return reading }
        var reading = reading
        if baseline?.revision != reading.revision || baseline?.looks != looks {
            let outcome = try await inTurn { () async throws -> BookCheck.Outcome? in
                // The one before in the line may have been for the same.
                if baseline?.revision == reading.revision, await window.looks() == baseline?.looks { return nil }
                return try await drawn(CheckBookArguments(project: project), reading.book, nil, reading.revision)
            }
            if let outcome {
                reading.checks = try AgentValue(outcome.reply["checks"] ?? .null).decoded()
                reading.findings += try AgentValue(outcome.reply["diagnostics"] ?? .list([])).decoded(as: [AgentDiagnostic].self)
                return reading
            }
        }
        if let baseline {
            reading.checks = baseline.checks
            reading.findings += baseline.findings
        }
        return reading
    }

    // MARK: inspect_book, view elements

    func elements(_ asked: InspectBookArguments) async throws -> InspectBookResult {
        let check = CheckBookArguments(project: asked.project, inspect: .init(offset: asked.offset, limit: asked.limit ?? 30, spread: asked.spread, page: asked.page, box: asked.box,
                                                                             element: asked.element, cover: asked.cover))
        var superseded: AgentSuperseded?
        let checked = try await inTurn { try await read { try await self.checked(check, $0) } }
        await tellSuperseded(&superseded, checked.revision)
        let inspection = checked.more["render"]?.value.record?["inspection"]?.record
        var fields = AgentFailure.record([("project", .text(ExactString(asked.project))), ("state", .text(ExactString(checked.state.rawValue))), ("checks", try AgentValue(encoding: checked.checks).value)])
        fields.set("revision", checked.revision.map { .text(ExactString($0)) } ?? .null)
        fields.set("diagnostics", .list(try checked.diagnostics.map { try AgentValue(encoding: $0).value }))
        if let superseded { fields.set("superseded", try AgentValue(encoding: superseded).value) }
        // `cover` of an answer is what the book's cover is; Electron's `true` for "these are its elements" fails its own schema.
        for entry in inspection?.entries ?? [] where entry.key != "cover" { fields.set(entry.key, entry.value) }
        return try AgentValue(.record(fields)).decoded()
    }
}

extension CheckBookArguments {
    /// The preview names its page by the number that is printed in the book.
    var isByPageNumber: Bool { if case .page? = preview?.target { return true } else { return false } }
}
extension CheckBookResult.Draft {
    init(_ report: EditReport) {
        self.init(applied: true, changes: report.messages, unchanged: report.unchanged.isEmpty ? nil : report.unchanged, affectedSpreads: report.affectedSpreads, renumbered: report.renumbered,
                  references: AgentMap(report.references.map { ($0.name, $0.spread) }), reflow: report.reflow, affectedCover: report.affectsCover)
    }
}
private extension BookCheck.Draft {
    init(_ report: EditReport) {
        self.init(references: AgentFailure.record(report.references.map { (ExactString($0.name), .text(ExactString($0.spread))) }), affectedSpreads: report.affectedSpreads)
    }
}
