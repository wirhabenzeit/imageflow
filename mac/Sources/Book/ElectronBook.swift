import Foundation

public enum ElectronBook {
    /// The name under which the windows of the Electron app keep how they show a book (`viewKey`, desktop/project.ts). nil if the folder cannot be looked at.
    public static func viewKey(of folder: URL) -> String? { (try? FolderIdentity.electronKey(of: folder.path)).map { BookFiles.digest(Data($0.utf8)) } }
}
