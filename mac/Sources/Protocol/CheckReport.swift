extension CheckReport {
    /// Another check of the same book would say the same. What could not be loaded or drawn may be there the next time: a map from the network, say.
    /// Not one from a site the user has not allowed: when they do, the service reads the book again.
    /// Nor is a type check that came to no end one of the template.
    var isLasting: Bool {
        state == "ready" && !(issues ?? []).contains { issue in
            guard let code = issue.code else { return false }
            return code.hasSuffix("-failed") && issue.needsPermission != true || code.hasPrefix("typescript-") && code != "typescript-error"
        }
    }
}
