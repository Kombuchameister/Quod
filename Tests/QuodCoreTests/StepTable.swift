import XCTest
@testable import QuodCore

/// Steps checked together in one context, each with what may come of it.
struct StepTable {
    var given: [String] = []
    var definitions: [String] = []
    var equations: [String] = []
    var steps: [(left: String, right: String, allowed: Set<Verdict>)]

    static let passes: Set<Verdict> = [.verified, .numeric, .byDefinition, .approximate]
    static let open: Set<Verdict> = [.unchecked, .needsContext]
    /// A false step: caught or open, never passed.
    static let notPassed: Set<Verdict> = [.wrong, .unchecked, .needsContext, .conditional]

    @discardableResult
    func check(sympy: Bool, file: StaticString = #filePath, line: UInt = #line) async throws -> [StepResult] {
        if !sympy { try XCTSkipIf(WolframRunner.kernels.isEmpty, "No Wolfram kernel") }
        let planned = steps.enumerated().map { index, step -> PlannedStep in
            var planned = PlannedStep(id: index + 1, left: step.left, right: step.right, uses: equations)
            planned.equations = equations
            if step.right.isEmpty { (planned.left, planned.claim) = ("", step.left) }
            return planned
        }
        let context = given.map { ContextItem(id: $0, kind: .domain, latex: $0, wolfram: $0, grounding: .paper(page: 1)) }
            + equations.map { ContextItem(id: $0, kind: .relation, latex: $0, wolfram: $0, grounding: .paper(page: 1)) }
            + definitions.map { code in
                let sides = code.components(separatedBy: " :> ")
                return ContextItem(id: code, kind: .definition, latex: code, symbol: sides[0], wolfram: sides[1], grounding: .paper(page: 1))
            }
        let results = try await sympy ? Checker.run(steps: planned, context: context, missing: [], with: SymPyRunner()).results
            : Checker.run(steps: planned, context: context, missing: [], with: WolframRunner()).results
        for (step, result) in zip(steps, results) {
            XCTAssertTrue(step.allowed.contains(result.verdict),
                          "\(step.left) = \(step.right), \(given): \(result.verdict) \(result.finding)", file: file, line: line)
        }
        return results
    }
}
