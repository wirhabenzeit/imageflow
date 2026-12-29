import Foundation
import ImageFlowBook
import ImageFlowPageChannel
import ImageFlowTemplateCompiler

/// What a window does for the sites of its book (`BookSites.observe`).
@MainActor
public struct SitesObserver {
    /// Shows the question, and is true if the user trusts the book.
    public var ask: (([String]) async -> Bool)?
    /// A word for the user, who is not asked.
    public var onNotice: ((String) -> Void)?

    public init() {}
}

/// Which sites the template of an open book may reach (ADR 0006). `TemplateGate` decides, from what the template declares and what the user allowed this book on this Mac; this
/// reads both, asks the user and has the session keep the answer. The pages are made with what came of it.
@MainActor
public final class BookSites {
    /// What every page of the book asks before it loads something.
    public let reachable = ReachableSites()
    /// The sites the template may reach: all that it declares, or none.
    public private(set) var allowed: [String] = []
    public var isAllowed: Bool { !allowed.isEmpty }

    private let observers = Observers<SitesObserver>()
    /// Attaches a window, until its token is cancelled or gone.
    public func observe(_ observer: SitesObserver) -> ObservationToken {
        defer { lookSoon() }
        return observers.add(observer)
    }
    /// `allowed` is another one.
    public var onChange: (() -> Void)?

    /// The hashes of the templates that ImageFlow ships or has shipped, which `build.sh` puts into the app.
    nonisolated private static let own: Set<String> = {
        let file = Bundle.main.appResource("own-templates.json")
        return Set((try? JSONDecoder().decode([String].self, from: Data(contentsOf: file))) ?? [])
    }()

    nonisolated public static func isOwn(_ hash: String) -> Bool { own.contains(hash) }

    private let session: BookSession
    private let declarations: TemplatePages
    private var gate = TemplateGate()
    private var isAsking = false, isEnded = false
    /// How often the user took the trust back, and whether that is being recorded.
    private var withdrawals = 0, isWithdrawing = false
    /// What was allowed since the book was opened, nil if nothing was. It holds from the answer on: a look that read the record before the answer was in it must not ask again. In
    /// a book that is only read, which keeps nothing, it holds until the book is closed.
    private var answered: [String]?
    private var looking: Task<Void, Never>?
    private var following: Task<Void, Never>?

    public init(_ session: BookSession, _ declarations: TemplatePages) {
        (self.session, self.declarations) = (session, declarations)
        following = Task { [weak self] in
            var known = await session.approvals
            for await _ in session.durability {
                let now = await session.approvals
                guard now != known else { continue }
                known = now
                self?.lookSoon()
            }
        }
    }

    public func end() {
        isEnded = true
        following?.cancel()
        looking?.cancel()
        observers.removeAll()
    }

    /// The user trusts the book no longer. It reaches nothing from here on, and they are asked again when it is opened the next time, or its template is another one.
    public func stopTrusting() async throws {
        // The gate first: no page starts another request while the rest is done, and nothing that has read the record before opens it again.
        withdrawals += 1
        isWithdrawing = true
        allowed = []
        reachable.set([])
        var isRecorded = false
        defer {
            isWithdrawing = false
            // Not recorded, the book is trusted as before, which the user is told.
            if !isRecorded { lookSoon() }
        }
        // Before the record is another one, which is looked at.
        if let template = await template() { gate.decline(template) }
        answered = nil
        try await session.stopTrustingTemplate()
        isRecorded = true
        onChange?()
    }

    /// The template or the record may be another one.
    public func lookSoon() { Task { await look() } }
    /// Returns once `allowed` is of the template as it is now. While what it declares cannot be read, as of a broken one, that is nothing.
    public func look() async {
        let before = looking
        let next = Task {
            await before?.value
            await decide()
        }
        looking = next
        await next.value
    }

    private func decide() async {
        guard !isEnded, !isWithdrawing else { return }
        let withdrawals = withdrawals, template = await template()
        var trust = TemplateTrust(await session.approvals)
        if let answered { trust = trust.trusting(answered) }
        guard !isEnded, withdrawals == self.withdrawals else { return }
        let step = gate.look(at: template, trust), isOther = step.allowed != allowed
        allowed = step.allowed
        reachable.set(allowed)
        if isOther { onChange?() }
        if !step.record.isEmpty { await keep(step.record, step.recordHash) }
        if let notice = step.notice { observers.each { $0.onNotice?(notice) } }
        if let template, !step.question.isEmpty { question(step.question, template) }
    }

    private func template() async -> TemplateSites? {
        guard let (bundle, declared) = try? await declarations.sites() else { return nil }
        var hash: String?
        if !declared.isEmpty { hash = await Task.detached { TemplateBundle.templateHash(of: bundle) }.value }
        return TemplateSites(hash: hash, declared: declared, isOwn: hash.map(Self.own.contains) ?? false)
    }

    /// The book does not wait for the answer. One question at a time: what comes meanwhile is looked at after it. One window asks. If it closes before the user has answered, that was no
    /// answer, and another one asks.
    private func question(_ sites: [String], _ template: TemplateSites) {
        guard !observers.isEmpty, !isAsking else { return }
        isAsking = true
        Task {
            var isTrusted = false
            while !isEnded, let window = observers.first {
                isTrusted = await observers.first { await $0.ask?(sites) } ?? false
                if window.isActive || isTrusted { break }
            }
            isAsking = false
            guard !isEnded else { return }
            if isTrusted { await keep(sites, template.hash) } else { gate.decline(template) }
            await look()
        }
    }
    private func keep(_ sites: [String], _ hash: String?) async {
        answered = (answered ?? []) + sites
        do { try await session.trustTemplate(sites, hash: hash) } catch {
            fputs("What the template of the book may reach could not be kept: \(error.localizedDescription)\n", stderr)
        }
    }
}
