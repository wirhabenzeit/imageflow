import CoreGraphics
import Observation

/// The layouts that a sheet can switch to.
public struct LayoutsState: Equatable, Sendable {
    public let spreadId: String, page: String?, current: String?
    public let previewKey: String, batchRenderURL: String
    public let choices: [LayoutChoice]

    public init(spreadId: String, page: String?, current: String?, previewKey: String, batchRenderURL: String, choices: [LayoutChoice]) {
        (self.spreadId, self.page, self.current) = (spreadId, page, current)
        (self.previewKey, self.batchRenderURL, self.choices) = (previewKey, batchRenderURL, choices)
    }
    public static let empty = LayoutsState(spreadId: "", page: nil, current: nil, previewKey: "", batchRenderURL: "", choices: [])
}

public struct LayoutChoice: Equatable, Identifiable, Sendable {
    public let id: String, label: String
    public let allowed: Bool
    /// `spread` or `page`
    public let span: String
    public let consequence: String
    public let aspectRatio: Double

    public init(id: String, label: String, allowed: Bool, span: String, consequence: String, aspectRatio: Double) {
        (self.id, self.label, self.allowed) = (id, label, allowed)
        (self.span, self.consequence, self.aspectRatio) = (span, consequence, aspectRatio)
    }
}

/// What the layout picker shows: the layouts of a sheet, and a drawing of the sheet in each of them. On another sheet the choices, their labels and what a click does are that sheet's
/// at once, while the tiles keep the drawings of the last one until its own can replace them all in one step.
@MainActor @Observable
public final class LayoutPickerModel {
    /// What a tile shows of its choice.
    public enum Look: String {
        case preview
        /// The preview of the same layout on the sheet before.
        case earlier
        /// Nothing: the sheet before had no such layout, and the previews are about to come.
        case empty
        /// A grey card with a symbol: nothing is there to show.
        case placeholder
    }
    /// How long the previews of another sheet stand in.
    static let patience: Duration = .seconds(2)

    public private(set) var state = LayoutsState.empty
    /// The previews by the ID of their choice.
    public private(set) var images: [String: CGImage] = [:]
    /// What the tiles showed on the sheet before, by the same IDs, while the previews of this one are drawn. Nil when they have come, or do not come soon.
    private var earlier: [String: CGImage]?
    @ObservationIgnored private var waiting: Task<Void, Never>?
    /// Of an allowed layout that is not the current one.
    @ObservationIgnored public var onChoose: ((String) -> Void)?
    /// How wide the grid is, for the checks.
    @ObservationIgnored public var width: CGFloat = 0

    public init() {}

    /// `images`: the previews of the sheet if they are there already. Without them the tiles of the same sheet keep what they show.
    public func apply(_ state: LayoutsState, images: [String: CGImage]?) {
        let isSameSheet = state.spreadId == self.state.spreadId && state.page == self.state.page
        if self.state != state { self.state = state }
        if let images {
            keepEarlier(nil)
            self.images = images
        } else if !isSameSheet {
            let shown = (earlier ?? [:]).merging(self.images) { $1 }
            keepEarlier(shown.isEmpty ? nil : shown)
            self.images = [:]
        }
    }

    /// Previews that were drawn just now. Those of a sheet that is left are ignored.
    public func applyImages(_ images: [String: CGImage], for previewKey: String) {
        guard !previewKey.isEmpty, previewKey == state.previewKey, !images.isEmpty else { return }
        keepEarlier(nil)
        self.images.merge(images) { $1 }
    }

    private func keepEarlier(_ images: [String: CGImage]?) {
        waiting?.cancel()
        waiting = nil
        earlier = images
        guard images != nil else { return }
        waiting = Task { [weak self] in
            try? await Task.sleep(for: Self.patience)
            if !Task.isCancelled { self?.keepEarlier(nil) }
        }
    }

    func choose(_ choice: LayoutChoice) {
        if choice.allowed, choice.id != state.current { onChoose?(choice.id) }
    }

    func look(of id: String) -> (look: Look, image: CGImage?) {
        if let image = images[id] { return (.preview, image) }
        guard let earlier else { return (.placeholder, nil) }
        return earlier[id].map { (.earlier, $0) } ?? (.empty, nil)
    }

    // For the checks.
    public var looks: [String: Look] { Dictionary(state.choices.map { ($0.id, look(of: $0.id).look) }) { $1 } }
    public var renderedTileCount: Int { state.choices.count { images[$0.id] != nil } }
}
