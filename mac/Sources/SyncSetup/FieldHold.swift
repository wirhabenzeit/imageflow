import Foundation

/// Whether the text field that has the focus holds back versions of other Macs. One in which something was typed does until it is left: that is nowhere else yet. One that only has the
/// focus does so for a short time, as the user may be about to type.
public struct FieldHold: Sendable {
    public static let patience: TimeInterval = 10
    private var before = "", isChanged = false, since: TimeInterval?
    public init() {}

    /// A field has the focus from now on, with this text in it.
    public mutating func began(with text: String, at now: TimeInterval) { (before, isChanged, since) = (text, false, now) }
    /// The user has typed, and this is the field's text now.
    public mutating func typed(_ text: String, at now: TimeInterval) { (isChanged, since) = (text != before, now) }
    /// No field has the focus.
    public mutating func ended() { (before, isChanged, since) = ("", false, nil) }

    public func holds(at now: TimeInterval) -> Bool { isChanged || since.map { now < $0 + Self.patience } ?? false }
    /// When it stops by itself.
    public var end: TimeInterval? { isChanged ? nil : since.map { $0 + Self.patience } }
}
