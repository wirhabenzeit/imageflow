import Foundation

/// What the app that had the books before this one left of them on this Mac. The store only asks here, and knows nothing of that app: what it kept, where, and in which form is
/// `ImageFlowLegacyImport`'s, which is taken out of the app whole when nobody arrives from that app any more.
///
/// A folder of that app's state is named by a key that app made of the book folder.
package protocol FormerApp: Sendable {
    func book(at folder: String, _ locations: BookLocations) throws -> any FormerBook
    func book(key: String, _ locations: BookLocations) throws -> any FormerBook
    /// Of every folder it kept state of.
    func keys() throws -> [String]

    /// A pull that it marked and did not finish is ended, before the book is claimed. Without one this only tidies up after one that has ended. `reader` nil: the marker
    /// stays, and the claim refuses the book.
    func resumePull(_ folder: String, _ locations: BookLocations, reader: (any StagedStateReader)?,
                    probe: @escaping @Sendable (SaveStep) throws -> Void) throws -> (notices: [BookNotice], finished: Set<String>)
    /// The unfinished pulls of its own that a sign of this store names, by key, with where each was begun.
    func pullsBegun(by sign: PullSign, _ locations: BookLocations) throws -> [(key: String, home: BookHome)]
    /// The book folder was another one, known under `key`, until it was moved to another disk. All that is known of it is this folder's from here on.
    func followPull(_ folder: String, from key: String, _ home: BookHome, _ locations: BookLocations) throws
    /// The book is open, and the user has the notices of the pull. What the store kept for it goes to the book's own state.
    func forgetPull(_ folder: String, _ locations: BookLocations, into state: StateFolder) throws
}

/// What that app has of one book folder. Only read, except that a save it left unfinished is ended.
package protocol FormerBook: Sendable {
    var key: String { get }
    /// The folder the key names. nil where it does not say: on a volume without a UUID.
    var identity: FolderIdentity? { get }
    /// Whether that app kept a folder of state for it.
    var hasState: Bool { get }

    /// Whether this store has taken its state over. Then nothing of it is read again: state that is lost here later would come back as it was then, with an old sync base, and
    /// with approvals the user has taken back since.
    var isTaken: Bool { get throws }
    func noteTaken() throws

    /// Which linked originals, folders and sites the user allowed this very folder.
    func approvals() throws -> Data?
    /// Where the previews of linked pictures are.
    func sources() throws -> Data?
    /// The history of saves. `folder`: the book, where old releases kept it.
    func ledger(of folder: String?) throws -> Data?
    /// What its record says of the book's sync. Throws for one that cannot be read.
    func sync() throws -> StateFolder.Sync?
    /// The record and its companions byte for byte, by their names in a state folder.
    func syncFiles() throws -> [String: Data]
    /// What of the record holds for the folder as another book than the one that synced (`StateFolder.choices`).
    func choices() throws -> Data?

    /// Whether that app has the book open for editing now.
    func isOpen(_ folder: String) throws -> Bool
    /// A save that it left unfinished, in its state or in the book.
    func unfinishedSave(in folder: String) throws -> PendingSave?
    /// Finishes it, as that app would.
    func finishSave(in folder: String, probe: @escaping @Sendable (SaveStep) throws -> Void) throws
}
