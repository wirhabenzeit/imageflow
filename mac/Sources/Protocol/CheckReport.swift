/// What a check of the book found.
public struct CheckReport: Equatable, Sendable {
    public var state: String? = nil
    public var revision: String? = nil
    public var issues: [CheckFinding]? = nil

    public init(state: String? = nil, revision: String? = nil, issues: [CheckFinding]? = nil) {
        self.state = state
        self.revision = revision
        self.issues = issues
    }
}

public struct CheckFinding: Equatable, Sendable {
    public var code: String? = nil
    public var stage: String? = nil
    public let severity: String
    public let message: String
    public var suggestion: String? = nil
    public var location: FindingPlace? = nil
    public var occurrences: [FindingPlace]? = nil
    public var needsPermission: Bool? = nil

    public init(code: String? = nil, stage: String? = nil, severity: String, message: String, suggestion: String? = nil,
                location: FindingPlace? = nil, occurrences: [FindingPlace]? = nil, needsPermission: Bool? = nil) {
        self.code = code
        self.stage = stage
        self.severity = severity
        self.message = message
        self.suggestion = suggestion
        self.location = location
        self.occurrences = occurrences
        self.needsPermission = needsPermission
    }
}

public struct FindingPlace: Codable, Equatable, Sendable {
    public var spread: String? = nil
    public var cover: Bool? = nil
    public var page: String? = nil
    public var box: String? = nil
    public var place: String? = nil
    public var path: String? = nil
    public var line: Int? = nil
    public var column: Int? = nil
    enum CodingKeys: String, CodingKey { case spread, cover, page, box, place = "where", path, line, column }

    public init(spread: String? = nil, cover: Bool? = nil, page: String? = nil, box: String? = nil, place: String? = nil,
                path: String? = nil, line: Int? = nil, column: Int? = nil) {
        self.spread = spread
        self.cover = cover
        self.page = page
        self.box = box
        self.place = place
        self.path = path
        self.line = line
        self.column = column
    }
}

extension CheckReport {
    /// Another check of the same book would say the same. What could not be loaded or drawn may be there the next time: a map from the network, say.
    /// Not one from a site the user has not allowed: when they do, the book is checked again.
    /// Nor is a type check that came to no end one of the template.
    public var isLasting: Bool {
        state == "ready" && !(issues ?? []).contains { issue in
            guard let code = issue.code else { return false }
            return code.hasSuffix("-failed") && issue.needsPermission != true || code.hasPrefix("typescript-") && code != "typescript-error"
        }
    }
}
