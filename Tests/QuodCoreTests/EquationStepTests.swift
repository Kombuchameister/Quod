import XCTest
@testable import QuodCore

/// A step that changes a given equation, with something other than a plain name on its left. It is proved from the equations or
/// called wrong only at values that meet them.
final class EquationStepTests: XCTestCase {
    private let passes: Set<Verdict> = [.verified, .numeric, .byDefinition, .approximate]

    /// The equations given, the left side, its true right side and a false one.
    private let cases: [([String], String, String, String)] = [
        (["a == 2 b"], "a^2", "4 b^2", "5 b^2"),
        (["a == 2 b"], "a c", "2 b c", "3 b c"),
        (["a == 2 b"], "a/c", "2 b/c", "b/c"),
        (["a == 2 b"], "Exp[a]", "Exp[2 b]", "Exp[3 b]"),
        (["a == 2 b"], "Log[a]", "Log[2 b]", "Log[3 b]"),
        (["a == 2 c", "b == c"], "a + b", "3 c", "4 c"),
        (["a == 2 c"], "a^2 + b^2", "4 c^2 + b^2", "2 c^2 + b^2"),
        (["f[x] == 2 g"], "f[x]^2", "4 g^2", "2 g^2"),
        (["D[f[x], x] == 2 g"], "D[f[x], x]^2", "4 g^2", "2 g^2"),
        (["Subscript[a, 1] == 2 b"], "Subscript[a, 1]^2", "4 b^2", "3 b^2"),
    ]

    private func run(_ sides: (String, String), _ equations: [String], grounding: Grounding = .paper(page: 1), others: [String] = [],
                     sympy: Bool) async throws -> StepResult {
        if !sympy { try XCTSkipIf(WolframRunner.kernels.isEmpty, "No Wolfram kernel") }
        var step = PlannedStep(id: 1, left: sides.0, right: sides.1, uses: equations)
        step.equations = equations
        let context = equations.map { ContextItem(id: $0, kind: .relation, latex: $0, wolfram: $0, grounding: grounding) }
            + others.map { ContextItem(id: $0, kind: .domain, latex: $0, wolfram: $0, grounding: .paper(page: 1)) }
        return try await sympy ? Checker.run(steps: [step], context: context, missing: [], with: SymPyRunner()).results[0]
            : Checker.run(steps: [step], context: context, missing: [], with: WolframRunner()).results[0]
    }

    private func checkTrue(sympy: Bool) async throws {
        for (equations, left, right, _) in cases {
            let result = try await run((left, right), equations, sympy: sympy)
            XCTAssertEqual(result.verdict, .verified, "\(left) == \(right): \(result.finding)")
        }
        let same = try await run(("a^2", "4 b^2"), ["a == 2 b"], grounding: .screen, sympy: sympy)
        XCTAssertEqual(same.verdict, .verified, same.finding)
    }

    private func checkFalse(sympy: Bool) async throws {
        for (equations, left, _, wrong) in cases {
            let result = try await run((left, wrong), equations, sympy: sympy)
            XCTAssertEqual(result.verdict, .wrong, "\(left) == \(wrong): \(result.finding)")
        }
    }

    func testATrueStepFromAnEquationIsProved() async throws { try await checkTrue(sympy: false) }
    func testSymPyProvesATrueStepFromAnEquation() async throws { try await checkTrue(sympy: true) }
    func testAFalseStepFromAnEquationIsWrong() async throws { try await checkFalse(sympy: false) }
    func testSymPyCallsAFalseStepFromAnEquationWrong() async throws { try await checkFalse(sympy: true) }

    /// Steps that can't be settled by drawing values: none of them may be called wrong, and none passes unless it holds.
    private func checkOpen(sympy: Bool) async throws {
        let cases: [([String], [String], String, String)] = [
            (["a^2 + b^2 == -1"], ["Element[a, Reals]", "Element[b, Reals]"], "a^2", "-b^2 - 2"),
            (["a == 2 b"], ["b > 0", "a < 0"], "a^2", "5 b^2"),
            (["Sin[a] + a^5 == Cos[b] + b^7"], [], "a^2", "b^2"),
            (["y == x^2"], [], "D[y, x]", "2 x"),
            (["f[x] == x^2"], [], "D[f[x], x]^2", "4 x^2"),
            (["f[x] == 2 x"], [], "f[y]^2", "4 y^2"),
            (["y == x^2"], [], "Integrate[y, {x, 0, 1}]", "1/3"),
            (["y == x^2", "z == 1/3"], [], "z", "Integrate[y, {x, 0, 1}]"),
            (["a == 2 b"], ["a < 0", "b > 0"], "a", "5 b"),
            (["y == x + z", "z == -1"], ["z > 0"], "y", "x + 5"),
        ]
        for (equations, others, left, right) in cases {
            let result = try await run((left, right), equations, others: others, sympy: sympy)
            XCTAssertNotEqual(result.verdict, .wrong, "\(left) == \(right) from \(equations): \(result.finding)")
            XCTAssertFalse(passes.contains(result.verdict), "\(left) == \(right) from \(equations): \(result.verdict) \(result.finding)")
        }
    }

