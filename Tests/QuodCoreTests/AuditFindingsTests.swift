import XCTest
@testable import QuodCore

/// Conditions taken apart by their brackets, equations that are what a step claims, how a result is told, and steps that hold for some
/// signs only.
final class AuditFindingsTests: XCTestCase {
    private func item(_ id: String, _ code: String, _ grounding: Grounding = .paper(page: 1), _ kind: ContextItem.Kind = .relation,
                      symbol: String = "", parameters: [String] = []) -> ContextItem {
        ContextItem(id: id, kind: kind, latex: code, symbol: symbol, parameters: parameters, wolfram: code, grounding: grounding)
    }

    private func step(_ id: Int, _ left: String, _ right: String, _ equations: [String] = []) -> PlannedStep {
        var step = PlannedStep(id: id, left: left, right: right, uses: equations)
        step.equations = equations
        return step
    }

    private func run(_ steps: [PlannedStep], _ context: [ContextItem], sympy: Bool) async throws -> [StepResult] {
        if !sympy { try XCTSkipIf(WolframRunner.kernels.isEmpty, "No Wolfram kernel") }
        return try await sympy ? Checker.run(steps: steps, context: context, missing: [], with: SymPyRunner()).results
            : Checker.run(steps: steps, context: context, missing: [], with: WolframRunner()).results
    }

    // MARK: Brackets

    func testOnlyBracketsThatBelongTogetherAreTakenOff() {
        XCTAssertEqual(Routine.conjuncts("(a + b) == (c + d)"), ["(a + b) == (c + d)"])
        XCTAssertEqual(Routine.conjuncts("(x == 1) || (x == 2)"), ["(x == 1) || (x == 2)"])
        XCTAssertEqual(Routine.conjuncts("And[a, b] && And[c, d]"), ["a", "b", "c", "d"])
        XCTAssertEqual(Routine.conjuncts("((a > 0) && (b > 0))"), ["a > 0", "b > 0"])
        XCTAssertEqual(Routine.inside("Element[", "Element[x, Reals] && Element[y, Reals]"), nil)
        XCTAssertEqual(Routine.inside("Element[", " Element[f[x], Reals] "), "f[x], Reals")
        XCTAssertEqual(Routine.denominators(in: "1/((a) + (b))"), ["(a)+(b)"])
        XCTAssertEqual(Routine.tex("(a)+(b)"), "(a)+(b)")
        XCTAssertEqual(Routine.tex("Sqrt[a]+Sqrt[b]"), "Sqrt[a]+Sqrt[b]")
    }

    func testAMomentTimesAnotherIsNotOneFiniteMoment() {
        let steps = [step(1, "Expectation[x] Expectation[y]", "m")]
        func routine(_ code: String) -> Bool { Routine.items(in: [item("f", code, .notFound, .domain)], for: steps)["f"] != nil }
        XCTAssertTrue(routine("Expectation[x] < Infinity"))
        XCTAssertTrue(routine("Abs[Expectation[x]] < Infinity"))
        XCTAssertFalse(routine("Expectation[x] + Expectation[y] < Infinity"))
        XCTAssertFalse(routine("Element[x, Reals] || Element[y, Reals]"))
    }

    func testASizeIsFoundInADeclarationOfSeveral() {
        let context = [item("d", "Element[A, Matrices[{n, n}, Reals]] && Element[b, Reals]", .paper(page: 1), .domain), item("n", "n >= 1", .notFound, .domain)]
        let one = step(1, "Tr[A]", "b")
        XCTAssertEqual(Routine.items(in: context, for: [one])["n"]?.concerns(one, context), true)
    }

    private func bracketsInTheSelection(sympy: Bool) async throws {
        for (code, right) in [("(a + b) == (c + d)", "c + d - b"), ("(a == c) || (a == d)", "c")] {
            let results = try await run([step(1, "x + x", "2 x"), step(2, "a", right, ["s"])], [item("s", code, .screen)], sympy: sympy)
            XCTAssertEqual(results[0].verdict, .verified, "\(code): \(results[0].finding)")
            XCTAssertTrue([.conditional, .unchecked].contains(results[1].verdict), "\(code): \(results[1].verdict) \(results[1].finding)")
        }
    }
    func testAnEquationInBracketsCostsNoOtherStepWolfram() async throws { try await bracketsInTheSelection(sympy: false) }
    func testAnEquationInBracketsCostsNoOtherStepSymPy() async throws { try await bracketsInTheSelection(sympy: true) }

    // MARK: Delta functions

