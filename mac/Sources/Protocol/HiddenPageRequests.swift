// The jobs on a page of the app's browser engine that is never shown (`HiddenPageHost`).

struct OpenHiddenPageRequest: Equatable {
    let page: String
    let script: String
    let timeoutMs: Int
    let maxLength: Int
    let url: String
    var network: [String]? = nil
    var print: Bool? = nil
    var maxRequests: Int? = nil
}

struct EvaluateHiddenPageRequest: Equatable {
    let page: String
    let script: String
    let timeoutMs: Int
    let maxLength: Int
}

struct PrintHiddenPageRequest: Equatable {
    let page: String
    let path: String
    let timeoutMs: Int
    let paperWidthInches: Double
    let paperHeightInches: Double
    let scale: Double
    let preferCSSPageSize: Bool
    let printBackground: Bool
}

struct HiddenPageReply: Equatable {
    var value: String? = nil
    var failure: String? = nil
    var message: String? = nil
}
