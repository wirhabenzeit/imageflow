import Foundation

// The layout picker's state of a sheet.

struct LayoutsState: Equatable {
    let spreadId: String
    let page: String?
    let current: String?
    let previewKey: String
    let batchRenderURL: String
    let choices: [LayoutChoice]
}

struct LayoutChoice: Equatable {
    let id: String
    let label: String
    let allowed: Bool
    let span: String
    let consequence: String
    let aspectRatio: Double
}

extension LayoutChoice: Identifiable {}

extension LayoutsState {
    static let empty = LayoutsState(spreadId: "", page: nil, current: nil, previewKey: "", batchRenderURL: "", choices: [])
}
