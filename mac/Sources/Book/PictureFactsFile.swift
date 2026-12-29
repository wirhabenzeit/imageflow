import Foundation

/// `assets-meta.json`: what is known of the book's pictures without reading them again (src/asset-facts.ts): the digest and size of each, when it
/// was taken, and at which revision of its library that was read. It is derived and can be made anew, so it is no document of the book: no edit,
/// no step of Undo, in no revision, and `BookDisk` does not read it.
///
/// The bytes are the ones Electron writes: `{assets, version}` and what else was there, keys in order, indented by two spaces.
package enum PictureFactsFile {
    package static let name = "assets-meta.json"
    /// As in desktop/asset-facts.ts, which reads nothing larger and writes over no other version.
    package static let maximumSize = 16 << 20
    static let version = 1

    /// The file with `facts`, by picture, and without those that are nil. Everything else in it stays, also what this version does not know. nil when a newer version wrote it.
    /// One that is damaged begins anew.
    static func merging(_ facts: [String: Data?], into file: Data?) -> Data? {
        var members: [String: Data] = [:], assets: [String: Data] = [:]
        if let root = file.flatMap(JSONObject.init) {
            let found = root.number("version")
            if let found, found != Double(version) { return nil }
            if found != nil, let known = root.object("assets") { (members, assets) = (root.values, known.values) }
        }
        for (id, fact) in facts { assets[id] = fact }
        members["assets"] = object(assets)
        members["version"] = Data("\(version)".utf8)
        return JSONObject.indented(object(members)) + Data("\n".utf8)
    }

    /// As JavaScript's `toISOString`.
    package static func instant(_ date: Date) -> String {
        let format = ISO8601DateFormatter()
        format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return format.string(from: date)
    }

    static func object(_ members: [String: Data]) -> Data {
        var out = Data("{".utf8)
        // JavaScript's order of strings.
        for (index, member) in members.sorted(by: { $0.key.utf16.lexicographicallyPrecedes($1.key.utf16) }).enumerated() {
            if index > 0 { out += Data(",".utf8) }
            out += JSONObject.quoted(member.key) + Data(":".utf8) + member.value
        }
        return out + Data("}".utf8)
    }

    /// Puts `facts` into the file of the book in `folder`, in one step, and never over what another program wrote meanwhile: that is read again
    /// first. False when there was nothing to write.
    static func write(_ facts: [String: Data?], in folder: String) throws -> Bool {
        let path = folder + "/" + name
        for _ in 0..<5 {
            let before = try stamp(path)
            var file: Data?
            if before != nil {
                do { file = try BookFiles.read(path, maximum: maximumSize) } catch {
                    if BookFiles.isMissing(error) { continue }
                    // Too large to be one. Any other failure says nothing of what is in it.
                    guard (error as NSError).domain == NSPOSIXErrorDomain, (error as NSError).code == Int(EFBIG) else { throw error }
                }
            }
            guard let bytes = merging(facts, into: file), bytes != file else { return false }
            if try BookFiles.replace(path, with: bytes, staged: folder + "/" + BookPath.staging(), mode: 0o644, if: { try stamp(path) == before }) { return true }
        }
        throw BookFiles.failure("Writing", path, EAGAIN)
    }

    private static func stamp(_ path: String) throws -> FileStamp? { try BookFiles.infoIfPresent(path).map(FileStamp.init) }
}