    private func deltas(sympy: Bool) async throws {
        try await StepTable(given: ["a > 0", "Element[x, Reals]"], steps: [
            ("DiracDelta[a x]", "DiracDelta[x]", StepTable.notPassed),
            ("D[HeavisideTheta[x], x]", "2 DiracDelta[x]", StepTable.notPassed),
            ("D[HeavisideTheta[x], x]", "DiracDelta[x]", [.verified]),
        ]).check(sympy: sympy)
    }
    func testDeltaFunctionsOfARealVariableWolfram() async throws { try await deltas(sympy: false) }
    func testDeltaFunctionsOfARealVariableSymPy() async throws { try await deltas(sympy: true) }

    // MARK: What a step claims, and what only the selection states

    private func equationsAsTheClaim(sympy: Bool) async throws {
        let unrelated = item("u", "z > 5", .notFound, .domain)
        for (code, holds) in [("(p + q)^2 == p^2 + 2 p q + q^2", true), ("(p + q)^2 == p^2 + p q + q^2", false)] {
            let alone = try await run([step(1, "", "", ["s"])], [item("s", code, .screen)], sympy: sympy)[0]
            let beside = try await run([step(1, "", "", ["s"])], [item("s", code, .screen), unrelated], sympy: sympy)[0]
            XCTAssertEqual(alone.verdict == .verified, holds, alone.finding)
            XCTAssertEqual(alone.verdict, beside.verdict, beside.finding)
        }
        // Nor is a step shown by another one's claim being its own again, or an equation by itself where the context says otherwise.
        let both = try await run([step(1, "", "", ["s"]), step(2, "a", "2 b")], [item("s", "a == 2 b", .screen), unrelated], sympy: sympy)
        XCTAssertFalse(StepTable.passes.contains(both[1].verdict), "\(both[1].verdict) \(both[1].finding)")
        for (code, given) in [("a == 2 b", "a == 3 b"), ("a == a + 1", "b > 0")] {
            let result = try await run([step(1, "", "", ["s"])], [item("s", code, .screen), item("g", given), unrelated], sympy: sympy)[0]
            XCTAssertFalse(StepTable.passes.contains(result.verdict), "\(code), \(given): \(result.verdict) \(result.finding)")
        }
        let follows = try await run([step(1, "", "", ["s"])], [item("s", "a == 6 c", .screen), item("g", "a == 3 b"), item("h", "b == 2 c"), unrelated], sympy: sympy)[0]
        XCTAssertNotEqual(follows.verdict, .wrong, follows.finding)
    }
    func testAnUnrelatedConditionDoesNotChangeAnEquationWolfram() async throws { try await equationsAsTheClaim(sympy: false) }
    func testAnUnrelatedConditionDoesNotChangeAnEquationSymPy() async throws { try await equationsAsTheClaim(sympy: true) }

    func testADefinitionIsWrittenAsOneEquation() {
        func says(_ symbol: String, _ parameters: [String], _ code: String) -> [String] {
            Premise.split(item("d", code, .screen, .definition, symbol: symbol, parameters: parameters), claims: []).stated
        }
        XCTAssertEqual(says("Subscript[E, n]", ["n"], "h w n"), ["Subscript[E, n] == (h w n)"])
        XCTAssertEqual(says("f", ["x"], "x^2"), ["f[x] == (x^2)"])
        XCTAssertEqual(says("f", ["x"], "Function[{x}, x^2]"), ["f[x] == (x^2)"])
        XCTAssertEqual(says("f", ["x", "y"], "Function[{x, y}, g[x, y]]"), ["f[x, y] == (g[x, y])"])
        XCTAssertEqual(says("c", [], "a + b"), ["c == (a + b)"])
        XCTAssertEqual(ContextItem.definition(of: "f", parameters: ["x"], as: "Function[{x}, x^2]"), "f :> Function[{x}, x^2]")
        XCTAssertEqual(ContextItem.definition(of: "f", parameters: ["x"], as: "Function[{x}, x][x] + Function[{x}, x][1]"),
                       "f :> Function[{x}, Function[{x}, x][x] + Function[{x}, x][1]]")
    }

    func testASubscriptThatCountsIsShownAsOneSymPy() async throws {
        let context = [item("d", "h w n", .screen, .definition, symbol: "Subscript[E, n]", parameters: ["n"]), item("h", "h > 0", .paper(page: 1), .domain)]
        let result = try await run([step(1, "Subscript[E, n]/h", "w n")], context, sympy: true)[0]
        XCTAssertFalse(result.finding.contains("rsub"), result.finding)
        XCTAssertTrue(result.finding.contains("E_{n}"), result.finding)
    }

    // MARK: How a result is told

