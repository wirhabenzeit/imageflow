// The jobs on a page of the app's browser engine that is never shown (`HiddenPageHost`).

public struct OpenHiddenPageRequest: Equatable, Sendable {
    public let page: String
    public let script: String
    public let timeoutMs: Int
    public let maxLength: Int
    public let url: String
    public var network: [String]? = nil
    public var print: Bool? = nil
    public var maxRequests: Int? = nil

    public init(page: String, script: String, timeoutMs: Int, maxLength: Int, url: String, network: [String]? = nil,
                print: Bool? = nil, maxRequests: Int? = nil) {
        self.page = page
        self.script = script
        self.timeoutMs = timeoutMs
        self.maxLength = maxLength
        self.url = url
        self.network = network
        self.print = print
        self.maxRequests = maxRequests
    }
}

public struct EvaluateHiddenPageRequest: Equatable, Sendable {
    public let page: String
    public let script: String
    public let timeoutMs: Int
    public let maxLength: Int

    public init(page: String, script: String, timeoutMs: Int, maxLength: Int) {
        self.page = page
        self.script = script
        self.timeoutMs = timeoutMs
        self.maxLength = maxLength
    }
}

public struct PrintHiddenPageRequest: Equatable, Sendable {
    public let page: String
    public let path: String
    public let timeoutMs: Int
    public let paperWidthInches: Double
    public let paperHeightInches: Double
    public let scale: Double
    public let preferCSSPageSize: Bool
    public let printBackground: Bool

    public init(page: String, path: String, timeoutMs: Int, paperWidthInches: Double, paperHeightInches: Double, scale: Double,
                preferCSSPageSize: Bool, printBackground: Bool) {
        self.page = page
        self.path = path
        self.timeoutMs = timeoutMs
        self.paperWidthInches = paperWidthInches
        self.paperHeightInches = paperHeightInches
        self.scale = scale
        self.preferCSSPageSize = preferCSSPageSize
        self.printBackground = printBackground
    }
}

public struct HiddenPageReply: Equatable, Sendable {
    public var value: String? = nil
    public var failure: String? = nil
    public var message: String? = nil

    public init(value: String? = nil, failure: String? = nil, message: String? = nil) {
        self.value = value
        self.failure = failure
        self.message = message
    }
}
