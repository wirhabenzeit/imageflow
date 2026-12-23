extension CheckReport {
    /// Another check of the same book would say the same. What could not be loaded or drawn may be there the next time: a map from the network, say.
    /// Not one from a site the user has not allowed: when they do, the service reads the book again.
    var isLasting: Bool {
        state == "ready" && !(issues ?? []).contains { $0.code?.hasSuffix("-failed") == true && $0.needsPermission != true }
    }
}
