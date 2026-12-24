import AppKit

/// Settings… of the app menu. It has the switch for agents only.
@MainActor
final class SettingsWindow: NSWindowController {
    private let access: AgentAccess
    private let toggle = NSSwitch(), status = NSTextField(wrappingLabelWithString: "")

    init(_ access: AgentAccess) {
        self.access = access
        let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: true)
        super.init(window: window)
        window.title = "Settings"
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.contentView = content()
        window.center()
        access.onChange = { [weak self] in self?.refresh() }
        refresh()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func content() -> NSView {
        let title = NSTextField(labelWithString: "Agent access")
        title.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        let words = NSTextField(wrappingLabelWithString: "Lets agents such as Claude Code and Codex on this Mac use the books that are open.")
        for label in [words, status] {
            label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            label.textColor = .secondaryLabelColor
            label.widthAnchor.constraint(equalToConstant: 340).isActive = true
        }
        toggle.target = self
        toggle.action = #selector(change)
        toggle.setAccessibilityLabel("Allow agents to use open books")
        let texts = NSStackView(views: [title, words, status])
        (texts.orientation, texts.alignment, texts.spacing) = (.vertical, .leading, 4)
        let row = NSStackView(views: [texts, toggle])
        (row.alignment, row.spacing) = (.top, 24)
        row.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: content.topAnchor, constant: 20), content.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: 20),
            row.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20), content.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: 20),
        ])
        return content
    }

    @objc private func change() {
        do { try access.set(toggle.state == .on) } catch {
            refresh()
            if let window { NSAlert(error: error).beginSheetModal(for: window) }
        }
    }
    private func refresh() {
        toggle.state = access.isOn ? .on : .off
        status.stringValue = words
        status.textColor = access.problem == nil ? .secondaryLabelColor : .systemRed
    }
    private var words: String {
        if let problem = access.problem { return problem }
        guard access.isOn else { return "Off" }
        let names = Set(access.clients.map(\.name)).sorted()
        return names.isEmpty ? "On. No agent is connected." : "Connected: " + names.formatted(.list(type: .and))
    }
}
