import AppKit
import ImageFlowPictures

/// What the menus, the app and the checks ask of `AssetOperationsController` about Lightroom Classic.
extension BookWindowController {
    @objc func importSelectedFromLightroom() { assetOperations.importSelectedFromLightroom() }
    func take(sent: LightroomSent) { assetOperations.take(sent: sent) }
    func refreshFromLightroom(_ ids: [String]) { assetOperations.refreshFromLightroom(ids) }
    func showInLightroom(photoIDs: [String]) { assetOperations.showInLightroom(photoIDs: photoIDs) }
    func launchLightroomClassic() { assetOperations.launchLightroomClassic() }
}

/// Changes of the list of sources (`BookEditing+Sources`), of which the user is told what came of them.
extension BookWindowController {
    @objc func toggleCopiesImports() { assetOperations.toggleCopiesImports() }
    func changeSources(_ work: @escaping @MainActor (BookEditing) async throws -> String) { assetOperations.changeSources(work) }
    func locateAsset(_ key: String, at path: String) { assetOperations.locateAsset(key, at: path) }
    func locateMissing(in folder: String) { assetOperations.locateMissing(in: folder) }
    func removeSources(_ keys: [String]) { assetOperations.removeSources(keys) }
    func renameSource(_ key: String, to name: String) { assetOperations.renameSource(key, to: name) }
    func addText(_ file: String) { assetOperations.addText(file) }
}
