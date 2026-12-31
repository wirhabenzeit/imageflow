import AppKit
import ImageFlowPageChannel

/// The menus the editor page asks for (`showMenu`): the page has the entries and their words, the system shows them. One is open at a time.
@MainActor
final class PageMenu: NSObject {
    private(set) var menu: NSMenu?
    private var chosen: String?
    private var answer: CheckedContinuation<String?, Never>?

    /// Returns the entry that was chosen, once the menu is closed.
    func show(_ ask: AppAsksShowMenu) async -> String? {
        close()
        let menu = build(ask.items)
        guard !menu.items.isEmpty else { return nil }
        self.menu = menu
        return await withCheckedContinuation { continuation in
            answer = continuation
            // A check answers it, without a menu over what the user is doing.
            if !BookJobs.automated { track() }
        }
    }

    /// Opens it from the run loop and not in a task: while a menu is open, the main queue then goes on, and with it the book and the page.
    func track() {
        guard let menu else { return }
        Self.inNextTurn { [weak self] in
            guard let self, self.menu === menu else { return }
            menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
            // The entry's action has been sent by the next turn, whatever the order.
            Self.inNextTurn { [weak self] in self?.end(menu) }
        }
    }
    /// The main run loop calls its blocks on the main thread, which its interface does not say.
    private static func inNextTurn(_ body: @escaping @MainActor () -> Void) { RunLoop.main.perform { MainActor.assumeIsolated(body) } }

    /// Closes the menu; without a choice, if none was made.
    func close() {
        guard let menu else { return }
        menu.cancelTracking()
        end(menu)
    }

    private func end(_ ended: NSMenu) {
        guard menu === ended else { return }
        menu = nil
        let continuation = answer
        answer = nil
        continuation?.resume(returning: chosen)
        chosen = nil
    }

    @objc private func choose(_ item: NSMenuItem) { chosen = item.representedObject as? String }

    private func build(_ items: [PageMenuItem]) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for item in items {
            if let submenu = item.submenu {
                let entry = NSMenuItem(title: item.label ?? "", action: nil, keyEquivalent: "")
                entry.isEnabled = item.enabled ?? true
                entry.submenu = build(submenu)
                menu.addItem(entry)
            } else if let id = item.id {
                let entry = NSMenuItem(title: item.label ?? "", action: #selector(choose), keyEquivalent: "")
                entry.target = self
                entry.representedObject = id
                entry.isEnabled = item.enabled ?? true
                entry.state = item.checked == true ? .on : .off
                menu.addItem(entry)
            } else { menu.addItem(.separator()) }
        }
        return menu
    }
}
