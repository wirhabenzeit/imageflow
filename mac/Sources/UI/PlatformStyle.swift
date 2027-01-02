import SwiftUI

// What a Mac and an iPad name differently, in one place.

extension Color {
    /// The ground of a window and of its panels.
    static var windowGround: Color {
        #if os(macOS)
        Color(nsColor: .windowBackgroundColor)
        #else
        Color(uiColor: .secondarySystemBackground)
        #endif
    }
    /// The ground of controls, and of lists in a window.
    static var controlGround: Color {
        #if os(macOS)
        Color(nsColor: .controlBackgroundColor)
        #else
        Color(uiColor: .systemBackground)
        #endif
    }
    /// The ground of what is read.
    static var textGround: Color {
        #if os(macOS)
        Color(nsColor: .textBackgroundColor)
        #else
        Color(uiColor: .systemBackground)
        #endif
    }
    /// The ground of a field that is typed into.
    static var fieldGround: Color {
        #if os(macOS)
        Color(nsColor: .textBackgroundColor)
        #else
        Color(uiColor: .tertiarySystemFill)
        #endif
    }
    /// The ground of a part that is set off a little from a dialog.
    static var insetGround: Color {
        #if os(macOS)
        Color(nsColor: .quaternaryLabelColor).opacity(0.25)
        #else
        Color(uiColor: .secondarySystemBackground)
        #endif
    }
    static var hairline: Color {
        #if os(macOS)
        Color(nsColor: .separatorColor)
        #else
        Color(uiColor: .separator)
        #endif
    }
    /// Behind what is selected. `isEmphasized`: the keys go to its list.
    static func selectionGround(isEmphasized: Bool) -> Color {
        #if os(macOS)
        Color(nsColor: isEmphasized ? .selectedContentBackgroundColor : .unemphasizedSelectedContentBackgroundColor)
        #else
        isEmphasized ? .accentColor : Color(uiColor: .systemFill)
        #endif
    }
}

extension View {
    /// The Delete key, on a Mac.
    @ViewBuilder func onDeleteKey(_ delete: @escaping () -> Void) -> some View {
        #if os(macOS)
        onDeleteCommand(perform: delete)
        #else
        self
        #endif
    }
}

extension View {
    /// A button that is on or off and draws that itself: for VoiceOver and Voice Control a toggle, with the system's words for its state.
    func accessibleToggle(_ label: String, isOn: Bool, toggle: @escaping () -> Void) -> some View {
        accessibilityRepresentation { Toggle(label, isOn: Binding { isOn } set: { _ in toggle() }) }
    }
}

/// What sets a control off that draws itself. With Increase Contrast its tint is not enough: it gets an edge, as the system's own controls do.
private struct ControlGround<Form: InsettableShape>: ViewModifier {
    let fill: Color, edge: Color, width: CGFloat, isSelected: Bool, shape: Form
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let isIncreased = contrast == .increased
        content.background(isSelected ? .accentColor.opacity(0.16) : fill, in: shape)
            .overlay { shape.strokeBorder(isSelected ? .accentColor : isIncreased ? .primary : edge, lineWidth: isSelected && isIncreased ? width + 1 : width).accessibilityHidden(true) }
    }
}
extension View {
    /// Behind a few words that stand out from what is beside them.
    func quietGround(_ fill: Color, in shape: some InsettableShape) -> some View { modifier(ControlGround(fill: fill, edge: .clear, width: 1, isSelected: false, shape: shape)) }
    /// Behind one of several choices. `width`: of the edge of the selected one.
    func choiceGround(isSelected: Bool, _ fill: Color, edge: Color = .clear, width: CGFloat = 1, in shape: some InsettableShape) -> some View {
        modifier(ControlGround(fill: fill, edge: edge, width: isSelected ? width : 1, isSelected: isSelected, shape: shape))
    }
}