    func testTheVerdictAndItsDetailsComeFromTheSameAnswer() throws {
        func answer(_ text: String) throws -> JSONValue { try JSONValue.parse(Data(text.utf8)) }
        let proved = try answer(#"{"tag":"VERIFIED","evidence":[]}"#), tested = try answer(#"{"tag":"NUMERIC_OK","points":12,"only":"positive","evidence":[]}"#)
        let weaker = Checker.judge(step(1, "a", "b"), proved, without: tested, context: [], missing: [])
        XCTAssertEqual(weaker.verdict, .numeric)
        XCTAssertEqual(weaker.finding, "Agrees at 12 test points, but was not proved. Only positive values could be evaluated.")
        let stronger = Checker.judge(step(1, "a", "b"), tested, without: proved, context: [], missing: [])
        XCTAssertEqual(stronger.verdict, .verified)
        XCTAssertFalse(stronger.finding.contains("test point"), stronger.finding)
    }

    private func wording(sympy: Bool) async throws {
        let conditional = try await run([step(1, "y", "x", ["e"])], [item("e", "y == Sqrt[x^2]")], sympy: sympy)[0]
        XCTAssertEqual(conditional.verdict, .conditional, conditional.finding)
        XCTAssertTrue(conditional.finding.hasPrefix("Holds for "), conditional.finding)
        if !sympy { XCTAssertTrue(conditional.evidence?.contains { $0.label.contains("without that condition") } == true, "\(String(describing: conditional.evidence))") }
        let compared = try await run([step(1, "a^2", "5 b^2", ["e"])], [item("e", "a == 2 b")], sympy: sympy)[0]
        XCTAssertEqual(compared.verdict, .wrong, compared.finding)
        XCTAssertFalse(compared.finding.contains("Solving"), compared.finding)
        XCTAssertTrue(compared.finding.contains("The equations do not give this."), compared.finding)
        let solved = try await run([step(1, "a", "3 b", ["e"])], [item("e", "a == 2 b")], sympy: sympy)[0]
        XCTAssertTrue(solved.finding.contains("Solving the equations gives something else."), solved.finding)
    }
    func testWhatIsSaidOfEquationsWolfram() async throws { try await wording(sympy: false) }
    func testWhatIsSaidOfEquationsSymPy() async throws { try await wording(sympy: true) }

    // MARK: Conditions on signs

    /// The verdict of a step, and what its condition says.
    private func condition(_ left: String, _ right: String, _ given: [String] = [], from equation: String? = nil, sympy: Bool, is verdict: Verdict,
                           _ says: String = "", line: UInt = #line) async throws {
        let context = given.map { item($0, $0, .paper(page: 1), .domain) } + (equation.map { [item("e", $0)] } ?? [])
        let result = try await run([step(1, left, right, equation == nil ? [] : ["e"])], context, sympy: sympy)[0]
        let plain = result.finding.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: #"\geq"#, with: ">=")
            .replacingOccurrences(of: #"\wedge"#, with: "&").replacingOccurrences(of: #"\land"#, with: "&")
        XCTAssertEqual(result.verdict, verdict, "\(left) = \(right), \(given): \(result.finding)", line: line)
        if !says.isEmpty { XCTAssertTrue(plain.contains("for$\(says)$,"), "\(left) = \(right), \(given): \(result.finding)", line: line) }
    }

    private func withEquations(sympy: Bool) async throws {
        try await condition("1/Sqrt[w]", "1/k", from: "w == k^2", sympy: sympy, is: .conditional, "k>0")
        try await condition("Sqrt[w]", "k", from: "w == k^2", sympy: sympy, is: .conditional, "k>=0")
        try await condition("Log[p]", "Log[a] + Log[b]", from: "p == a b", sympy: sympy, is: .conditional, "b>0")
        for range in ["-1 < x < 1", "x > -2", "x < 0"] { try await condition("y", "x", [range], from: "y == Sqrt[x^2]", sympy: sympy, is: .wrong) }
        try await condition("y", "x", ["Element[x, Reals]"], from: "y == Sqrt[x^2]", sympy: sympy, is: .conditional, "x>=0")
    }
    func testTheConditionWithEquationsIsTheRightOneWolfram() async throws { try await withEquations(sympy: false) }
    func testTheConditionWithEquationsIsTheRightOneSymPy() async throws { try await withEquations(sympy: true) }

    private func functionSigns(sympy: Bool) async throws {
        let result = try await run([step(1, "Sqrt[w]", "f[x]", ["e"]), step(2, "Sqrt[w]", "-f[x]", ["e"])],
                                   [item("e", "w == f[x]^2"), item("d", "f[x] > 0", .paper(page: 1), .domain)], sympy: sympy)
        XCTAssertTrue(StepTable.passes.contains(result[0].verdict), result[0].finding)
        XCTAssertFalse(result[0].finding.contains("Only positive"), result[0].finding)
        XCTAssertEqual(result[1].verdict, .wrong, result[1].finding)
    }
    func testTheSignOfAFunctionIsUsedWolfram() async throws { try await functionSigns(sympy: false) }
    func testTheSignOfAFunctionIsUsedSymPy() async throws { try await functionSigns(sympy: true) }

    private func withoutEquations(sympy: Bool) async throws {
        let real = ["Element[x, Reals]"], two = ["Element[a | b, Reals]"]
        try await condition("Sqrt[x^2]", "x", real, sympy: sympy, is: .conditional, "x>=0")
        try await condition("Sqrt[n^2]", "n", ["Element[n, Integers]"], sympy: sympy, is: .conditional, "n>=0")
        try await condition("1/Sqrt[x^2]", "1/x", real, sympy: sympy, is: .conditional, "x>0")
        try await condition("Sqrt[x^2]", "x", real + ["x != 0"], sympy: sympy, is: .conditional, "x>0")
        // Every sign that it takes is named, and none that it does not.
        try await condition("Sqrt[a^2 b^2]", "a b", two, sympy: sympy, is: .conditional, "a>=0&b>=0")
        try await condition("Sqrt[a^2] + b", "a + b", two, sympy: sympy, is: .conditional, "a>=0")
        // A stated sign or range that allows the values at which it fails.
        for range in ["x < 0", "-1 < x < 1", "x > -2"] { try await condition("Sqrt[x^2]", "x", [range], sympy: sympy, is: .wrong) }
        try await condition("Sqrt[x^2]", "x", ["x > 0"], sympy: sympy, is: .verified)
        // Wrong for positive values too, near or far.
        for right in ["2 x", "-x", "x + 1"] { try await condition("Sqrt[x^2]", right, real, sympy: sympy, is: .wrong) }
        try await condition("Sqrt[(x - 1)^2]", "x - 1", real, sympy: sympy, is: .wrong)
        try await condition("Abs[x - 30]", "30 - x", real, sympy: sympy, is: .wrong)
        try await condition("Sqrt[a^2 b^2]", "a^2 b", two, sympy: sympy, is: .wrong)
    }
    func testAStepForSomeSignsOnlyIsConditionalWolfram() async throws { try await withoutEquations(sympy: false) }
    func testAStepForSomeSignsOnlyIsConditionalSymPy() async throws { try await withoutEquations(sympy: true) }

    /// x can only be negative where y is, which the step does not name.
    private func ordered(sympy: Bool) async throws {
        try await condition("Sqrt[x^2]", "x", ["Element[x | y, Reals]", "x > y"], sympy: sympy, is: .wrong)
        try await condition("Sqrt[x^2]", "x", ["Element[x | y | z, Reals]", "y > z"], sympy: sympy, is: .conditional, "x>=0")
        try await condition("Sqrt[(x + 30)^2 (y + 30)^2]", "(x + 30) (y + 30)", ["Element[x | y, Reals]"], sympy: sympy, is: .conditional, "x>=0&y>=0")
        let results = try await run([PlannedStep(id: 1, left: "", right: "", claim: "x > 0"), step(2, "Sqrt[(x - y)^2]", "x - y")],
                                    [item("d", "x > y", .paper(page: 1), .domain)], sympy: sympy)
        XCTAssertFalse(StepTable.passes.contains(results[0].verdict), results[0].finding)
        XCTAssertTrue(StepTable.passes.contains(results[1].verdict), results[1].finding)
    }
    func testAConditionOnAnotherNameIsMetWithEitherSignWolfram() async throws { try await ordered(sympy: false) }
    func testAConditionOnAnotherNameIsMetWithEitherSignSymPy() async throws { try await ordered(sympy: true) }

    private func inequalities(sympy: Bool) async throws {
        let result = try await run([PlannedStep(id: 1, left: "", right: "", claim: "x^3 >= 0")], [item("d", "Element[x, Reals]", .paper(page: 1), .domain)], sympy: sympy)[0]
        XCTAssertNotEqual(result.verdict, .conditional, result.finding)
        XCTAssertFalse(StepTable.passes.contains(result.verdict), result.finding)
    }
    func testAnInequalityKeepsItsVerdictWolfram() async throws { try await inequalities(sympy: false) }
    func testAnInequalityKeepsItsVerdictSymPy() async throws { try await inequalities(sympy: true) }
}
