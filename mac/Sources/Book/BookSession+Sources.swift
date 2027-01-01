import Foundation
import ImageFlowBookCore
import ImageFlowConcurrency
import ImageFlowLocations

/// What the user lets this book read and reach outside its folder, kept on this Mac. None of it is an edit.
extension BookSession {
    /// Writes a linked text of this book. The caller has made sure that the book may write there. `LinkedText.write` says what is thrown.
    public func write(_ text: String, toLinked path: String, expecting expected: String) async throws {
        guard access == .edit, let state else { throw BookError.readOnly }
        let probe = LinkedText.probe
        try await offMain { try LinkedText.$probe.carrying(probe) { try LinkedText.write(text, to: path, expecting: expected, state: state) } }
    }
    /// Finishes what was being written into linked texts when the app ended. Called once the book is open.
    public func recoverLinkedTexts() async -> [LinkedText.Recovery] {
        guard access == .edit, let state else { return [] }
        return (try? await offMain { try LinkedText.recover(state) }) ?? []
    }

    /// The user chose these files outside the book for sources of it, or this folder to look for its originals in: from now on the book may read them on this Mac.
    /// It is no edit. `sourceLocations` has them, and `durability` says the same as before once more.
    /// `forgetting`: folders that it looks in no longer.
    public func approve(_ grants: [SourceGrant], lookingIn folder: String? = nil, forgetting: [String] = []) async throws {
        guard !grants.isEmpty || folder != nil || !forgetting.isEmpty else { return }
        try await locate(forgetting: forgetting) { known in
            for grant in grants { known.grant(URL(fileURLWithPath: grant.path), to: grant.key, accept: grant.accept) }
            if let folder { known.grant(folder: URL(fileURLWithPath: folder, isDirectory: true)) }
        }
    }
    /// What Photos on this Mac calls photos of the book, by their IDs. No edit either.
    public func note(photos: [String: String]) async throws {
        guard photos.contains(where: { sourceLocations.photos[$0.key] != $0.value }) else { return }
        try await locate { $0.note(photos: photos) }
    }
    private func locate(forgetting: [String] = [], _ change: @escaping @Sendable (inout SourceLocations) -> Void) async throws {
        guard access == .edit else { throw BookError.readOnly }
        try await withFiles {
            guard let state else { throw BookError.readOnly }
            let documents = snapshot.documents
            let (allowed, known) = try await offMain {
                var allowed = try BookAllowances(state)
                var known = try Self.locationsToWrite(allowed, of: documents, state)
                change(&known)
                known.forget(folders: forgetting)
                let file = known.file()
                if file != allowed.places { try BookFiles.replace(state.path + "/" + BookClaim.places, with: file) }
                allowed.places = file
                if !forgetting.isEmpty, let approvals = allowed.approvals, let record = JSONObject(approvals) {
                    let folders = forgetting.map { "folder:" + $0 }, left = folders.contains(where: record.has) ? record.without(folders) : approvals
                    if left != approvals { try BookFiles.replace(state.path + "/" + BookClaim.approvals, with: left) }
                    allowed.approvals = left
                }
                return (allowed, known)
            }
            guard approvals != allowed.approvals || sourceLocations != known else { return }
            (approvals, sourceLocations) = (allowed.approvals, known)
            durabilityReport.tell(shown) { $0 }
        }
    }
    /// Without what cannot be read, which only means that the user is asked for the files again.
    static func sourceLocations(_ allowed: BookAllowances, of documents: [String: Data]) -> SourceLocations {
        (try? locations(allowed, of: documents, follows: false)) ?? (try? locations(BookAllowances(approvals: allowed.approvals), of: documents, follows: false)) ?? SourceLocations()
    }

    /// The user trusts this book, or did before, and its template (with this hash) declares these sites (`TemplateTrust`). It is no edit either.
    public func trustTemplate(_ sites: [String], hash: String?) async throws {
        guard access == .edit else { throw BookError.readOnly }
        try await withFiles {
            guard let state else { throw BookError.readOnly }
            let file = try await offMain {
                let file = TemplateTrust.adding(sites, hash: hash, to: try state.bytes(BookClaim.approvals))
                try BookFiles.replace(state.path + "/" + BookClaim.approvals, with: file)
                return file
            }
            guard approvals != file else { return }
            approvals = file
            durabilityReport.tell(shown) { $0 }
        }
    }

    /// The user trusts the template no longer: it reaches no site, and is asked about again. Which files outside the book it may read stays.
    public func stopTrustingTemplate() async throws {
        guard access == .edit else { throw BookError.readOnly }
        try await withFiles {
            guard let state else { throw BookError.readOnly }
            let file = try await offMain { () -> Data? in
                guard let record = try state.bytes(BookClaim.approvals) else { return nil }
                let file = TemplateTrust.withoutTrust(record)
                if file != record { try BookFiles.replace(state.path + "/" + BookClaim.approvals, with: file) }
                return file
            }
            guard approvals != file else { return }
            approvals = file
            durabilityReport.tell(shown) { $0 }
        }
    }
}
