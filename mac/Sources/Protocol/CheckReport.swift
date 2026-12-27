/// What a check of the book found.
struct CheckReport: Equatable {
    var state: String? = nil
    var revision: String? = nil
    var issues: [CheckFinding]? = nil
}

struct CheckFinding: Equatable {
    var code: String? = nil
    var stage: String? = nil
    let severity: String
    let message: String
    var suggestion: String? = nil
    var location: FindingPlace? = nil
    var occurrences: [FindingPlace]? = nil
    var needsPermission: Bool? = nil
}

struct FindingPlace: Codable, Equatable {
    var spread: String? = nil
    var cover: Bool? = nil
    var page: String? = nil
    var box: String? = nil
    var place: String? = nil
    var path: String? = nil
    var line: Int? = nil
    var column: Int? = nil
    enum CodingKeys: String, CodingKey { case spread, cover, page, box, place = "where", path, line, column }
}

extension CheckReport {
    /// Another check of the same book would say the same. What could not be loaded or drawn may be there the next time: a map from the network, say.
    /// Not one from a site the user has not allowed: when they do, the book is checked again.
    /// Nor is a type check that came to no end one of the template.
    var isLasting: Bool {
        state == "ready" && !(issues ?? []).contains { issue in
            guard let code = issue.code else { return false }
            return code.hasSuffix("-failed") && issue.needsPermission != true || code.hasPrefix("typescript-") && code != "typescript-error"
        }
    }
}
