import XCTest
@testable import QuodCore

/// A name that the given equation is only a power of, as a speed from its square. The root is never picked silently.
final class RootTests: XCTestCase {
    private let passes: Set<Verdict> = [.verified, .numeric, .byDefinition, .approximate]
    private let orbit = ["v^2 == 2 G M/r"], positive = ["G > 0", "M > 0", "r > 0"]

    private func run(_ steps: [(String, String)], _ equations: [String], _ others: [String], sympy: Bool) async throws -> [StepResult] {
        if !sympy { try XCTSkipIf(WolframRunner.kernels.isEmpty, "No Wolfram kernel") }
        let planned = steps.enumerated().map { index, sides -> PlannedStep in
            var step = PlannedStep(id: index + 1, left: sides.0, right: sides.1, uses: equations)
            step.equations = equations
            return step
        }
        let context = equations.map { ContextItem(id: $0, kind: .relation, latex: $0, wolfram: $0, grounding: .paper(page: 1)) }
            + others.map { ContextItem(id: $0, kind: .domain, latex: $0, wolfram: $0, grounding: .paper(page: 1)) }
        return try await sympy ? Checker.run(steps: planned, context: context, missing: [], with: SymPyRunner()).results
            : Checker.run(steps: planned, context: context, missing: [], with: WolframRunner()).results
    }

    /// The equations, what is stated of the signs, the left side, its true right side and a false one.
    private func checkStated(sympy: Bool) async throws {
        let cases: [([String], [String], String, String, String)] = [
            (orbit, ["v > 0"] + positive, "v", "Sqrt[2 G M/r]", "Sqrt[G M/r]"),
            (orbit, ["v > 0"], "v", "Sqrt[2 G M/r]", "Sqrt[G M/r]"),
            (["m v^2/2 == G M m/r"], ["v > 0", "m > 0"] + positive, "v", "Sqrt[2 G M/r]", "Sqrt[G M/r]"),
            (["K == m v^2/2", "K == G M m/r"], ["v > 0", "m > 0"] + positive, "v", "Sqrt[2 G M/r]", "Sqrt[G M/r]"),
            (["w^2 == k/m"], ["w < 0", "k > 0", "m > 0"], "w", "-Sqrt[k/m]", "Sqrt[k/m]"),
            (["a^2 == 4"], ["a > 0"], "a", "2", "-2"),
            (["a^2 == 4"], ["a < 0"], "a", "-2", "2"),
        ]
        for (equations, others, left, right, wrong) in cases {
            let results = try await run([(left, right), (left, wrong)], equations, others, sympy: sympy)
            XCTAssertEqual(results[0].verdict, .verified, "\(left) == \(right), \(others): \(results[0].finding)")
            XCTAssertEqual(results[1].verdict, .wrong, "\(left) == \(wrong), \(others): \(results[1].finding)")
        }
    }

    func testARootWithItsSignStatedIsProved() async throws { try await checkStated(sympy: false) }
    func testSymPyProvesARootWithItsSignStated() async throws { try await checkStated(sympy: true) }

    /// Where nothing states the sign, the result says which one the step takes.
    private func checkUnstated(sympy: Bool) async throws {
        for others in [[], positive] {
            let results = try await run([("v", "Sqrt[2 G M/r]"), ("v", "Sqrt[G M/r]")], orbit, others, sympy: sympy)
            XCTAssertEqual(results[0].verdict, .conditional, results[0].finding)
            XCTAssertNotNil(results[0].finding.range(of: #"\$v *(>|\\geq) *0\$, which the context does not state"#, options: .regularExpression), results[0].finding)
            XCTAssertEqual(results[1].verdict, .wrong, results[1].finding)
        }
        let picked = try await run([("a", "2"), ("a", "-2"), ("a", "3")], ["a^2 == 4"], [], sympy: sympy)
        for result in picked.prefix(2) {
            XCTAssertFalse(passes.contains(result.verdict) || result.verdict == .wrong, "\(result.verdict) \(result.finding)")
        }
        XCTAssertTrue(picked[1].finding.contains("more than one value"), picked[1].finding)
        XCTAssertEqual(picked[2].verdict, .wrong, picked[2].finding)
    }

    func testARootWithNoSignStatedNamesIt() async throws { try await checkUnstated(sympy: false) }
    func testSymPyNamesTheSignOfARootWithNoneStated() async throws { try await checkUnstated(sympy: true) }

    /// One root of a quadratic is neither proved nor wrong, and what is assumed of the name can't be broken to call a step wrong.
    private func checkOther(sympy: Bool) async throws {
        let quadratic = try await run([("x", "(-b + Sqrt[b^2 - 4 a c])/(2 a)"), ("x", "(-b + Sqrt[b^2 - 4 a c])/a")],
                                      ["a x^2 + b x + c == 0"], ["a != 0"], sympy: sympy)
        XCTAssertFalse(passes.contains(quadratic[0].verdict) || quadratic[0].verdict == .wrong, "\(quadratic[0].verdict) \(quadratic[0].finding)")
        XCTAssertEqual(quadratic[1].verdict, .wrong, quadratic[1].finding)
        let single = try await run([("a", "Abs[2 b - c]")], ["a == 2 b - c"], ["a > 0", "Element[b, Reals]", "Element[c, Reals]"], sympy: sympy)
        XCTAssertNotEqual(single[0].verdict, .wrong, single[0].finding)
        let lambert = try await run([("x", "ProductLog[y]")], ["x Exp[x] == y"], ["Element[x, Reals]"], sympy: sympy)
        XCTAssertFalse(passes.contains(lambert[0].verdict), "\(lambert[0].verdict) \(lambert[0].finding)")
        let none = try await run([("v", "1")], ["v^2 == -1"], ["v > 0"], sympy: sympy)
        XCTAssertEqual(none[0].verdict, .unchecked, none[0].finding)
    }

    func testOneRootOfSeveralStaysOpen() async throws { try await checkOther(sympy: false) }
    func testSymPyLeavesOneRootOfSeveralOpen() async throws { try await checkOther(sympy: true) }
}
