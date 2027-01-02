import ImageFlowBookCore
import ImageFlowPictures

/// An entry of a context menu, which the system shows.
public indirect enum MenuEntry {
    case item(String, isEnabled: Bool = true, isChecked: Bool = false, @MainActor () -> Void)
    case submenu(String, [MenuEntry])
    case separator
}

/// The menu of a photo or text box of the live sheet, as the book has the box.
public struct BoxMenu {
    public enum Command: Equatable, Sendable {
        /// Another photo or text, from the disk.
        case chooseFile
        /// The crop editor, which the page opens.
        case adjustCrop
        case resetCrop, editCaption, turn(PhotoTurn)
        /// Of what is in the box, by the rules of every list of assets.
        case asset(AssetCommand)
        case showInAssets
        case remove
    }
    public let isPhoto: Bool
    /// What is in the box; nil for an empty one.
    public let content: AssetSubject?
    /// The photo can be selected on the page.
    public let canCrop: Bool
    /// The app that a linked text belongs to, by its name.
    public let program: String?
    public let context: AssetCommandContext

    public init(isPhoto: Bool, content: AssetSubject?, canCrop: Bool = false, program: String? = nil, context: AssetCommandContext) {
        (self.isPhoto, self.content, self.canCrop, self.program, self.context) = (isPhoto, content, canCrop, program, context)
    }

    /// The commands between the lines, with the words of each and whether the book takes it now.
    public var groups: [[(command: Command, title: String, isEnabled: Bool)]] {
        let isHeld = content != nil, edits = context.acceptsEdits
        func asset(_ command: AssetCommand, _ title: String) -> (command: Command, title: String, isEnabled: Bool)? {
            content.flatMap { AssetCommandRules.offer(command, for: [$0], in: context) }.map { (.asset(command), title, $0.isEnabled) }
        }
        var groups: [[(command: Command, title: String, isEnabled: Bool)]] = []
        if isPhoto {
            groups.append([(.chooseFile, "Choose Photo File…", edits), (.adjustCrop, "Adjust Crop", edits && isHeld && canCrop), (.resetCrop, "Reset Crop", edits && isHeld)]
                + (isHeld ? [(.editCaption, "Edit Caption…", edits)] : []))
            groups.append([(.turn(.left), "Rotate Left", edits && isHeld), (.turn(.right), "Rotate Right", edits && isHeld),
                           (.turn(.flipHorizontal), "Flip Horizontally", edits && isHeld), (.turn(.flipVertical), "Flip Vertically", edits && isHeld)])
        } else { groups.append([asset(.edit, "Edit Text…")].compactMap { $0 } + [(.chooseFile, "Choose Markdown File…", edits)]) }
        guard isHeld else { return groups }
        groups.append([asset(.quickLook, "Quick Look"), (.showInAssets, "Show in Assets", true), asset(.showInLightroom, "Show in Lightroom Classic"), asset(.showInPhotos, "Show in Photos"),
                       program.flatMap { asset(.openInApp, "Open in " + $0) }].compactMap { $0 })
        groups.append([(.remove, isPhoto ? "Remove Photo" : "Remove Text", edits)])
        return groups
    }
    @MainActor
    public func entries(_ run: @escaping @MainActor (Command) -> Void) -> [MenuEntry] {
        Array(groups.map { $0.map { item in MenuEntry.item(item.title, isEnabled: item.isEnabled) { run(item.command) } } }.joined(separator: [.separator]))
    }
}

extension PhotoTurn {
    /// What Undo calls it.
    public var label: String {
        switch self {
        case .left: "Photo rotated left"
        case .right: "Photo rotated right"
        case .flipHorizontal: "Photo flipped horizontally"
        case .flipVertical: "Photo flipped vertically"
        }
    }
}
