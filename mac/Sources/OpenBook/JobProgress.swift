/// How far a job of the book is, as its windows show it.
public struct JobProgress: Equatable, Sendable {
    public let text: String
    public var done: Int?
    public var total: Int?
    public var canCancel: Bool

    public init(text: String, done: Int? = nil, total: Int? = nil, canCancel: Bool = false) { (self.text, self.done, self.total, self.canCancel) = (text, done, total, canCancel) }
}
