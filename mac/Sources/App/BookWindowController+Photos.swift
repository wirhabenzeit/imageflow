import AppKit

/// Access to the Photos library, as the Electron app asks for it (desktop/main.ts, the `allow` repair; desktop/
/// document-session.ts `askForPhotosAccess`): the system asks once, after that only System Settings gives it. The
/// app reads the library for the document service (PhotosBridge), so the system prompt names this app, and the answer
/// reaches the service as the library's status changes: it reads the book's photos again.
extension BookWindowController {
    /// The Photos privacy pane of System Settings.
    static let photosPrivacySettings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Photos")!

    /// Whether the app has asked, since it started, for a book that holds photos it could not read.
    @MainActor private static var askedForPhotos = false

    /// The library this window's book is shown from.
    var photosLibrary: (any PhotosLibraryPort)? { editing != nil ? PhotosLibraries.shared : service?.photos?.library }

    /// A book that holds Photos pictures, opened while the system has not been asked yet, asks (once per run): its
    /// pictures show as unreadable until it is answered, and a book window is where the user can answer. A library that
    /// was asked already, or an app that cannot read it, is not asked again.
    func askForPhotosAccessIfNeeded(_ state: AssetState) {
        guard !Self.askedForPhotos, let library = photosLibrary, library.status == "notDetermined",
              state.photos.contains(where: { $0.provider == "photos" && $0.sourceState == "denied" }) else { return }
        Self.askedForPhotos = true
        Task { @MainActor in _ = await library.requestAccess() }
    }

    /// Allow Access to Photos…, the repair menu item of photos the library of which ImageFlow may not read: asks the
    /// system while it has not been asked, else says where access is given. Once it is, the book reads its photos again.
    @MainActor
    func allowPhotosAccess() {
        guard let library = photosLibrary else { return }
        Task { @MainActor [weak self] in
            var access = library.status
            if access == "notDetermined" { access = await library.requestAccess() }
            guard let self else { return }
            switch access {
            case "authorized":
                // A book that the app edits hears of it from the library.
                if self.editing == nil { self.retrySources() }
            case "unsupported-system", "unsupported-build":
                self.alertSheet("ImageFlow cannot read the Photos library.", detail: access == "unsupported-system"
                    ? "Photos from Apple Photos need macOS 15.2 or later." : "This build of ImageFlow cannot read the Photos library.")
            case "restricted":
                self.alertSheet("Allow ImageFlow to read your Photos library", detail: "Access to the Photos library is restricted on this Mac.")
            default:
                // Where it was refused (or limited), only System Settings can give it.
                self.alertSheet("Allow ImageFlow to read your Photos library",
                    detail: "ImageFlow links photos from Photos and reads them as they are when the book is shown or printed. It never changes them. Allow it in System Settings → Privacy & Security → Photos.",
                    buttons: [("Open System Settings", { NSWorkspace.shared.open(Self.photosPrivacySettings) })])
            }
        }
    }
}
