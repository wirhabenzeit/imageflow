import ImageFlowBookCore
import ImageFlowConcurrency
import ImageFlowEditing
import ImageFlowUI

/// Reads the panels of one window again once what they show is out of date, whatever made it so (`BookWorkspace.outdated`): another selection, which the workspace sees itself, a change of the book, or
/// news of the template and the page. Nobody else has to ask for it, and what comes together is read once. An answer is shown if the workspace still takes it.
@MainActor
public final class PanelReader {
    /// Where the answers go.
    public struct Panels {
        public var sheets: (ShownSheets) -> Void
        public var layouts: (PanelAnswer<LayoutsState>) -> Void
        public var inspector: (PanelAnswer<InspectorForm>) -> Void
        public var kept: (PanelAnswer<KeptContent>, _ sheet: String) -> Void
        public var bookSettings: (PanelAnswer<InspectorForm>) -> Void
        /// The book has no sheet for the panels to be about.
        public var noSheet: () -> Void
        /// Whether the layouts are of use now that their tiles can be drawn.
        public var needsTiles: () -> Bool

        public init(sheets: @escaping (ShownSheets) -> Void, layouts: @escaping (PanelAnswer<LayoutsState>) -> Void, inspector: @escaping (PanelAnswer<InspectorForm>) -> Void,
                    kept: @escaping (PanelAnswer<KeptContent>, _ sheet: String) -> Void, bookSettings: @escaping (PanelAnswer<InspectorForm>) -> Void, noSheet: @escaping () -> Void, needsTiles: @escaping () -> Bool) {
            (self.sheets, self.layouts, self.inspector, self.kept, self.bookSettings, self.noSheet, self.needsTiles) = (sheets, layouts, inspector, kept, bookSettings, noSheet, needsTiles)
        }
    }

    private let workspace: BookWorkspace, source: SwiftPanels, panels: Panels
    private var follower: Follower?
    private var hasEnded = false

    public init(_ workspace: BookWorkspace, _ source: SwiftPanels, _ panels: Panels) {
        (self.workspace, self.source, self.panels) = (workspace, source, panels)
        source.onNews = { [weak self] in self?.hear($0) }
        follower = Follower(of: { workspace.outdated }) { [weak self] in self?.read($0) }
    }
    /// The window goes: nothing is read for it any more, and no answer shown.
    public func end() {
        hasEnded = true
        follower?.end()
        source.end()
    }

    private func hear(_ news: PanelNews) {
        switch news {
        case .template: workspace.outdate(Set(WorkspacePanel.allCases))
        case .names: workspace.outdate([.sheets])
        case .marks: workspace.outdate([.inspector])
        case .tiles: if panels.needsTiles() { workspace.outdate([.layouts]) }
        }
    }
    /// Each reading takes its panel from those that are out of date.
    private func read(_ outdated: Set<WorkspacePanel>) {
        for panel in outdated.sorted(by: { $0.order < $1.order }) {
            switch panel {
            case .sheets:
                ask(panel) { try await $0.sheets() } show: { $0.sheets($1) }
            case .bookSettings:
                ask(panel) { try await $0.bookSettings() } show: { $0.bookSettings($1) }
            case .layouts, .inspector, .kept:
                guard let sheet = workspace.requestedSheetID else { nothing(for: panel); continue }
                let page = workspace.requestedPage
                switch panel {
                case .layouts: ask(panel, sheet, page) { try await $0.layouts(of: sheet, page: page) } show: { $0.layouts($1) }
                case .kept: ask(panel, sheet, page) { try await $0.kept(of: sheet) } show: { $0.kept($1, sheet) }
                default:
                    // With the photo that is selected there, if there is one.
                    let photo = workspace.selectedPhoto.flatMap { $0.spread == sheet ? PhotoPlace(page: $0.page, box: $0.box, attached: $0.attached) : nil }
                    ask(panel, sheet, page) { try await $0.inspector(of: sheet, page: page, photo: photo) } show: { $0.inspector($1) }
                }
            }
        }
    }
    /// A panel about a sheet, and there is none.
    private func nothing(for panel: WorkspacePanel) {
        guard workspace.takes(workspace.read(panel)), panel == .layouts, workspace.sheets?.ids.isEmpty == true else { return }
        panels.noSheet()
    }
    private func ask<Answer>(_ panel: WorkspacePanel, _ sheet: String? = nil, _ page: PageSide? = nil, _ question: @escaping @MainActor (SwiftPanels) async throws -> Answer?,
                             show: @escaping @MainActor (Panels, Answer) -> Void) {
        let reading = workspace.read(panel, of: sheet, page: page), source = source
        Task { [weak self] in
            guard let answer = try? await question(source), let self, !hasEnded, workspace.takes(reading) else { return }
            show(panels, answer)
        }
    }
}

private extension WorkspacePanel {
    /// The sheets first: the others are about one of them.
    var order: Int { Self.allCases.firstIndex(of: self)! }
}
