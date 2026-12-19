import Foundation

struct LayoutChoice: Codable, Equatable, Identifiable {
    let id: String
    let label: String
    let allowed: Bool
    let span: String
    let consequence: String
    let aspectRatio: Double
}

struct LayoutsState: Codable, Equatable {
    let spreadId: String
    let page: String?
    let current: String?
    let previewKey: String
    let batchRenderURL: String
    let choices: [LayoutChoice]

    static let empty = LayoutsState(spreadId: "", page: nil, current: nil, previewKey: "", batchRenderURL: "", choices: [])
}
