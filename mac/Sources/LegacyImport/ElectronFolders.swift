import Foundation
import ImageFlowBook

/// Where ImageFlow 1.0 and 1.1 (Electron) kept what they knew of books outside them, in their folder in Application Support. This is what the store asks (`FormerApp`).
struct ElectronFolders: FormerApp {
    /// `persistence`: one folder per book folder, with its history, its sync record, its lock and the saves it left unfinished.
    let state: URL
    /// `source-access`: which linked originals, folders and sites the user allowed each book.
    let approvals: URL
    /// `source-cache/books`: where its previews of each book's linked pictures are.
    let sources: URL

    init(userData: URL) {
        func place(_ name: String) -> URL { userData.appendingPathComponent(name, isDirectory: true) }
        (state, approvals, sources) = (place("persistence"), place("source-access"), place("source-cache/books"))
    }

    func book(at folder: String, _ locations: BookLocations) throws -> any FormerBook { try ElectronState(folder, locations) }
    func book(key: String, _ locations: BookLocations) throws -> any FormerBook { try ElectronState(key: key, locations) }
    func keys() throws -> [String] { try BookFiles.names(in: state.path) }

    func resumePull(_ folder: String, _ locations: BookLocations, reader: (any StagedStateReader)?,
                    probe: @escaping @Sendable (SaveStep) throws -> Void) throws -> (notices: [BookNotice], finished: Set<String>) {
        try ElectronPull.resume(folder, locations, reader: reader, probe: probe)
    }
    func pullsBegun(by sign: PullSign, _ locations: BookLocations) throws -> [(key: String, home: BookHome)] { try ElectronPull.begun(by: sign, locations) }
    func followPull(_ folder: String, from key: String, _ home: BookHome, _ locations: BookLocations) throws { try ElectronPull.follow(folder, from: key, home, locations) }
    func forgetPull(_ folder: String, _ locations: BookLocations, into state: StateFolder) throws { try ElectronPull.forget(folder, locations, into: state) }
}

extension BookLocations {
    var electron: ElectronFolders? { former as? ElectronFolders }
    var electronState: URL? { electron?.state }
    var electronApprovals: URL? { electron?.approvals }
    var electronSources: URL? { electron?.sources }
}

extension FolderIdentity {
    /// The name Electron files a book's state under, as `sourceBookKey` (desktop/source-identity.ts) writes it. Electron
    /// asks `df` and `diskutil` for the volume's UUID.
    static func electronKey(of folder: String) throws -> String {
        let info = try BookFiles.info(folder, following: true)
        let volume = Self.volume(folder).map { "volume-" + $0 } ?? String(UInt64(bitPattern: Int64(info.st_dev)))
        return "\(volume)-\(info.st_ino)-\(nanoseconds(info.st_birthtimespec))"
    }

    init?(electronKey: String) {
        let parts = electronKey.dropFirst("volume-".count).split(separator: "-")
        guard electronKey.hasPrefix("volume-"), parts.count == 7, let inode = UInt64(parts[5]), let birth = Int64(parts[6]) else { return nil }
        self.init(volume: parts[..<5].joined(separator: "-"), inode: inode, birth: birth)
    }
}

/// The one door for the rest of the app.
public enum LegacyImport {
    /// What the Electron app left of books, for a store whose own state is in `books`. `userData`: ImageFlow's folder in Application Support.
    public static func locations(books: URL, userData: URL) -> BookLocations { BookLocations(books: books, former: ElectronFolders(userData: userData)) }
}
