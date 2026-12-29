import Foundation

/// One writer per book across this app and the Electron bridge (1.1), whichever opens the book first (#821).
///
/// Both take a lock of the kernel on `<books>/writers/<inode>-<birth>.lock` before anything else is done with a book that is
/// opened for editing, and hold it until the book is closed. The bridge takes it with `/usr/bin/lockf`, which is `flock`, as
/// here (desktop/shared-lock.ts, where the choice of the file and of its name is reasoned). The kernel drops it when the
/// process ends, however it ends.
///
/// It is beside the lock of the state folder (`FileLock.writer`), not instead of it: that one is found only once it is clear
/// whose state the folder has, and this one has to be held before anything of that is read or finished.
///
/// Electron's own lock is still asked for too (`ElectronState.isOpen`), until the bridge that takes this one has shipped
/// (#803). A 1.0 takes no such lock: once the probe is gone, nothing keeps it out. That is accepted.
extension FileLock {
    /// The lock of the book folder itself, which both apps take. `alreadyOpen` when the other app, or another session, has it.
    /// Whoever takes it asks `isSameFolder` of the folder that is then opened: a program that does not coordinate may have put another in its place.
    static func acrossApps(_ folder: FolderIdentity, _ locations: BookLocations) throws -> FileLock {
        // The folder and not its path or its volume: a rename keeps the lock, and both apps find the same name on a volume
        // without a UUID, or one whose device number has changed.
        let writers = locations.books.appendingPathComponent("writers", isDirectory: true)
        try FileManager.default.createDirectory(at: writers, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return try FileLock(writers.path + "/\(folder.inode)-\(folder.birth).lock")
    }
}

extension FolderIdentity {
    /// Whether both have the same lock across the apps.
    func isSameFolder(_ other: FolderIdentity) -> Bool { inode == other.inode && birth == other.birth }
}
