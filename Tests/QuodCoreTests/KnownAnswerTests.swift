import XCTest
@testable import QuodCore

/// Maths known to be true or false. Whatever else an engine says, it may not pass a false step or fail a true one.
final class KnownAnswerTests: XCTestCase {
    private enum Known { case holds, fails }
    private typealias Case = (left: String, right: String, given: [String], known: Known)

    private static let limits: [Case] = [
        ("Limit[Sin[x]/x, x -> 0]", "1", [], .holds),
        ("Limit[Sin[x]/x, {x -> 0}]", "1", [], .holds),
        ("Limit[(1 + x/n)^n, n -> Infinity]", "Exp[x]", ["Element[x, Reals]"], .holds),
        ("Limit[(1 + x/n)^(2 n), n -> Infinity]", "Exp[x]", ["Element[x, Reals]"], .fails),
        ("Limit[(1 - Cos[x])/x^2, x -> 0]", "1", [], .fails),
        (#"Limit[Abs[x]/x, x -> 0, Direction -> "FromAbove"]"#, "1", [], .holds),
        ("Limit[Abs[x]/x, x -> 0, Direction -> 1]", "-1", [], .holds),
    ]
    /// Statements, which go in without a left side.
    private static let statements: [Case] = [
        ("", "x^3 >= 0", ["Element[x, Reals]"], .fails),
        ("", "Exp[x] >= 1 + x + x^2/2", ["Element[x, Reals]"], .fails),
        ("", "a + b >= 2 Sqrt[a b]", ["Element[a, Reals]", "Element[b, Reals]"], .fails),
        ("", "a + b >= 2 Sqrt[a b]", ["a > 0", "b > 0"], .holds),
        ("", "Abs[a + b] == Abs[a] + Abs[b]", ["Element[a, Reals]", "Element[b, Reals]"], .fails),
        ("", "Abs[a + b] <= Abs[a] + Abs[b]", ["Element[a, Reals]", "Element[b, Reals]"], .holds),
        ("", "x^2 > 0", ["Element[x, Reals]"], .fails),
        ("", "x^2 + 1 >= 2 x", ["Element[x, Reals]"], .holds),
        ("", "Exp[x] >= 1 + x", ["Element[x, Reals]"], .holds),
        ("", "Tanh[x] < 1", ["Element[x, Reals]"], .holds),
        ("", "(x - 7919/1000)^2 >= 1/10^6", ["x > 0"], .fails),
        ("", "n^3 >= n", ["Element[n, Integers]"], .fails),
        ("", "x^3 <= 0", ["x <= 0"], .holds),
        ("", "x^3 >= 0", [], .fails),
    ]
    private static let integrals: [Case] = [
        ("Integrate[Cos[k x]/(x^2 + a^2), {x, -Infinity, Infinity}]", "Pi/a Exp[-a k]", ["k > 0", "a > 0"], .holds),
        ("Integrate[x Sin[k x]/(x^2 + a^2), {x, 0, Infinity}]", "Pi/2 Exp[-a k]", ["k > 0", "a > 0"], .holds),
        ("Integrate[x Sin[k x]/(x^2 + a^2), {x, 0, Infinity}]", "Pi/2 Exp[-2 a k]", ["k > 0", "a > 0"], .fails),
        ("Integrate[Log[1 + x^2]/(1 + x^2), {x, 0, Infinity}]", "Pi Log[2]", [], .holds),
        // Simplifying this one used to run on past its time limit.
        ("Integrate[Cos[k x]/(x^4 + 1), {x, -Infinity, Infinity}]", "Pi Exp[-k/Sqrt[2]] Sin[k/Sqrt[2] + Pi/4]", ["k > 0"], .holds),
        ("Integrate[Exp[-t^2 - t^5], {t, 0, x}] - Integrate[2 u Exp[-u^4 - u^10], {u, 0, Sqrt[x]}]", "0", ["x > 0"], .holds),
    ]
    private static let smallDifferences: [Case] = [
        ("x + 10^-12", "x", ["Element[x, Reals]"], .fails),
        ("Exp[Pi Sqrt[163]]", "262537412640768744", [], .fails),
        ("ArcTanh[x]", "1/2 Log[(1 + x)/(1 - x)]", ["-1 < x < 1"], .holds),
        ("Cosh[x] - Sinh[x]", "Exp[-x]", ["x > 0"], .holds),
        ("Sqrt[x^2 + 1] - x", "1/(Sqrt[x^2 + 1] + x)", ["Element[x, Reals]"], .holds),
    ]

    private func check(_ cases: [Case], undecidedAllowed: Bool = false, file: StaticString = #filePath, line: UInt = #line,
                       _ run: (PlannedStep, [ContextItem]) async throws -> StepResult) async throws {
        for item in cases {
            let step = item.left.isEmpty ? PlannedStep(id: 1, left: "", right: "", claim: item.right) : PlannedStep(id: 1, left: item.left, right: item.right)
            let result = try await run(step, item.given.map { ContextItem(id: $0, kind: .domain, latex: $0, wolfram: $0, grounding: .paper(page: 1)) })
            if undecidedAllowed, result.verdict == .unchecked { continue }
            let right: Set<Verdict> = item.known == .holds ? [.verified, .numeric] : [.wrong, .conditional]
            XCTAssertTrue(right.contains(result.verdict), "\(item.left) \(item.right) \(item.given): \(result.verdict.title). \(result.finding)", file: file, line: line)
        }
    }
    private func withSymPy(_ cases: [Case]) async throws {
        guard await SymPyRunner.resolvePython(requirePlot: false) != nil else { throw XCTSkip("SymPy environment not installed") }
        try await check(cases) { try await Checker.run(steps: [$0], context: $1, missing: [], with: SymPyRunner()).results[0] }
    }

    func testSymPyLimits() async throws { try await withSymPy(Self.limits) }
    func testSymPyStatements() async throws { try await withSymPy(Self.statements) }
    func testSymPyIntegrals() async throws { try await withSymPy(Self.integrals) }
    func testSymPySmallDifferences() async throws { try await withSymPy(Self.smallDifferences) }

    /// Wolfram may leave a statement open, but not get one wrong.
    func testWolframIsNeverWrong() async throws {
        try XCTSkipIf(WolframRunner.kernels.isEmpty, "No Wolfram kernel")
        try await check(Self.limits + Self.statements + Self.smallDifferences, undecidedAllowed: true) {
            try await Checker.run(steps: [$0], context: $1, missing: [], with: WolframRunner()).results[0]
        }
    }

    func testALimitThatDiffersFromEachSideIsNotGiven() async throws {
        guard await SymPyRunner.resolvePython(requirePlot: false) != nil else { throw XCTSkip("SymPy environment not installed") }
        let result = try await Checker.run(steps: [PlannedStep(id: 1, left: "Limit[Abs[x]/x, x -> 0]", right: "1")], context: [], missing: [], with: SymPyRunner()).results[0]
        XCTAssertEqual(result.verdict, .unchecked, result.finding)
    }

    func testAFailureSaysWhereAndShowsValuesThatDiffer() async throws {
        guard await SymPyRunner.resolvePython(requirePlot: false) != nil else { throw XCTSkip("SymPy environment not installed") }
        let reals = [ContextItem(id: "x", kind: .domain, latex: "", wolfram: "Element[x, Reals]", grounding: .paper(page: 1))]
        let steps = [PlannedStep(id: 1, left: "", right: "", claim: "x^3 >= 0"), PlannedStep(id: 2, left: "x + 10^-12", right: "x"),
                     PlannedStep(id: 3, left: "", right: "", claim: "x^2 > 0 && x < 7")]
        let found = try await Checker.run(steps: steps, context: reals, missing: [], with: SymPyRunner()).results.map(\.finding)
        XCTAssertTrue(found[0].hasPrefix("The statement is false. At x = -"), found[0])
        let sides = found[1].components(separatedBy: "left side = ").last?.dropLast().components(separatedBy: ", right side = ") ?? []
        XCTAssertEqual(Set(sides).count, 2, found[1])
        XCTAssertFalse(found[2].contains("left side"), found[2])
    }
}
