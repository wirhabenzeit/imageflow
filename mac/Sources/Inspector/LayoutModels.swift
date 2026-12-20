import Foundation

// The layout picker's state of a sheet is the protocol's (Protocol/ServiceProtocol.generated.swift).

extension LayoutChoice: Identifiable {}

extension LayoutsState {
    static let empty = LayoutsState(spreadId: "", page: nil, current: nil, previewKey: "", batchRenderURL: "", choices: [])
}
