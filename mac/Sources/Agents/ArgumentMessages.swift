import ImageFlowBookCore

/// What an agent is told about arguments that were refused: `parseMcpArguments` (src/mcp-contract.ts).
struct ArgumentMessages {
    let rules: ArgumentRules, tool: AgentTool, arguments: JSON?

    func text(_ found: [ArgumentIssue]) -> String {
        let issues = previewTargetIssues(found)
        var messages = issues.prefix(4).map(message)
        if issues.count > messages.count { messages.append(String(issues.count - messages.count) + " more validation issues.") }
        return messages.joined(separator: "\n")
    }

    private func message(_ issue: ArgumentIssue) -> String {
        var path = ""
        for (index, step) in issue.path.enumerated() {
            switch step {
            case .index(let number): path += "[" + String(number) + "]"
            case .key(let name): path += (index > 0 ? "." : "") + Self.start(of: name, 80)
            }
        }
        func error(_ message: String) -> String { path.isEmpty ? message : path + ": " + message }
        if let misplaced = misplacedKeys(issue) { return error(misplaced) }

        let isDraft = issue.path.first == .key("draft"), steps = Array(isDraft ? issue.path.dropFirst() : issue.path[...])
        guard steps.count > 1, steps[0] == .key("operations"), case .index(let index) = steps[1] else { return error(Self.start(of: issue.message, 300)) }
        let batch = (isDraft ? arguments?.object?.object("draft") : arguments?.object)?.array("operations")?.items ?? []
        let given = batch.indices.contains(index) ? batch[index].object?.string("op") : nil
        let name = given.flatMap { given in operationNames.first { ExactString($0) == ExactString(given) } }
        if name == nil && steps.count > 2 && steps[2] == .key("op") { return error("Choose an op from " + operationNames.joined(separator: ", ") + ".") }
        return error((name.map { $0 + " — " } ?? "") + Self.start(of: issue.message, 300))
    }
    /// `slice(0, count)`. Half a character at the end, which a Swift string cannot hold, becomes U+FFFD.
    private static func start(of text: String, _ count: Int) -> String {
        text.utf16.count <= count ? text : String(decoding: text.utf16.prefix(count), as: UTF16.self)
    }
    private var operationNames: [String] {
        for case .choice(_, let options) in rules.schemas.map(\.kind) { return options.map(\.name) }
        return []
    }

    // MARK: Previews

    /// Keys of a preview target put beside it, in `preview` itself: the message says where they belong.
    private func misplacedKeys(_ issue: ArgumentIssue) -> String? {
        guard let unknown = issue.unknownKeys, issue.path.last == .key("preview") else { return nil }
        let misplaced = unknown.filter { key in Self.targetKeys.contains(ExactString(key)) }
        if misplaced.isEmpty { return nil }
        return misplaced.map { "\"" + $0 + "\"" }.joined(separator: ", ") + (misplaced.count == 1 ? " belongs" : " belong")
            + " inside preview.target, such as { \"target\": { \"spreads\": [...], \"columns\": 3 } }."
    }
    private static let targetKeys: Set<ExactString> = ["spread", "spreads", "columns", "side", "page", "box", "element", "paddingMm", "cover", "picker", "family", "current", "choose"]

    /// A preview target that fits no shape is answered with the list of shapes; one whose keys fit a shape with what is
    /// wrong in that shape. Only check_book has one, as `preview.target`.
    private func previewTargetIssues(_ issues: [ArgumentIssue]) -> [ArgumentIssue] {
        let path: [ArgumentIssue.Step] = [.key("preview"), .key("target")]
        guard let root = rules.tools[tool], let preview = rules.field("preview", of: root), let place = rules.field("target", of: preview),
              case .union(let options) = rules.schemas[place].kind,
              let target = arguments?.object?.object("preview")?["target"] else { return issues }
        let shapes = options.map { rules.check(target, against: $0).issues }
        // The target fits a shape: the issue is another rule's about it, such as a batch reference outside a draft.
        if shapes.contains(where: \.isEmpty) { return issues }
        let isObject = target.object
        let fitting = shapes.first { $0.allSatisfy { issue in
            guard issue.unknownKeys == nil else { return false }
            guard case .key(let name)? = issue.path.first else { return true }
            return isObject?.has(name) ?? false
        } }
        var isAnswered = false
        return issues.flatMap { issue -> [ArgumentIssue] in
            guard issue.path.starts(with: path) else { return [issue] }
            defer { isAnswered = true }
            if isAnswered { return [] }
            return fitting?.map { inner in var inner = inner; inner.path = path + inner.path; return inner } ?? [ArgumentIssue(path: path, message: Self.targets)]
        }
    }
    /// `previewTargets` (src/preview.ts)
    private static let targets = "Use {spread} for a spread, {spread, side} for one page, {page} with a positive page number and expectedRevision, {cover: true} for a cover, {spread, box} or {cover: true, box} for a close-up (also accepts element), {spreads: [...]} for a contact sheet, or {spread, picker: true} for a layout family's picker."
}
