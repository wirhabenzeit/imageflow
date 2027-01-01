import SwiftUI

/// Where the controls of a bar stand that has the one of several rows which fits (`ViewThatFits`), and which row that is. Each row has views of its own, so what has to outlast a change of
/// row, such as a field with the focus or an open popover, lies over the bar at the place its row keeps for it (`overControlPlaces`).
struct ControlPlaces: PreferenceKey {
    /// `row`: the number of the row, as `controlPlace` was given it.
    struct Place { let row: Int, bounds: Anchor<CGRect> }
    static var defaultValue: [String: Place] { [:] }
    static func reduce(value: inout [String: Place], nextValue: () -> [String: Place]) { value.merge(nextValue()) { $1 } }
}

extension View {
    func controlPlace(_ name: String, row: Int) -> some View {
        anchorPreference(key: ControlPlaces.self, value: .bounds) { [name: .init(row: row, bounds: $0)] }
    }

    /// `content` gets the place of every control by its name, in the coordinates of this view.
    func overControlPlaces<Content: View>(@ViewBuilder _ content: @escaping (_ row: Int, _ places: [String: CGRect]) -> Content) -> some View {
        overlayPreferenceValue(ControlPlaces.self) { places in
            GeometryReader { bar in content(places.values.first?.row ?? 0, places.mapValues { bar[$0.bounds] }) }
        }
    }

    /// At a place of `overControlPlaces`.
    func placed(at place: CGRect) -> some View {
        frame(width: place.width, height: place.height).position(x: place.midX, y: place.midY)
    }
}

/// What a popover of a control hangs on that `overControlPlaces` has the place of. Clicks go through it.
struct PopoverPlace: View {
    var body: some View { Color.clear.allowsHitTesting(false).accessibilityHidden(true) }
}