    func testAStepWithNoValuesToTryStaysOpen() async throws { try await checkOpen(sympy: false) }
    func testSymPyLeavesAStepWithNoValuesToTryOpen() async throws { try await checkOpen(sympy: true) }

    /// Each case of the equations counts, and a case that an assumption rules out does not.
    private func checkCases(sympy: Bool) async throws {
        for (equations, others, left, right) in [(["a^2 == 4"], [], "a^3", "8"), (["a b == 0"], [], "2 a", "0"),
                                                 (["a c == b c"], [], "2 a", "2 b"), (["a^2 == 4"], [], "a", "2"),
                                                 (["a^2 == 4"], [], "a", "-2"), (["a^2 == 4"], ["a > 0"], "a", "-2")] as [([String], [String], String, String)] {
            let result = try await run((left, right), equations, others: others, sympy: sympy)
            XCTAssertFalse(passes.contains(result.verdict), "\(left) == \(right) from \(equations): \(result.verdict) \(result.finding)")
        }
        let positive = try await run(("a^3", "8"), ["a^2 == 4"], others: ["a > 0"], sympy: sympy)
        XCTAssertEqual(positive.verdict, .verified, positive.finding)
    }

    func testEveryCaseOfTheEquationsCounts() async throws { try await checkCases(sympy: false) }
    func testSymPyCountsEveryCaseOfTheEquations() async throws { try await checkCases(sympy: true) }

    /// A step that is nothing but its equations has them to show: they are not its premises.
    private func checkEquationsAlone(sympy: Bool) async throws {
        for equations in [["a^2 == 4"], ["a + b == 3"], ["a^2 == 4 b^2", "a == b"]] {
            let result = try await run(("", ""), equations, sympy: sympy)
            XCTAssertFalse(passes.contains(result.verdict), "\(equations): \(result.verdict) \(result.finding)")
        }
    }

    func testEquationsThatAreTheStepAreNotTakenAsGiven() async throws { try await checkEquationsAlone(sympy: false) }
    func testSymPyDoesNotTakeAsGivenTheEquationsThatAreTheStep() async throws { try await checkEquationsAlone(sympy: true) }

    /// The equations, the sides of a step that holds only for some signs, a false right side, and the quantities the condition names.
    private let signed: [([String], String, String, String, [String])] = [
        (["E1 == m^2 c^2"], "Sqrt[E1]", "m c", "2 m c", ["c", "m"]),
        (["a^2 + b^2 == r^2"], "Sqrt[a^2 + b^2]", "r", "2 r", ["r"]),
        // The logarithm of a product holds where either factor is positive.
        (["p == a b"], "Log[p]", "Log[a] + Log[b]", "Log[a] + 2 Log[b]", ["b"]),
        (["y == 2 x"], "Abs[y]", "2 x", "3 x", ["x"]),
        (["w == k^2"], "1/Sqrt[w]", "1/k", "1/(2 k)", ["k"]),
        (["y == Sqrt[x^2]"], "y", "x", "2 x", ["x"]),
    ]

    /// Conditional, naming exactly these quantities as not negative.
    private func expect(_ result: StepResult, needs names: [String], _ label: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(result.verdict, .conditional, "\(label): \(result.finding)", file: file, line: line)
        XCTAssertTrue(result.finding.contains("which the context does not state."), "\(label): \(result.finding)", file: file, line: line)
        let condition = result.finding.components(separatedBy: ", which the context").first!
            .replacingOccurrences(of: "\\land", with: ",").replacingOccurrences(of: "\\wedge", with: ",").replacingOccurrences(of: " ", with: "")
        for name in ["E1", "a", "b", "c", "k", "m", "p", "r", "w", "x", "y"] {
            let named = condition.range(of: "(?<![A-Za-z\\\\])\(name)(\\\\geq|>)0", options: .regularExpression) != nil
            XCTAssertEqual(named, names.contains(name), "\(label), \(name): \(result.finding)", file: file, line: line)
        }
    }

