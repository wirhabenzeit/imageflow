import Foundation
import ImageFlowAgents
import ImageFlowBook
import ImageFlowBookCheck
import ImageFlowBookCore
import ImageFlowBookRules
import ImageFlowEditing

/// `check_book`, and what the other tools say of the drawn book (`check_book` in desktop/authoring-service.ts, desktop/check.ts).
extension AgentBook {
    /// What a check of the whole book as it is saved found, while that and what else its pages show stay the same.
    struct Baseline { let revision: String, looks: Int, report: Record, checks: AgentChecks, findings: [AgentDiagnostic] }

    public func check(_ asked: CheckBookArguments, by client: AgentCaller) async throws -> CheckBookResult {
        if asked.isByPageNumber, asked.expectedRevision == nil { throw AgentFailure("REVISION_REQUIRED", "Page-number previews require expectedRevision; spread IDs can be used without it.") }
        // Read once: the files are the agent's own, and nobody watches them.
        let files = try await session.current.snapshot.draft(asked.draft?.template)
        var result = try await inTurn { try await read { try await self.checked(asked, $0, files) } }
        await tellSuperseded(&result.superseded, result.revision)
        // A draft or fixtures are of another book than the one this agent asks about at other times: what it knows of that one is not listed again, and stays what it knows.
        let isOther = asked.draft != nil || asked.fixtures != nil, findings = result.diagnostics
        if asked.include?.contains(.occurrences) != true {
            let news = try reported.news(in: findings, for: client.session)
            result.diagnostics = news.listed
            if let unchanged = news.unchanged { result.more = AgentMap(result.more.entries.map { ($0.key.text, $0.value) } + [("diagnosticsUnchanged", unchanged)]) }
        }
        if let fixtures = asked.fixtures, let report = result.fixtures { result.fixtures = try reported.fixtures(report, of: fixtures, for: client.session, listsAll: asked.include?.contains(.occurrences) == true) }
        if !isOther { try reported.remember(findings, for: client.session) }
        // Last, so that what the book's own files have too was recognised.
        if let files { (result.diagnostics, result.fixtures) = (files.placing(result.diagnostics), result.fixtures.map(files.placing)) }
        return result
    }

