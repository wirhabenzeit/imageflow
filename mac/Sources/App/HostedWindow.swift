import AppKit
import SwiftUI

// The app has no scenes, so its windows are AppKit's, each with one SwiftUI view.
extension NSWindow {
    convenience init(_ style: StyleMask) { self.init(contentRect: .zero, styleMask: style, backing: .buffered, defer: true) }
}

extension NSWindowController {
    /// The window stays when it is closed, and macOS does not open it again with the app. `isListed`: in the Window menu by itself; the others are there as commands.
    func setUpWindow(isListed: Bool = false) {
        guard let window else { return }
        (window.isReleasedWhenClosed, window.isRestorable, window.isExcludedFromWindowsMenu) = (false, false, !isListed)
        window.delegate = self as? NSWindowDelegate
        QuietChecks.keepBack(window)
    }

    /// Fills the window with a view, and puts it in the middle of the screen or, with a name, where the user left it. `hasToolbar`: the toolbar and the search field are the view's.
    func fillWindow(with content: some View, size: NSSize, minSize: NSSize, hasToolbar: Bool = false, savedAs name: String? = nil, isListed: Bool = false) {
        setUpWindow(isListed: isListed)
        guard let window else { return }
        window.minSize = minSize
        let host = NSHostingController(rootView: content)
        // The window has the size that the user gives it, not the view's.
        host.sizingOptions = []
        if hasToolbar { host.sceneBridgingOptions = [.toolbars] }
        window.contentViewController = host
        window.setContentSize(size)
        window.center()
        if let name, !BookJobs.automated { windowFrameAutosaveName = name }
    }
}
