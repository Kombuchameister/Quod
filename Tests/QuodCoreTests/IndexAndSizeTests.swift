import XCTest
@testable import QuodCore

/// Definitions used at another index, conditions written as options of a sum, and steps worked out for a few small sizes.
final class IndexAndSizeTests: XCTestCase {
    private func definition(_ symbol: String, _ parameters: [String] = [], _ value: String) -> ContextItem {
        ContextItem(id: symbol, kind: .definition, latex: symbol, symbol: symbol, parameters: parameters, wolfram: value, grounding: .paper(page: 1))
    }

    /// Runs the steps and compares each verdict with what is allowed for it.
    @discardableResult
    private func check(_ definitions: [ContextItem] = [], given: [String] = [], _ steps: [(String, String, Set<Verdict>)], sympy: Bool,
                       file: StaticString = #filePath, line: UInt = #line) async throws -> [StepResult] {
        if !sympy { try XCTSkipIf(WolframRunner.kernels.isEmpty, "No Wolfram kernel") }
        let planned = steps.enumerated().map { PlannedStep(id: $0 + 1, left: $1.0, right: $1.1) }
        let context = definitions + given.map { ContextItem(id: $0, kind: .domain, latex: $0, wolfram: $0, grounding: .paper(page: 1)) }
        let results = try await sympy ? Checker.run(steps: planned, context: context, missing: [], with: SymPyRunner()).results
            : Checker.run(steps: planned, context: context, missing: [], with: WolframRunner()).results
        XCTAssertEqual(results.count, steps.count, file: file, line: line)
        for (step, result) in zip(steps, results) {
            XCTAssertTrue(step.2.contains(result.verdict), "\(step.0) = \(step.1): \(result.verdict) \(result.finding)", file: file, line: line)
            XCTAssertNil(result.finding.range(of: #"\$\d+\$"#, options: .regularExpression), result.finding, file: file, line: line)
        }
        return results
    }

    private let holds: Set<Verdict> = [.verified, .numeric, .byDefinition]
    private let caught: Set<Verdict> = [.wrong, .needsContext]

    // MARK: A definition at another index

    private let rest = "Subscript[a, n] + q Sum[q^(j - n - 1) Subscript[a, j], {j, n + 1, M - 1}]"
    private var tail: ContextItem { definition("Subscript[S, n]", ["n"], "Sum[q^(j - n) Subscript[a, j], {j, n, M - 1}]") }

    private func anotherIndex(sympy: Bool) async throws {
        try await check([tail], given: ["0 <= q <= 1", "Element[n, Integers] && Element[M, Integers] && 0 <= n < M"], [
            (rest, "Subscript[a, n] + q Subscript[S, n + 1]", holds),
            (rest, "Subscript[a, n] + q^2 Subscript[S, n + 1]", caught),
            ("Subscript[S, n]", "Subscript[a, n] + q Subscript[S, n + 1]", holds),
            ("Subscript[S, n]", "Subscript[a, n] + Subscript[S, n + 1]", caught),
        ], sympy: sympy)
        try await check([definition("Subscript[p, i]", ["i"], "Exp[Subscript[z, i]]/Sum[Exp[Subscript[z, i]], {i, 1, n}]")], given: ["Element[n, PositiveIntegers]"], [
            ("Sum[Subscript[p, k], {k, 1, n}]", "1", holds), ("Sum[Subscript[p, k], {k, 1, n}]", "2", caught),
        ], sympy: sympy)
    }
    func testADefinitionHoldsAtAnotherIndexWolfram() async throws { try await anotherIndex(sympy: false) }
    func testADefinitionHoldsAtAnotherIndexSymPy() async throws { try await anotherIndex(sympy: true) }

    private func recursion(sympy: Bool) async throws {
        try await check([definition("Subscript[V, t]", ["t"], "Subscript[r, t] + g Subscript[V, t + 1]")], [
            ("Subscript[V, t]", "Subscript[r, t] + g Subscript[r, t + 1] + g^2 Subscript[V, t + 2]", holds),
            ("Subscript[V, t]", "Subscript[r, t] + g Subscript[r, t + 1] + g Subscript[V, t + 2]", caught),
        ], sympy: sympy)
        try await check([definition("Subscript[f, n]", ["n", "x"], "n x^n")], given: ["x > 0"], [
            ("Subscript[f, 2][x] Subscript[f, 1][3]", "6 x^2", holds), ("Subscript[f, 2][x] Subscript[f, 1][3]", "5 x^2", caught),
        ], sympy: sympy)
    }
    func testADefinitionThatUsesItselfEndsWolfram() async throws { try await recursion(sympy: false) }
    func testADefinitionThatUsesItselfEndsSymPy() async throws { try await recursion(sympy: true) }

    /// E_0 is E_n at 0, and E_kin is another quantity.
    private func labels(sympy: Bool) async throws {
        try await check([definition("Subscript[E, n]", ["n"], "h w (n + 1/2)")], given: ["h > 0", "w > 0"], [
            ("Subscript[E, n + 1] - Subscript[E, n]", "h w", holds), ("Subscript[E, n + 1] - Subscript[E, n]", "2 h w", caught),
            ("Subscript[E, 0]", "h w/2", holds), ("Subscript[E, 0]", "h w", caught),
            ("Subscript[E, \"kin\"]", "h w/2", [.unchecked, .needsContext, .byDefinition]),
        ], sympy: sympy)
        let results = try await check([definition("Subscript[E, \"kin\"]", [], "m v^2/2")], given: ["m > 0"], [
            ("2 Subscript[E, \"kin\"]", "m v^2", holds), ("2 Subscript[E, \"kin\"]", "m v", caught),
        ], sympy: sympy)
        XCTAssertFalse(results[0].readLeft.contains("$"), results[0].readLeft)
    }
    func testALabelIsNoIndexWolfram() async throws { try await labels(sympy: false) }
    func testALabelIsNoIndexSymPy() async throws { try await labels(sympy: true) }

    // MARK: Conditions

    private func implication(sympy: Bool) async throws {
        try await check([tail], given: ["0 <= q <= 1", "Element[{n, M}, Integers] && 0 <= n < M", "Implies[n >= M, Subscript[S, n] == 0]"], [
            ("Subscript[S, n]", rest, holds),
            ("Subscript[S, n]", rest.replacingOccurrences(of: "+ q Sum", with: "+ Sum"), caught),
        ], sympy: sympy)
        try await check(given: ["Implies[x > 2, y == 1]", "0 < x < 2", "y > 0"], [
            ("(x + y)^2", "x^2 + 2 x y + y^2", holds), ("(x + y)^2", "x^2 + y^2", caught),
        ], sympy: sympy)
    }
    func testAnImplicationIsJudgedAtTestValuesWolfram() async throws { try await implication(sympy: false) }
    func testAnImplicationIsJudgedAtTestValuesSymPy() async throws { try await implication(sympy: true) }

    private func leftOut(sympy: Bool) async throws {
        let whole = "Product[f[j], {j, 0, M}]"
        let results = try await check([definition("Z", [], "Product[f[j], {j, 0, M}, Assumptions -> j != k]"),
                                       definition("Y", ["k"], "c Product[f[j], {j, 0, M}, Assumptions -> j != k]")], [
            ("Product[f[j], {j, 0, M}, Assumptions -> j != k] f[k]", whole, [.unchecked]),
            ("Product[f[j], {j, 0, M}, Assumptions -> j != k]", whole, [.unchecked]),
            ("Sum[f[j], {j, 0, M}, j != k]", "Sum[f[j], {j, 0, M}]", [.unchecked]),
            ("Z", whole, [.unchecked]), ("Y[k]", "c \(whole)", [.unchecked]),
            ("a + a", "2 a", holds), ("a + a", "3 a", caught),
        ], sympy: sympy)
        for result in results.prefix(5) {
            XCTAssertTrue(result.finding.contains("does not use it"), result.finding)
            XCTAssertNotNil(result.refusal)
        }
        try await check(given: ["a > 0"], [
            ("Integrate[Exp[-a x], {x, 0, Infinity}, Assumptions -> a > 0 && x > 0]", "1/a", holds),
            ("Integrate[Exp[-a x], {x, 0, Infinity}, Assumptions -> a > 0]", "2/a", caught),
        ], sympy: sympy)
    }
    func testAConditionInAnOptionIsNotDroppedWolfram() async throws { try await leftOut(sympy: false) }
    func testAConditionInAnOptionIsNotDroppedSymPy() async throws { try await leftOut(sympy: true) }

    private func inside(sympy: Bool) async throws {
        try await check(given: ["Element[k, Integers]", "0 <= k <= M"], [
            ("Product[If[j != k, f[j], 1], {j, 0, M}] f[k]", "Product[f[j], {j, 0, M}]", holds),
            ("Product[If[j != k, f[j], 1], {j, 0, M}]", "Product[f[j], {j, 0, M}]", caught),
        ], sympy: sympy)
    }
    func testATermLeftOutInsideAProductWolfram() async throws { try await inside(sympy: false) }
    func testATermLeftOutInsideAProductSymPy() async throws { try await inside(sympy: true) }

    // MARK: Small sizes

    private func pairs(sympy: Bool) async throws {
        let all = "{i, 1, M - 1}, {j, i + 1, M}"
        let product = "Product[Abs[Subscript[x, i] - Subscript[x, j]]^3, \(all)]"
        let results = try await check([definition("H", [], "-3 Sum[Log[Abs[Subscript[x, i] - Subscript[x, j]]], \(all)]")],
                                      given: ["Element[M, Integers] && M > 0", "Element[Subscript[x, i], Reals]"], [
            (product, "Exp[-H]", [.verified, .numeric]), (product, "Exp[H]", caught), (product, "Exp[-2 H]", caught),
        ], sympy: sympy)
        if results[0].verdict == .numeric {
            XCTAssertTrue(results[0].finding.contains("$M=2$") && results[0].finding.contains("$M=4$"), results[0].finding)
            XCTAssertTrue(results[0].finding.contains("not proved"), results[0].finding)
        }
    }
    func testAProductOverPairsWolfram() async throws { try await pairs(sympy: false) }
    func testAProductOverPairsSymPy() async throws { try await pairs(sympy: true) }

    /// The trace of a cyclic shift with n copies of a matrix is the trace of its power.
    private func shift(sympy: Bool) async throws {
        let digits = { (row: String) in "IntegerDigits[\(row), d, n]" }
        let cycle = "Table[Product[KroneckerDelta[\(digits("a"))[[j]], \(digits("b"))[[Mod[j, n] + 1]]], {j, 1, n}], {a, 0, d^n - 1}, {b, 0, d^n - 1}]"
        let given = ["Element[n, Integers] && n > 0", "Element[d, Integers] && d >= 2", "Element[A, Matrices[{d, d}, Complexes]]"]
        let copies = "Tr[C . Apply[KroneckerProduct, Table[A, {n}]]]"
        let results = try await check([definition("C", [], cycle)], given: given, [
            (copies, "Tr[MatrixPower[A, n]]", [.numeric]), (copies, "Tr[MatrixPower[A, n + 1]]", caught), (copies, "Tr[A]^n", caught),
        ], sympy: sympy)
        XCTAssertTrue(results[0].finding.contains("n=3"), results[0].finding)
        try await check([definition("C", [], "IdentityMatrix[d^n]")], given: given, [
            (copies, "Tr[A]^n", [.verified, .numeric]), (copies, "Tr[MatrixPower[A, n]]", caught),
        ], sympy: sympy)
    }
    func testCopiesOfAMatrixWolfram() async throws { try await shift(sympy: false) }
    func testCopiesOfAMatrixSymPy() async throws { try await shift(sympy: true) }

    /// The terms are drawn as the context says they are.
    private func said(sympy: Bool) async throws {
        let all = "{i, 1, M - 1}, {j, i + 1, M}"
        let (left, right) = ("Product[Sqrt[(Subscript[x, i] Subscript[x, j])^2], \(all)]", "Product[Subscript[x, i] Subscript[x, j], \(all)]")
        let size = "Element[M, Integers] && M > 0"
        try await check(given: [size, "Subscript[x, i] > 0"], [(left, right, [.verified, .numeric])], sympy: sympy)
        try await check(given: [size, "Element[Subscript[x, i], Reals]"], [(left, right, [.wrong, .needsContext, .conditional])], sympy: sympy)
    }
    func testWhatIsSaidOfTheTermsCountsWolfram() async throws { try await said(sympy: false) }
    func testWhatIsSaidOfTheTermsCountsSymPy() async throws { try await said(sympy: true) }

    /// A given relation is put in for a whole expression only where the step does not speak of its parts elsewhere, tiny sides are
    /// compared by their ratio, and a letter that a counter is compared with is one of its values.
    private func care(sympy: Bool) async throws {
        let all = "{i, 1, M - 1}, {j, i + 1, M}", size = "Element[M, Integers] && M > 0"
        let product = "Product[Abs[Subscript[x, i] - Subscript[x, j]], \(all)]", logs = "Sum[Log[Abs[Subscript[x, i] - Subscript[x, j]]], \(all)]"
        try await check(given: [size, "Abs[\\[Psi]]^2 == \(product)^2"], [
            ("Abs[\\[Psi]]^2", "Exp[2 \(logs)]", [.numeric, .verified]), ("Abs[\\[Psi]]^2", "Exp[3 \(logs)]", caught),
            ("Abs[\\[Psi]]^4", "Exp[4 \(logs)]", [.numeric, .verified, .unchecked]),
        ], sympy: sympy)
        try await check(given: [size], [("Exp[-60] \(product)", "2 Exp[-60 + \(logs)]", [.wrong, .needsContext, .unchecked])], sympy: sympy)
        let marked = "\(product) Product[1 + KroneckerDelta[j, k] Subscript[y, j], {j, 1, M}]"
        try await check(given: [size, "1 <= k <= M"], [
            (marked, "Exp[\(logs)] (1 + Subscript[y, k])", [.numeric, .verified]), (marked, "Exp[\(logs)] Subscript[y, k]", caught),
        ], sympy: sympy)
    }
    func testSmallSizesAreTriedWithCareWolfram() async throws { try await care(sympy: false) }
    func testSmallSizesAreTriedWithCareSymPy() async throws { try await care(sympy: true) }

    // MARK: Names

    func testMathsInsideTextLosesItsDollarSigns() {
        XCTAssertEqual(Checker.tidy(#"p_{\text{Y$|$X}}(y,x)"#), #"p_{{\text{Y}|\text{X}}}(y,x)"#)
        XCTAssertEqual(Checker.tidy(##"s(x,\text{$\#$1})"##), ##"s(x,{\#1})"##)
        XCTAssertEqual(Checker.tidy(#"\text{X,Y}+\text{if }x"#), #"\text{X,Y}+\text{if }x"#)
        for tex in [#"\text{a$\alpha $b}"#, #"\text{Y$|$X$|$Z}"#, #"\text{6.6$\grave{ }$*${}^{\wedge}$-34}"#, #"\text{$\rho $hat}"#] {
            XCTAssertFalse(Checker.tidy(tex).contains("$"), Checker.tidy(tex))
        }
    }
}