    private func checked(_ asked: CheckBookArguments, _ reading: BookReading, _ files: TemplateDraft? = nil) async throws -> CheckBookResult {
        // Drafts follow the book like dry runs, except for a page number, whose page may now be in another spread.
        let follows = asked.draft != nil && !asked.isByPageNumber
        if let expected = asked.expectedRevision, !follows { try expect(expected, reading.book) }
        let types = asked.typescript == true ? await typecheck(files) : nil

        var reply: Record, draft: CheckBookResult.Draft?
        // A draft of the template has its own faults, and may mend those of the book's.
        var own: (template: AgentTemplate, bundle: URL?)?
        if let files { own = await window.template(with: files.files) }
        let (findings, checks) = own.map { ($0.template.outcome.findings, $0.template.outcome.checks) } ?? (reading.findings, reading.checks)
        if checks.declarations != .passed {
            reply = Record(["state": .text("error"), "diagnostics": .list(try findings.map { try AgentValue(encoding: $0).value }), "checks": try AgentValue(encoding: checks).value])
            if asked.draft != nil { draft = .init(applied: false) }
        } else {
            var book = reading.book, planned: EditReport?, declared: DefaultFormatDeclarations?
            if case .declared(let declarations)? = own?.template { declared = declarations }
            if let operations = asked.draft?.operations {
                let edit = ApplyBookChangesArguments(project: asked.project, expectedRevision: "", idempotencyKey: "", label: "", operations: try SpreadIDs(of: book).completing(operations), dryRun: true)
                do { (planned, book) = try await queue.draft(edit.edit, of: book, context: edit.facts(book, window), by: declared) } catch let refusal as EditRefusal { throw AgentFailure(refusal) }
            }
            draft = planned.map { CheckBookResult.Draft($0, of: book) } ?? (files == nil ? nil : .init(applied: true))
            reply = try await drawn(asked, book, planned.map(BookCheck.Draft.init) ?? (files == nil ? nil : .init(references: Record(), affectedSpreads: [])), reading.revision, template: own?.bundle).reply
        }
        draft?.template = files?.report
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

    private func typecheck(_ files: TemplateDraft?) async -> (report: CheckBookResult.Typecheck, diagnostics: [AgentDiagnostic]) {
        let started = ContinuousClock.now, types = await window.types(with: files?.files ?? [:])
        let elapsed = ((ContinuousClock.now - started) / .milliseconds(1)).rounded()
        return (.init(files: types.files, totalDiagnostics: Double(types.total), truncated: types.total > types.diagnostics.count, elapsedMs: elapsed), types.diagnostics)
    }

    // MARK: Drawing

    /// One check after the other, in the order they came: each draws a whole book. A call that is given up while it waits leaves at once, and with it its place among the calls of `AgentListener`;
    /// one that is given up as its turn comes does not begin, and passes the turn on.
    private func inTurn<Answer>(_ work: () async throws -> Answer) async throws -> Answer {
        try await checks.wait()
        defer { checks.end() }
        try Task.checkCancellation()
        return try await work()
    }

    /// `book` is drawn, which is that of `revision` or, with `draft`, made from it or drawn with another `template`.
    private func drawn(_ asked: CheckBookArguments, _ book: BookSnapshot, _ draft: BookCheck.Draft?, _ revision: String, template: URL? = nil) async throws -> BookCheck.Outcome {
        guard let looks = await window.looks() else { throw AgentFailure.closed }
        let known = baseline.flatMap { $0.revision == revision && $0.looks == looks ? $0 : nil }
        func json(_ asked: (some Encodable)?) throws -> Record? { try asked.flatMap { try AgentValue(encoding: $0).value.record } }
        let call = BookCheck.Call(preview: try json(asked.preview), inspect: try json(asked.inspect), fixtures: try json(asked.fixtures), cover: asked.cover, include: Set((asked.include ?? []).map { ExactString($0.rawValue) }),
                                  includesTemplate: asked.includeTemplate == true, draft: draft, baseline: known?.report, sizes: await window.originals(of: book).originals)
        let outcome = try await BookCheck(window: window, book: book, template: template).run(call)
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
        var fields = Record.of([("project", .text(ExactString(asked.project))), ("state", .text(ExactString(checked.state.rawValue))), ("checks", try AgentValue(encoding: checked.checks).value)])
        fields.set("revision", checked.revision.map { .text(ExactString($0)) } ?? .null)
        fields.set("diagnostics", .list(try checked.diagnostics.map { try AgentValue(encoding: $0).value }))
        if let superseded { fields.set("superseded", try AgentValue(encoding: superseded).value) }
        // `cover` of an answer is what the book's cover is; Electron's `true` for "these are its elements" fails its own schema.
        for entry in inspection?.entries ?? [] where entry.key != "cover" { fields.set(entry.key, entry.value) }
        return try AgentValue(.record(fields)).decoded()
    }
}

private extension BookSnapshot {
    func draft(_ folder: String?) throws -> TemplateDraft? { try folder.map { try TemplateDraft($0, in: self) } }
}
extension CheckBookArguments {
    /// The preview names its page by the number that is printed in the book.
    var isByPageNumber: Bool { if case .page? = preview?.target { return true } else { return false } }
}
extension CheckBookResult.Draft {
    /// `book`: as it would be.
    init(_ report: EditReport, of book: BookSnapshot) {
        let count = SpreadIDs(of: book).count(ifAllIn: report.affectedSpreads)
        self.init(applied: true, changes: report.messages, unchanged: report.unchanged.isEmpty ? nil : report.unchanged, affectedSpreads: count == nil ? report.affectedSpreads : nil, affectedSpreadCount: count,
                  renumbered: report.renumbered, references: AgentMap(report.references.map { ($0.name, $0.spread) }), reflow: report.reflow, affectedCover: report.affectsCover)
    }
}
private extension BookCheck.Draft {
    init(_ report: EditReport) {
        self.init(references: Record.of(report.references.map { (ExactString($0.name), .text(ExactString($0.spread))) }), affectedSpreads: report.affectedSpreads)
    }
}
