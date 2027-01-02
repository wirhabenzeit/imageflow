import SwiftUI

/// A side pane on its way between its rail and its full form. What both have, the pictures above all, moves and grows from the one place to the other; what only the full form has,
/// as the words, folds up and fades. Each step follows from `opening` alone, so the pane can turn round anywhere on the way.
public struct PanelSlide: Equatable, Sendable {
    /// 0: the rail, 1: the full form.
    public var opening: CGFloat
    /// That of the full form. The content has it all the way, whatever the pane shows of it, so that no line is broken anew.
    public var width: CGFloat

    public init(opening: CGFloat, width: CGFloat) { (self.opening, self.width) = (opening, width) }

    /// Where the rail begins in the content of a pane at the trailing edge.
    var railEdge: CGFloat { width - PanelMode.compactExtent }
    /// How strong the words are: they are gone by half of the way, before the pictures come where they stand.
    var words: CGFloat { Self.words(at: opening) }
    static func words(at opening: CGFloat) -> CGFloat { min(1, max(0, 2 * opening - 1)) }
    func between(_ rail: CGFloat, _ full: CGFloat) -> CGFloat { rail.blended(with: full, opening) }
}

extension CGFloat {
    /// `part`: of the way to `other`.
    func blended(with other: CGFloat, _ part: CGFloat) -> CGFloat { self + (other - self) * part }
}
extension CGRect {
    func blended(with other: CGRect, _ part: CGFloat) -> CGRect {
        CGRect(x: minX.blended(with: other.minX, part), y: minY.blended(with: other.minY, part), width: width.blended(with: other.width, part), height: height.blended(with: other.height, part))
    }
}

/// Takes a part of the height that its content would have, which keeps its own.
private struct Unfolding: Layout {
    let part: CGFloat
    /// The height of it folded.
    let least: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let size = subviews.first?.sizeThatFits(proposal) ?? .zero
        return CGSize(width: size.width, height: least.blended(with: size.height, part))
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let content = subviews.first else { return }
        let height = content.sizeThatFits(proposal).height
        // What does not go stays in the middle of its line.
        content.place(at: CGPoint(x: bounds.minX, y: least > 0 ? bounds.midY - height / 2 : bounds.minY), proposal: ProposedViewSize(width: bounds.width, height: height))
    }
}

extension View {
    /// Folded up at 0, all there at 1. It fades with that unless it is `least` high when folded.
    func unfolded(_ part: CGFloat, least: CGFloat = 0) -> some View {
        Unfolding(part: part, least: least) { self }.opacity(least > 0 ? 1 : PanelSlide.words(at: part))
    }
}
