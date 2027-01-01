import Foundation
import ImageFlowBookCore
import ImageFlowConcurrency
import ImageFlowLocations

/// What the user said to saving a book of ImageFlow 1.1 in the newest format. It is about the book, on this Mac: it holds also when older manifests come back into the folder later.
enum ConversionDecision: String, Codable, Sendable { case accepted, declined }

/// A book of formats 1 to 7, which is converted before it is edited.
public struct BookToConvert: Equatable, Sendable {
    /// The format that it has, and the one that this app writes.
    public let format: Int, writes: Int
    /// Where Keep a Copy and Convert puts the copy.
    public let copy: URL
    /// How large that is, where the disk cannot share the blocks of the two; nil where the copy takes no space.
    public let copySize: Int64?
    /// The user has said that the book is not to be edited.
    public let isDeclined: Bool
    /// They have said before that it may be converted, so nobody asks: the next edit does it.
    public let isAccepted: Bool
    /// It is asked since another Mac has converted the book, and not for an edit: no answer means Not Now.
    public var isConvertedElsewhere = false
}
public enum ConversionAnswer: Equatable, Sendable { case convert, keepCopy, decline }

/// The way of a book from formats 1 to 7 to the newest (docs/decisions/0019-book-format-8-source-locations.md, section 5). Such a book is shown, checked, exported and copied as it is. An edit of
/// it is refused until the user has answered (`conversionUndecided`), and for good if they do not want it (`conversionDeclined`). Once they do, the conversion is a save of its own, before the edit.
///
/// It is no step of Undo, and no step leads back across it: what the session holds of the book is in the newest format from then on.
extension BookSession {
    /// What is to be asked before the book can be edited; nil for a book that can be. Throws if it cannot be converted as it is.
    public func bookToConvert() async throws -> BookToConvert? {
        guard access == .edit, isLegacy, try await conversion(of: snapshot) != nil else { return nil }
        let folder = snapshot.folder, decision = home?.conversion, version = BookFormat.version(snapshot.documents) ?? 1
        let size = Int64(snapshot.documents.values.reduce(0) { $0 + $1.count }) + snapshot.resources.values.reduce(0) { $0 + Int64($1.size) }
        return try await offMain {
            let clones = try folder.resourceValues(forKeys: [.volumeSupportsFileCloningKey]).volumeSupportsFileCloning == true
            return BookToConvert(format: version, writes: BookSchema.newestFormat, copy: try Self.copy(of: folder), copySize: clones ? nil : size, isDeclined: decision == .declined, isAccepted: decision == .accepted)
        }
    }
    /// Whether the user has said that the book is not to be edited.
    public var isDeclined: Bool { home?.conversion == .declined && isLegacy }
    /// The format of the book as it is now.
    public var bookFormat: Int { BookFormat.version(snapshot.documents) ?? 1 }

    /// The user's answer. Afterwards the book can be edited, unless it is `decline`, and an edit that was chosen before is carried out as if nothing had happened. Returns where the copy is.
    ///
    /// When it throws, the book is as it was, and is asked about again if no copy could be made.
    @discardableResult
    public func convert(_ answer: ConversionAnswer) async throws -> URL? {
        guard access == .edit else { throw BookError.readOnly }
        guard isLegacy, try await conversion(of: snapshot) != nil else { return nil }
        guard answer != .decline else {
            try await withFiles { try await decide(.declined) }
            return nil
        }
        return try await withFiles {
            var copy: URL?
            if answer == .keepCopy {
                // What is on the disk, without a save that was cut off.
                try await settleDisk()
                let (folder, documents, coordination, locations, allowed) = (try await locate(), disk.documents, self.coordination, self.locations, try await currentAllowances())
                copy = try await offMain {
                    let place = try Self.copy(of: folder)
                    try coordination.read(folder) { try BookCopy(source: $0.path, documents: documents).write(to: place, allowed: allowed, locations) }
                    return place
                }
            }
            try await decide(.accepted)
            try await convertNow()
            return copy
        }
    }

    /// Beside the book, where nothing is.
    private static func copy(of folder: URL) throws -> URL {
        let name = folder.deletingPathExtension().lastPathComponent, type = folder.pathExtension.isEmpty ? "" : "." + folder.pathExtension, parent = folder.deletingLastPathComponent()
        for count in 1... {
            let place = parent.appendingPathComponent(name + " (ImageFlow 1.1)" + (count == 1 ? "" : " \(count)") + type, isDirectory: true)
            if try BookFiles.infoIfPresent(place.path) == nil { return place }
        }
        fatalError("unreachable")
    }

    // MARK: The gate

