#if os(macOS)
import AppKit
import SwiftUI

/// What a SwiftUI view tells VoiceOver, as the system reads it from the view that is laid out. Not what VoiceOver says: that is heard only by listening to it.
@MainActor
struct AccessibilityTree {
    struct Element: Equatable {
        var role: String, label: String, value: String?, isSelected: Bool, isEnabled: Bool, frame: CGRect, custom: [NSAccessibilityCustomAction]
        var actions: [String] { custom.map(\.name) }
        /// Does what VoiceOver offers beside the press.
        func perform(_ action: String) -> Bool { custom.first { $0.name == action }?.handler?() == true }
        /// A toggle's.
        var isOn: Bool { value == "1" }
    }
    private(set) var elements: [Element] = []
    /// The view itself, in the coordinates of the elements.
    let bounds: CGRect, window: NSWindow

    init(_ view: some View, size: CGSize = CGSize(width: 900, height: 500), appearance: NSAppearance.Name? = nil) {
        // SwiftUI has no elements until something asks for them as VoiceOver does.
        let ask = Selector(("accessibilitySetValue:forAttribute:"))
        if NSApplication.shared.responds(to: ask) { NSApp.perform(ask, with: NSNumber(value: true), with: "AXEnhancedUserInterface") }
        window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = appearance.flatMap(NSAppearance.init(named:))
        bounds = window.frame
        window.contentView = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        window.layoutIfNeeded()
        let end = Date() + 2
        let content = window.contentView
        repeat { RunLoop.main.run(until: Date() + 0.05); elements = content.map(Self.inside) ?? [] } while elements.isEmpty && Date() < end
    }
    subscript(label: String) -> Element? { elements.first { $0.label == label } }

    /// The elements are of a class that only answers the selectors.
    private static func inside(_ parent: NSObject) -> [Element] {
        guard parent.responds(to: #selector(NSAccessibilityProtocol.accessibilityChildren)) else { return [] }
        return (parent.value(forKey: "accessibilityChildren") as? [NSObject] ?? []).flatMap { child in
            // Some attributes (such as `accessibilityTitle` on macOS 26 `SwiftUI.AccessibilityNode`) are absent on certain elements; KVC throws unless guarded by the ObjC selector.
            func get(_ key: String, _ selector: Selector) -> Any? { child.responds(to: selector) ? child.value(forKey: key) : nil }
            func words(_ key: String, _ selector: Selector) -> String { get(key, selector) as? String ?? (get(key, selector) as? NSAttributedString)?.string ?? "" }
            let named = words("accessibilityLabel", #selector(NSAccessibilityProtocol.accessibilityLabel))
            let label = named.isEmpty ? words("accessibilityTitle", #selector(NSAccessibilityProtocol.accessibilityTitle)) : named
            let element = Element(role: get("accessibilityRole", #selector(NSAccessibilityProtocol.accessibilityRole)) as? String ?? "",
                                  label: label,
                                  value: get("accessibilityValue", #selector(NSAccessibilityProtocol.accessibilityValue)).map { "\($0)" },
                                  isSelected: get("accessibilitySelected", #selector(NSAccessibilityProtocol.isAccessibilitySelected)) as? Bool ?? false,
                                  isEnabled: get("accessibilityEnabled", #selector(NSAccessibilityProtocol.isAccessibilityEnabled)) as? Bool ?? true,
                                  frame: (get("accessibilityFrame", #selector(NSAccessibilityElementProtocol.accessibilityFrame)) as? NSValue)?.rectValue ?? .zero,
                                  custom: get("accessibilityCustomActions", #selector(NSAccessibilityProtocol.accessibilityCustomActions)) as? [NSAccessibilityCustomAction] ?? [])
            return [element] + inside(child)
        }
    }
}
#endif
