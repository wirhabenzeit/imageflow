import Foundation

// The layout picker's state of a sheet.

public struct LayoutsState: Equatable {
    public let spreadId: String
    public let page: String?
    public let current: String?
    public let previewKey: String
    public let batchRenderURL: String
    public let choices: [LayoutChoice]

    public init(spreadId: String, page: String?, current: String?, previewKey: String, batchRenderURL: String, choices: [LayoutChoice]) {
        self.spreadId = spreadId
        self.page = page
        self.current = current
        self.previewKey = previewKey
        self.batchRenderURL = batchRenderURL
        self.choices = choices
    }
}

public struct LayoutChoice: Equatable {
    public let id: String
    public let label: String
    public let allowed: Bool
    public let span: String
    public let consequence: String
    public let aspectRatio: Double

    public init(id: String, label: String, allowed: Bool, span: String, consequence: String, aspectRatio: Double) {
        self.id = id
        self.label = label
        self.allowed = allowed
        self.span = span
        self.consequence = consequence
        self.aspectRatio = aspectRatio
    }
}

extension LayoutChoice: Identifiable {}

extension LayoutsState {
    public static let empty = LayoutsState(spreadId: "", page: nil, current: nil, previewKey: "", batchRenderURL: "", choices: [])
}