    private func checkSigns(sympy: Bool) async throws {
        for (equations, left, right, wrong, names) in signed {
            expect(try await run((left, right), equations, sympy: sympy), needs: names, "\(left) == \(right)")
            let false_ = try await run((left, wrong), equations, sympy: sympy)
            XCTAssertEqual(false_.verdict, .wrong, "\(left) == \(wrong): \(false_.finding)")
        }
        let root = ("Sqrt[E1]", "m c"), equation = ["E1 == m^2 c^2"]
        let positive = try await run(root, equation, others: ["m > 0", "c > 0"], sympy: sympy)
        XCTAssertEqual(positive.verdict, .verified, positive.finding)
        // A sign that is stated is not asked for again, and one that lets the step fail leaves it wrong.
        expect(try await run(root, equation, others: ["m > 0"], sympy: sympy), needs: ["c"], "m > 0")
        expect(try await run(root, equation, others: ["Element[c, Reals]", "c != 0"], sympy: sympy), needs: ["c", "m"], "c real")
        expect(try await run(root, equation, others: ["Element[c, Reals]", "c != 0", "m > 0"], sympy: sympy), needs: ["c"], "c real, m > 0")
        for others in [["c < 0"], ["c < 0", "m > 0"], ["-1 < c < 1", "m > 0"]] {
            let result = try await run(root, equation, others: others, sympy: sympy)
            XCTAssertEqual(result.verdict, .wrong, "\(others): \(result.finding)")
        }
        for (equations, left, right, others) in [(["a^2 + b^2 == r^2"], "Sqrt[a^2 + b^2]", "r", "r < 0"), (["y == 2 x"], "Abs[y]", "2 x", "x < 0"),
                                                 (["w == k^2"], "1/Sqrt[w]", "1/k", "k < 0"), (["y == Sqrt[x^2]"], "y", "x", "x < 0")] {
            let result = try await run((left, right), equations, others: [others], sympy: sympy)
            XCTAssertEqual(result.verdict, .wrong, "\(left) == \(right), \(others): \(result.finding)")
        }
        // Both factors of the product can't be asked to have the sign stated for one, so a pass is what may not happen.
        let product = try await run(("Log[p]", "Log[a] + Log[b]"), ["p == a b"], others: ["a < 0"], sympy: sympy)
        XCTAssertFalse(passes.contains(product.verdict), product.finding)
    }

    func testAStepThatHoldsForSomeSignsIsConditional() async throws { try await checkSigns(sympy: false) }
    func testSymPyMakesAStepThatHoldsForSomeSignsConditional() async throws { try await checkSigns(sympy: true) }

    /// A selection equation that restates a claim true only for some signs proves no more than Conditional.
    private func checkOwnSignedClaim(sympy: Bool) async throws {
        for stated in ["Sqrt[E1] == m c", "E1 == (m c)^2", "Sqrt[E1]/(m c) == 1", "Sqrt[E1] - m c == 0"] {
            let result = try await run(("Sqrt[E1]", "m c"), [stated], grounding: .screen, sympy: sympy)
            XCTAssertFalse(passes.contains(result.verdict), "\(stated): \(result.verdict) \(result.finding)")
        }
    }

    func testARestatedSignedClaimIsNoBetterThanConditional() async throws { try await checkOwnSignedClaim(sympy: false) }
    func testSymPyKeepsARestatedSignedClaimFromPassing() async throws { try await checkOwnSignedClaim(sympy: true) }

    /// Solving for an expression is no new way for a selection equation to prove the step that it restates.
    private func checkOwnClaim(sympy: Bool) async throws {
        for stated in ["a^2 == 4 b^2", "4 b^2 == a^2", "a^2 - 4 b^2 == 0", "a^2/4 == b^2", "a^2/b^2 == 4",
                       "Exp[a^2] == Exp[4 b^2]", "Log[a^2] == Log[4 b^2]", "Sqrt[a^2] == 2 Sqrt[b^2]"] {
            let result = try await run(("a^2", "4 b^2"), [stated], grounding: .screen, sympy: sympy)
            XCTAssertFalse(passes.contains(result.verdict), "\(stated): \(result.verdict) \(result.finding)")
        }
        let other = try await run(("a^2", "4 b^2"), ["a == 2 b"], grounding: .screen, sympy: sympy)
        XCTAssertTrue(passes.contains(other.verdict), "\(other.verdict) \(other.finding)")
    }

    func testARearrangedSelectionEquationDoesNotProveItsStep() async throws { try await checkOwnClaim(sympy: false) }
    func testSymPyDoesNotProveAStepFromItsRearrangement() async throws { try await checkOwnClaim(sympy: true) }
}
