import Foundation

/// A small file in the book folder that says, while a pull is carried out, that the folder may hold some files of one version and some of another.
///
/// The marker of a pull is in the state that this Mac keeps, and a book folder can leave that behind: it is moved to another disk, copied, or opened on
/// another Mac. This file goes with it. It is there before the marker and goes after it, so a folder that a pull has touched has either this file or the
/// whole version.
///
/// It has the digest of each file of the plan before and after. So whoever meets it without the state can tell a folder in which nothing was changed yet, or
/// everything was, from one that is neither. Those files are in the remote under the digests in `became`, by which a sync could finish the book anywhere.
package struct PullSign: Codable, Equatable, Sendable {
    struct File: Codable, Equatable, Sendable { let path: String, was: String?, became: String? }
    var version = 1
    /// `PullPlan.marker`.
    package let marker: String
    let files: [File]
    /// The folder was a mixture already when the sign was written, as Electron had begun the pull: only as it is afterwards is it whole.
    var startsMixed: Bool?

    /// Not a `.tmp`, which iCloud Drive would leave out. Electron does not look at files it does not know beside the manifests.
    static let name = ".imageflow-sync-unfinished.json"

    /// What the folder is, as far as this file can say.
    enum Standing: Equatable, Sendable {
        /// The file is not there.
        case unsigned
        /// The state on this Mac says that the pull never began, or has ended, and that only this file was left (`isLeftOver`).
        case leftOver
        /// Every file is as before the pull, or every one as after it.
        case whole
        /// Some of each, or something else since.
        case mixed
    }

    /// For a plan whose files are still as they were.
    package init(_ plan: PullPlan, in folder: String, startsMixed: Bool = false) throws {
        (marker, self.startsMixed) = (plan.marker, startsMixed ? true : nil)
        // A file that lies where a new one goes was not known to the book, but it is what is there.
        files = try (plan.resources + plan.documents).compactMap { file in
            let now = try Self.digest(file.path, in: folder, exactly: file.after == nil)
            // It is another file than the one that was to go, and stays.
            if file.after == nil && now != file.before { return nil }
            return File(path: file.path, was: now, became: file.after)
        }
    }

    /// nil when it is not there; a folder or link of the name is none, and nobody's to take away. One that says nothing, being damaged or of a newer version, has no files and stands for a mixture.
    package static func read(_ folder: String) throws -> PullSign? {
        guard try isThere(folder) else { return nil }
        let bytes: Data
        do { bytes = try BookFiles.read(folder + "/" + name, maximum: 64 << 20) } catch where BookFiles.isMissing(error) { return nil }
        guard let sign = try? JSONDecoder().decode(PullSign.self, from: bytes), sign.version == 1 else { return PullSign(marker: "", files: []) }
        return sign
    }
    private static func isThere(_ folder: String) throws -> Bool { try BookFiles.infoIfPresent(folder + "/" + name).map(BookFiles.isRegular) ?? false }
    private init(marker: String, files: [File]) { (self.marker, self.files) = (marker, files) }

    /// Whether the pull of this sign is over, or never began, as `state` knows: no pull is marked there, and it has this one's plan, or its marker among
    /// those that have ended (`PullPlan.noteEnded`). What the files are now says little then: the user may have edited them since.
    ///
    /// But a folder that is just what the pull was cut off in is that mixture, brought back whole from a backup or a copy, and not the version the pull ended with. Only a
    /// pull that was given up ended with it.
    package func isLeftOver(in state: StateFolder, _ folder: String) throws -> Bool {
        guard !marker.isEmpty, try PullPlan.marker(in: state) == nil else { return false }
        if try PullPlan.kept(in: state)?.marker == marker { return true }
        let ended = try PullPlan.ended(in: state)
        if ended.contains(PullPlan.givenUp + marker) { return true }
        return try ended.contains(marker) && !isMixture(folder)
    }

    /// Whether each file is as before the pull or as after it, and there are some of both. One that is missing was moved aside and its successor had not come yet: the pull had begun.
    private func isMixture(_ folder: String) throws -> Bool {
        var (hasOld, hasNew) = (false, startsMixed == true)
        for file in files {
            let now = try Self.digest(file.path, in: folder, exactly: file.became == nil)
            guard now == nil || now == file.was || now == file.became else { return false }
            if now == file.was && now != file.became { hasOld = true }
            if now != file.was { hasNew = true }
        }
        return hasOld && hasNew
    }

    /// `state`: that of this folder on this Mac, if it has any.
    static func standing(of folder: String, state: StateFolder?) throws -> Standing {
        guard let sign = try read(folder) else { return .unsigned }
        if let state, try sign.isLeftOver(in: state, folder) { return .leftOver }
        guard !sign.files.isEmpty else { return .mixed }
        // Nothing in it is taken on trust: only files of a book are looked at.
        guard sign.files.allSatisfy({ BookPath.manifests.contains($0.path) || PullPlan.isContent($0.path) || PullPlan.isOriginal($0.path) }) else { return .mixed }
        var (isBefore, isAfter) = (sign.startsMixed != true, true)
        for file in sign.files {
            let now = try digest(file.path, in: folder, exactly: file.became == nil)
            if now != file.was { isBefore = false }
            if now != file.became { isAfter = false }
            if !isBefore && !isAfter { return .mixed }
        }
        return .whole
    }

    /// Throws for a folder that must not be shown as a book: one that this Mac's state, or the file in the folder, says is half done. `unfinishedSyncElsewhere` where
    /// the user can say more (`PullRun.Other.doubtful`), else `unfinishedSync`.
    static func check(_ folder: String, state: StateFolder?, _ locations: BookLocations) throws {
        if try state?.sync()?.unfinished == true { throw BookError.unfinishedSync }
        guard try standing(of: folder, state: state) == .mixed, let sign = try read(folder) else { return }
        switch try PullRun.other(than: state, by: sign, in: folder, locations) {
        case .over: return
        case .doubtful(let place): throw BookError.unfinishedSyncElsewhere(place)
        case .begun, .begunBefore, .none: throw BookError.unfinishedSync
        }
    }

    /// Takes away a sign that was left over, and then the plan by which it was known. False if it is none, and stays. Only by the writer of the book.
    @discardableResult
    package static func clear(_ folder: String, _ state: StateFolder) throws -> Bool {
        guard let sign = try read(folder), try sign.isLeftOver(in: state, folder) else { return false }
        // It may come back, from a backup or another Mac, when the plan is gone.
        try PullPlan.noteEnded(sign.marker, in: state)
        try remove(from: folder)
        // Not what is staged: that may be the next version's.
        BookFiles.remove(state.path + "/" + PullPlan.name)
        return true
    }

    /// The disk has it when this returns.
    package func write(to folder: String) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let staged = folder + "/" + BookPath.staging(), path = folder + "/" + Self.name
        // A folder or link of that name is not the store's. The user is told what is in the way.
        guard try Self.isThere(folder) || BookFiles.infoIfPresent(path) == nil else { throw BookError.notWritable(Self.name) }
        try BookFiles.writeDurably(try encoder.encode(self), to: staged, mode: 0o644)
        do {
            let code = try BookFiles.move(staged, path)
            guard code == 0 else { throw BookFiles.failure("Creating", path, code) }
        } catch {
            BookFiles.remove(staged)
            throw error
        }
        try BookFiles.syncDirectory(folder)
    }

    package static func remove(from folder: String) throws {
        let path = folder + "/" + name
        guard try isThere(folder) else { return }
        guard BookFiles.remove(path) else { throw BookFiles.failure("Removing", path) }
        try BookFiles.syncDirectory(folder)
    }

    /// nil where no plain file has just this name. `exactly`: nor one whose accents are written in another way, for a file that goes: the same name spelled
    /// anew is the file that comes instead of it.
    private static func digest(_ path: String, in folder: String, exactly: Bool) throws -> String? {
        if BookPath.manifests.contains(path) { return try BookDisk.manifest(path, in: folder).map(BookFiles.digest) }
        guard try PullRun.isListed(path, in: folder, exactly: exactly), let info = try BookFiles.infoIfPresent(folder + "/" + path), BookFiles.isRegular(info) else { return nil }
        return try BookContent.digest(of: folder + "/" + path)
    }
}

