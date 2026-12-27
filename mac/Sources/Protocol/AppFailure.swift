/// Why something failed, for the user.
struct AppFailure: Error, Equatable {
    let message: String
    /// `<domain>:<code>` of the error behind it where it has one (Apple Photos), and the network error an iCloud download failed with.
    var code: String? = nil
    var underlying: String? = nil
}
