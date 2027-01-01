import Foundation
import ImageFlowBookCore
import ImageFlowConcurrency
import ImageFlowLocations

/// What is known of the pictures, and the copies of linked texts and files. None of it is an edit.
extension BookSession {
    /// Keeps what was learned of pictures in the book's `assets-meta.json`, for the next opening and for other Macs: by picture, its entry there as
    /// JSON. It is no edit: the revision, Undo and what is unsaved stay as they are, and to the session its own write is no change from outside.
    ///
    /// Returns when it is written, or cannot be: then it is tried again with the next facts and after the next save, and lost when the book closes
    /// before, as is what comes while it closes. The facts are read anew then. Another program's changes of the file are kept, but
    /// for the entries of these pictures, which are newer here. nil takes an entry away. A book that is open read-only keeps none.
    public func record(pictureFacts facts: [String: Data?]) async {
        guard access == .edit, !closed else { return }
        // Anything that is no JSON object would spoil the whole file.
        pictureFacts.merge(facts.filter { $0.value.map { JSONObject($0) != nil } ?? true }) { $1 }
        await files.enter()
        defer { files.end() }
        await writePictureFacts()
    }

    /// Keeps copies of the linked texts and parameter files as they were just read (`BookMirror`), and drops those of sources that are not among `linked`.
    /// No edit either. What cannot be written now is with the next reading of that source. What the book links now keeps its copy, also when whoever calls this had not heard of it yet.
    public func record(mirror readings: [MirrorReading], linked: Set<String>) async {
        guard access == .edit, !closed else { return }
        await files.enter()
        defer { files.end() }
        guard !closed, let folder = try? await locate() else { return }
        let coordination = self.coordination, linked = linked.union(BookMirror.linked(in: snapshot.project))
        let written = try? await offMain {
            try coordination.write(folder) { url in (try BookMirror.write(readings, linked: linked, in: url.path), try? BookFiles.modified(url.path)) }
        }
        noteOwnWrite(written)
    }
    /// Takes in copies that other Macs made of linked texts and parameter files, as far as the book links them still, and says so with `BookEvent.mirror`. No edit either. Answers with the
    /// keys of those that are here now. One that is refused, as the copy here is another one by now, is not among them.
    @discardableResult
    public func take(mirror copies: [MirrorCopy]) async throws -> Set<String> {
        guard access == .edit, !closed, !copies.isEmpty else { return [] }
        await files.enter()
        defer { files.end() }
        guard !closed else { return [] }
        let folder = try await locate(), coordination = self.coordination, linked = BookMirror.linked(in: snapshot.project)
        let wanted = copies.filter { linked.contains($0.key) }, probe = BookMirror.probe
        let written = try await offMain {
            try BookMirror.$probe.carrying(probe) { try coordination.write(folder) { url in (try BookMirror.take(wanted, in: url.path), try? BookFiles.modified(url.path)) } }
        }
        noteOwnWrite((!written.0.isEmpty, written.1))
        if !written.0.isEmpty { say(.mirror(written.0)) }
        return written.0
    }

    /// So that AppKit takes it for no other program's.
    func noteOwnWrite(_ written: (isChanged: Bool, modified: Date?)?) {
        guard let written, written.isChanged, !closed else { return }
        folderModified = written.modified
        durabilityReport.tell(shown) { $0 }
    }

    /// Needs a turn in `files`.
    func writePictureFacts() async {
        let facts = pictureFacts
        guard !facts.isEmpty, !closed, let folder = try? await locate() else { return }
        let coordination = self.coordination
        let written = try? await offMain {
            try coordination.write(folder) { url in (try PictureFactsFile.write(facts, in: url.path), try? BookFiles.modified(url.path)) }
        }
        guard written != nil else { return }
        // Those that came meanwhile have a turn of their own.
        pictureFacts = pictureFacts.filter { facts[$0.key] != $0.value }
        noteOwnWrite(written)
    }
}
