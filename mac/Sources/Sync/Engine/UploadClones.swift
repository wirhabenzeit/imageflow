import Foundation

/// The clones that the iCloud store uploads instead of the files themselves, beside each of them (`.imageflow-upload-<uuid>.tmp`). It removes each after its upload. What a crash leaves nobody
/// else removes, and it takes room once the original is changed or deleted.
enum UploadClones {
    /// The same name in the Electron app: `uploadClonePrefix` of desktop/sync-store.ts.
    private static let name = #"^\.imageflow-upload-[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}\.tmp$"#

    /// How old one has to be. The Electron app, or another Mac that has the same folder, may be uploading a younger one now.
    static let grace: TimeInterval = 24 * 60 * 60

    /// Removes those of a book that were made before this process began, as one made since may be on its own way up, and are older than `grace`. Never fails. It does not look behind links:
    /// what is below a `photos` that is one stays.
    static func sweep(_ book: URL, launch: Date = launch, now: Date = Date()) {
        let limit = min(launch, now.addingTimeInterval(-grace)).timeIntervalSince1970
        guard let files = FileManager.default.enumerator(at: book, includingPropertiesForKeys: [.isRegularFileKey]) else { return }
        for case let file as URL in files {
            let last = file.lastPathComponent
            guard last.range(of: name, options: .regularExpression) != nil else {
                if last.hasPrefix(".") || last == "node_modules" { files.skipDescendants() }
                continue
            }
            var info = stat()
            // When it was made: a clone has the other times of its original.
            guard lstat(file.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                  TimeInterval(info.st_ctimespec.tv_sec) + TimeInterval(info.st_ctimespec.tv_nsec) / 1e9 < limit else { continue }
            unlink(file.path)
        }
    }

    /// When this process began.
    static let launch: Date = {
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride, name = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        // Without an answer nothing is old enough.
        guard sysctl(&name, 4, &info, &size, nil, 0) == 0, size > 0 else { return .distantPast }
        let start = info.kp_proc.p_starttime
        return Date(timeIntervalSince1970: TimeInterval(start.tv_sec) + TimeInterval(start.tv_usec) / 1e6)
    }()
}