    /// Whether the book is in one of the formats 1 to 7.
    public var isLegacy: Bool {
        if let format, format.revision == snapshot.revision { return format.isLegacy }
        let isLegacy = BookFormat.isLegacy(snapshot.documents)
        format = (snapshot.revision, isLegacy)
        return isLegacy
    }
    func conversion(of book: BookSnapshot) async throws -> BookConversion? {
        if let foundConversion, foundConversion.revision == book.revision { return foundConversion.conversion }
        let rules = self.rules, found = try await ask { try await rules.conversion(of: book) }
        foundConversion = (book.revision, found)
        if found != nil { converts = true }
        return found
    }
    /// Before an edit takes its turn. Returns at once for a book in the newest format.
    func converted() async throws {
        guard access == .edit, !closed, isLegacy, try await conversion(of: snapshot) != nil else { return }
        switch home?.conversion {
        case .declined?: throw BookError.conversionDeclined
        case nil: throw BookError.conversionUndecided
        // Older manifests have come back, or the disk was full the last time.
        case .accepted?: try await withFiles { try await convertNow() }
        }
    }
    /// Whether the user has said that the book may be converted.
    public var mayConvert: Bool { home?.conversion == .accepted }
    /// Converts the book if they have, for a sync that has found it converted on another Mac. Returns whether it is in the newest format then.
    public func convertAsAccepted() async throws -> Bool {
        guard mayConvert else { return !isLegacy }
        try await converted()
        return !isLegacy
    }
    func isCurrent(_ revision: BookRevision) -> Bool { current(revision) == snapshot.revision }
    /// The same book after its conversion, if `revision` is the one before it.
    public func current(_ revision: BookRevision) -> BookRevision {
        if let conversionStep, conversionStep.before == revision, conversionStep.after == snapshot.revision { return conversionStep.after }
        return revision
    }

    // MARK: The conversion, with a turn in `files`

    private func decide(_ decision: ConversionDecision) async throws {
        guard let state, var home else { throw BookError.readOnly }
        guard home.conversion != decision else { return }
        (home.conversion, home.convertedBySync) = (decision, nil)
        try await offMain { [home] in try home.write(state.path) }
        self.home?.conversion = decision
        self.home?.convertedBySync = nil
        say(.conversion)
    }

    /// Whatever was to be saved is, and the session knows the folder as it is.
    private func settleDisk() async throws {
        do { _ = try await write() } catch {
            told(error)
            throw error
        }
        await look()
        guard !closed else { throw BookError.closed }
        if let problem = shown.problem ?? lastFailure { throw problem }
    }

    private func convertNow() async throws {
        guard isLegacy else { return }
        try await settleDisk()
        let before = snapshot, documents = disk.documents
        guard isLegacy, let new = try await conversion(of: before), let state else { return }
        // First, and on the disk before anything else: afterwards nothing in the book says it any more.
        try await takeLocations(new)
        try await takeEarlyHistory(state)
        try await offMain { [probe] in try probe(.staged("locations")) }

        await edits.enter()
        // Nobody edits a legacy book, so only another program can have been here.
        guard !closed, snapshot.revision == before.revision else {
            edits.end()
            throw closed ? BookError.closed : BookError.staleRevision
        }
        var converted = before.documents
        (converted[BookPath.project], converted[BookPath.photos]) = (keepingID(new.project), new.photos)
        let steps = history
        history.convert(before.documents, to: converted)
        publish(converted, before.resources)
        format = (snapshot.revision, false)
        let (after, line) = (snapshot, BookCheckpoint("Convert to format \(BookSchema.newestFormat)", .app, before: before, after: snapshot, digest: digest))
        unrecorded.append(line)
        conversionStep = (before.revision, after.revision)
        edits.end()
        do { _ = try await write() } catch {
            // One that was cut off half-way is finished by the next save, as any other is.
            if interrupted == nil, disk.documents[BookPath.project] == documents[BookPath.project] {
                await edits.enter()
                // Unless it has been edited already, which only the next save can settle.
                if !closed, snapshot.revision == after.revision {
                    history = steps
                    unrecorded.removeAll { $0.id == line.id }
                    conversionStep = nil
                    publish(before.documents, snapshot.resources)
                    // For whoever has seen the converted book.
                    say(.reloaded(snapshot.revision, paths: BookPath.manifests.sorted()))
                    changed()
                }
                edits.end()
                await look()
            }
            throw error
        }
        // What the book was before is in no older state that the session could go back to.
        opened = after.documents
        await settleLocations(state)
        await forgetLegacyFolder(state)
        say(.reloaded(after.revision, paths: BookPath.manifests.sorted()))
        say(.conversion)
    }

    /// So with the history of saves that an early release kept inside the book, which is not read there any more either.
    private func takeEarlyHistory(_ state: StateFolder) async throws {
        let early = snapshot.folder.path + "/.imageflow/history"
        try await offMain {
            if try state.bytes(SaveLedger.name) == nil, try BookFiles.infoIfPresent(early + "/ledger.jsonl") != nil { try SaveLedger(state: state, legacyFolder: early).append([]) }
        }
    }

    // MARK: A version of another Mac that is in the newest format

