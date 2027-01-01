/// `reset_parameter`: takes the saved value of a parameter away, so that the template's default counts again. It also
/// removes one the template no longer declares.
struct ResetParameter: OperationCommand {
    static let shape = OperationShape(ParameterTarget.fields, rule: ParameterTarget.problem)

    private let target: ParameterTarget
    init(_ address: ParameterAddress) throws {
        target = try ParameterTarget(address)
        try target.checkPlace()
    }

    func run(in run: inout CommandRun) throws {
        let located = try target.locate(in: run)
        if target.saved(in: run, located) == nil {
            // Fine for a parameter there is; a mistyped one is refused.
            _ = try target.declaration(in: run, located)
            return
        }
        run.setParameter(target.address(in: located), in: located, to: nil)
        target.report("Reset ", in: &run, located)
    }
}
