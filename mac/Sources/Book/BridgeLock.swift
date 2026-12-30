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
/// It is the only thing that keeps the two apps apart. Every bridge that hands over to this app takes it (1.1.0-beta.9 and later); an older Electron app takes no such lock, and
/// nothing keeps that one out. That is accepted (#803).
///
/// What finishes something in a book asks for this lock as an argument, and looks whether it is the one of that very folder.
package struct FolderLock: Sendable {
    private let lock: FileLock
    package let folder: FolderIdentity

    /// `alreadyOpen` when the other app, or another session, has it. Whoever takes it calls `check` with the folder that is then opened.
    package init(_ folder: FolderIdentity, _ locations: BookLocations) throws {
        // The folder and not its path or its volume: a rename keeps the lock, and both apps find the same name on a volume
        // without a UUID, or one whose device number has changed.
        let writers = locations.books.appendingPathComponent("writers", isDirectory: true)
        try FileManager.default.createDirectory(at: writers, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        (lock, self.folder) = (try FileLock(writers.path + "/\(folder.inode)-\(folder.birth).lock"), folder)
    }

    /// Refuses a folder that another program, which does not coordinate, has put in the place of the one whose lock is held: the other app could have
    /// that one open. Nothing is wrong with it, so the next try takes its own lock.
    package func check(_ other: FolderIdentity) throws { guard folder.isSameFolder(other) else { throw BookError.busy } }
    package func check(_ path: String) throws { try check(try FolderIdentity(path)) }
}

extension FolderIdentity {
    /// Whether both have the same lock across the apps.
    package func isSameFolder(_ other: FolderIdentity) -> Bool { inode == other.inode && birth == other.birth }
}
