import ImageFlowBookCore

/// One thing that is wrong with the arguments, as a Zod issue.
struct ArgumentIssue {
    enum Step: Equatable { case key(String), index(Int) }
    /// Whether the checks that follow at the same place still run. `stops` also ends the length checks, which `ends` does not.
    enum Effect { case goesOn, ends, stops }

    var path: [Step] = []
    var message: String
    var effect = Effect.ends
    /// The keys an object does not have.
    var unknownKeys: [String]?

    func under(_ step: Step) -> ArgumentIssue { var copy = self; copy.path.insert(step, at: 0); return copy }

    static func expected(_ type: String, _ value: JSON?, _ message: String?, effect: Effect = .ends) -> ArgumentIssue {
        ArgumentIssue(message: message ?? "Invalid input: expected " + type + ", received " + name(ofTypeOf: value), effect: effect)
    }
    private static func name(ofTypeOf value: JSON?) -> String {
        switch value {
        case nil: return "undefined"
        case .null?: return "null"
        case .bool?: return "boolean"
        case .number(let number)?: return number.isFinite ? "number" : number < 0 ? "-Infinity" : "Infinity"
        case .string?: return "string"
        case .array?: return "array"
        case .object?: return "object"
        }
    }
    /// `1`, `"left"`, `true`, as messages list the values there are.
    static func shown(_ value: Value) -> String {
        if let text = value.text { return "\"" + text.text + "\"" }
        return String(decoding: JSONText.compact(value), as: UTF8.self)
    }
    static func size(_ word: String, _ origin: String, _ relation: String, _ limit: Double, _ unit: String? = nil) -> String {
        "Too " + word + ": expected " + origin + (unit == nil ? " to be " : " to have ") + relation + JSONText.number(limit) + (unit.map { " " + $0 } ?? "")
    }
}