/// Which files of other programs a pull has kept in the book folder, until an opening or the session has told the user. Written before the file gets its name, so
/// that neither a crash nor an opening that fails later makes the user the only one who does not know.
package struct KeptFiles: Codable, Sendable {
    struct File: Codable, Equatable, Sendable { let path: String, name: String }
    private(set) var files: [File] = []
    static let name = "sync/pull-kept.json"

    /// A damaged one begins anew.
    static func read(_ state: StateFolder) throws -> KeptFiles {
        try state.bytes(name).flatMap { try? JSONDecoder().decode(KeptFiles.self, from: $0) } ?? KeptFiles()
    }
    package static func add(_ path: String, as kept: String, _ state: StateFolder) throws {
        var all = try read(state)
        let file = File(path: path, name: kept)
        guard !all.files.contains(file) else { return }
        all.files.append(file)
        try PullPlan.replaceDurably(state, name, with: try JSONEncoder().encode(all))
    }
    /// Those that are there: a crash may have come before the file got its name, and the user may have moved it.
    package static func notices(_ state: StateFolder, in folder: String) throws -> [BookNotice] {
        try read(state).files.filter { try BookPath.isKept($0.name) && BookFiles.infoIfPresent(folder + "/" + $0.name) != nil }
            .map { .kept(path: $0.path, at: URL(fileURLWithPath: folder + "/" + $0.name)) }
    }
    static func forget(_ state: StateFolder) { BookFiles.remove(state.path + "/" + name) }
}
