import AppKit
import ImageFlowMacViews
import ImageFlowPhotosLibrary
import ImageFlowUI

/// Access to the Photos library, as the Electron app asks for it (desktop/main.ts, the `allow` repair; desktop/
/// document-session.ts `askForPhotosAccess`): the system asks once, after that only System Settings gives it. The
/// book reads its photos again once the library's status changes. `AssetOperationsController` asks for it and imports.
extension BookWindowController {
    /// The Photos privacy pane of System Settings.
    static let photosPrivacySettings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Photos")!

    /// The library of this Mac; nil in a build without it.
    var photosLibrary: (any PhotosLibraryPort)? { PhotosLibraries.shared }

    @objc func importFromPhotos() { assetOperations.importFromPhotos() }
    func importPicked(_ locals: [String]) { assetOperations.importPicked(locals) }
    func showInPhotos(_ ids: [String]) { assetOperations.showInPhotos(ids) }
    func askForPhotosAccessIfNeeded(_ state: AssetState) { assetOperations.askForPhotosAccessIfNeeded(state) }
    func allowPhotosAccess() { assetOperations.allowPhotosAccess() }
}
