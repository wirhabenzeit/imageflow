import Foundation

extension StateFolder {
    /// The record of the book's sync (`syncStateSchema`, desktop/sync-pull.ts).
    package struct Sync {
        /// A pull was begun and not finished: the book on disk is half one version and half another.
        package let unfinished: Bool
        /// The book synced before, and as which `bookId`: missing in records from before 1.0.
        package let synced: Bool
        package let id: String?
        /// How much the record says that this folder is the one that syncs. 2: it does. 1: it did, and was stopped, as the
        /// original is by "Sync This Copy Instead", or synced through another store. 0: never.
        package let claim: Int
    }

    package func sync() throws -> Sync? {
        guard let bytes = try bytes("sync/sync.json") else { return nil }
        // 1.0 does not open a book whose record it cannot read either.
        guard let record = JSONObject(bytes) else {
            throw BookError.unreadable(file: "sync.json", reason: "This book’s sync record is damaged.")
        }
        let synced = record.has("lastSynced")
        return Sync(unfinished: record.has("pull"), synced: synced, id: record.object("lastSynced")?.string("bookId")?.lowercased(),
                    claim: record.string("remoteId") != nil && !record.isFalse("enabled") ? 2 : synced ? 1 : 0)
    }

    /// What of the record holds for this folder as another book than the one that synced: that the user does not want it
    /// synced, or that it starts to by itself, and where the originals of a duplicate are in the store.
    package func choices() throws -> Data? {
        guard let bytes = try bytes("sync/sync.json"), let record = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any] else { return nil }
        var kept = record.filter { $0.key == "copiedFrom" }
        if record["enabled"] as? Bool == false { kept["enabled"] = false } else if record["lastSynced"] == nil { kept["startWith"] = record["startWith"] }
        guard !kept.isEmpty else { return nil }
        kept["version"] = 1
        return try JSONSerialization.data(withJSONObject: kept, options: [.sortedKeys])
    }
}
