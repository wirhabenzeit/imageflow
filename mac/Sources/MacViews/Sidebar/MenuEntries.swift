import AppKit
import ImageFlowUI

extension NSMenu {
    /// A menu of entries that say themselves what they do (`MenuEntry`).
    public convenience init(_ title: String, _ entries: [MenuEntry]) {
        self.init(title: title)
        autoenablesItems = false
        for entry in entries {
            switch entry {
            case .separator: addItem(.separator())
            case .item(let title, let isEnabled, let isChecked, let run):
                let item = ActionItem(title, run)
                item.isEnabled = isEnabled
                item.state = isChecked ? .on : .off
                addItem(item)
            case .submenu(let title, let entries): addItem(withTitle: title, action: nil, keyEquivalent: "").submenu = NSMenu(title, entries)
            }
        }
    }
}

private final class ActionItem: NSMenuItem {
    private let run: @MainActor () -> Void
    init(_ title: String, _ run: @escaping @MainActor () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(choose), keyEquivalent: "")
        target = self
    }
    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    @MainActor @objc private func choose() { run() }
}