    /// What has to be on the disk before such a version replaces the manifests of a legacy book. Nobody is asked: the book has nothing that the version lacks, or they were asked before
    /// (docs/decisions/0020-sync-format-3.md, section 6).
    func prepareConversion(of book: BookSnapshot) async throws {
        guard let state, let legacy = try await conversion(of: book) else { throw BookError.conversionUndecided }
        try await takeLocations(legacy)
        try await takeEarlyHistory(state)
        guard var home, home.convertedBySync != true, home.conversion != .accepted else { return }
        home.convertedBySync = true
        try await offMain { [home] in try home.write(state.path) }
        self.home?.convertedBySync = true
    }
    /// The version is in place.
    func wasConverted() async {
        if let state {
            await settleLocations(state)
            await forgetLegacyFolder(state)
        }
        say(.conversion)
    }
    /// Whether a version of another Mac has converted the book, and the user has not been told: they can no longer open it in ImageFlow 1.1. It lasts until `toldOfConversion`, also when the book
    /// was closed then.
    public var wasConvertedBySync: Bool { home?.convertedBySync == true && !isLegacy }
    public func toldOfConversion() async throws {
        try await withFiles {
            guard let state, var home, home.convertedBySync != nil else { return }
            home.convertedBySync = nil
            try await offMain { [home] in try home.write(state.path) }
            self.home?.convertedBySync = nil
        }
    }

    /// Takes over where the linked files of a legacy book are, for whom the user allowed the book just that.
    func takeLocations(_ legacy: BookConversion) async throws {
        guard let state else { throw BookError.readOnly }
        let known = try await offMain {
            let allowed = try BookAllowances(state)
            var known = try Self.locationsToWrite(allowed, of: nil, state)
            known.take(paths: legacy.paths, photos: legacy.locals)
            let file = known.file()
            if file != allowed.places {
                try BookFiles.replace(state.path + "/" + BookClaim.places, with: file)
                try BookFiles.syncDirectory(state.path)
            }
            return known
        }
        sourceLocations = known
        durabilityReport.tell(shown) { $0 }
    }

    /// The conversion for which they were taken has happened. If this fails, the next change of `locations.json` says so.
    private func settleLocations(_ state: StateFolder) async {
        sourceLocations.settle()
        try? await offMain {
            guard let places = try state.bytes(BookClaim.places) else { return }
            var known = try SourceLocations(places)
            guard !known.isIncomplete, known.settle() else { return }
            try BookFiles.replace(state.path + "/" + BookClaim.places, with: known.file())
            try BookFiles.syncDirectory(state.path)
        }
    }

    /// `documents`: the book, or nil while it is converted, when its paths are taken with its grants (`SourceLocations.take`).
    static func locations(_ allowed: BookAllowances, of documents: [String: Data]?, follows: Bool) throws -> SourceLocations {
        var known = try SourceLocations(allowed.places, approvals: allowed.approvals)
        if let documents, !BookFormat.isLegacy(documents) {
            known.settle()
            known.takeGrants(for: SourcePlaces.linkedNames(documents), follows: follows)
        }
        return known
    }
    /// What the next `locations.json` is made of. Of one that is damaged, wholly or in part, a copy is kept beside it. That of a newer version is left alone.
    static func locationsToWrite(_ allowed: BookAllowances, of documents: [String: Data]?, _ state: StateFolder) throws -> SourceLocations {
        func setAside() throws {
            guard let bytes = allowed.places else { return }
            try BookFiles.replace(state.path + "/locations-damaged-" + BookFiles.digest(bytes).prefix(8) + ".json", with: bytes)
            try BookFiles.syncDirectory(state.path)
        }
        do {
            let known = try locations(allowed, of: documents, follows: true)
            if known.isIncomplete { try setAside() }
            return known
        } catch SourceLocations.Problem.damaged {
            try setAside()
            return try locations(BookAllowances(approvals: allowed.approvals), of: documents, follows: true)
        }
    }

    /// `.imageflow/` in the book, where releases before 1.0 kept a lock, a journal and the history of saves. The first two were dealt with as the book was opened, and the history is in the
    /// state since before the conversion was saved. No version that wrote such a folder opens the book now. One that cannot be removed is not read again.
    private func forgetLegacyFolder(_ state: StateFolder) async {
        guard let folder = try? await locate() else { return }
        let coordination = self.coordination, probe = self.probe
        _ = try? await offMain {
            let place = "/.imageflow"
            guard let info = try BookFiles.infoIfPresent(folder.path + place), BookFiles.isDirectory(info) else { return }
            // Its history is somewhere else, or still here.
            if try BookFiles.infoIfPresent(folder.path + place + "/history/ledger.jsonl") != nil, try state.bytes(SaveLedger.name) == nil { return }
            try coordination.write(folder) { try FileManager.default.removeItem(atPath: $0.path + place) }
            try probe(.staged("folder"))
        }
    }
}
