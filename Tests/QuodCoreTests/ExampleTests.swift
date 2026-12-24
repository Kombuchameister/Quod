import XCTest
@testable import QuodCore

/// Steps that no general rule proves and that are tested in concrete examples, series with a remainder, averages over samples and over
/// all unitaries, and named distributions. Every kind has a true and a false version, and no false one may pass.
final class ExampleTests: XCTestCase {
    private typealias Row = (given: [String], definitions: [String], left: String, right: String, wrong: String)
    private let caught: Set<Verdict> = [.wrong, .needsContext]
    private let vectors = ["Element[A | B, Matrices[{n, n}, Reals]]", "Element[x | y | b, Vectors[n, Reals]]"]

    /// Each row in its true and its false version, all rows at the same time but for the two kernels there may be.
    private func check(_ rows: [Row], sympy: Bool, passing: Set<Verdict> = [.verified, .numeric], file: StaticString = #filePath, line: UInt = #line) async throws {
        for row in rows {
            let claim = row.left == "claim"
            try await StepTable(given: row.given, definitions: row.definitions, steps: [
                (claim ? row.right : row.left, claim ? "" : row.right, passing), (claim ? row.wrong : row.left, claim ? "" : row.wrong, caught),
            ]).check(sympy: sympy, file: file, line: line)
        }
    }

    // Matrices and vectors

    private var matrixRows: [Row] {
        let positive = ["Element[A, Matrices[{n, n}, Reals]] && PositiveDefiniteMatrixQ[A]", "Element[x, Vectors[n, Reals]]"]
        let unitary = ["Element[U, Matrices[{n, n}, Complexes]] && UnitaryMatrixQ[U]", "Element[x, Vectors[n, Complexes]]"]
        return [
            (["Element[A, Matrices[{m, n}, Reals]]", "Element[x, Vectors[n, Reals]]", "Element[b, Vectors[m, Reals]]"], [],
             "Grad[(A . x - b) . (A . x - b), x]", "2 Transpose[A] . (A . x - b)", "Transpose[A] . (A . x - b)"),
            (positive, [], "Grad[x . A . x, x]", "2 A . x", "A . x"),
            (Array(positive.prefix(1)), [], "D[Log[Det[A]], A]", "Transpose[Inverse[A]]", "A"),
            (positive, [], "Grad[x . Inverse[A] . x, x]", "2 Inverse[A] . x", "Inverse[A] . x"),
            (positive, [], "claim", "x . A . x >= 0", "x . A . x <= 0"),
            (["Element[A, Matrices[{n, n}, Complexes]]", "Element[v, Vectors[n, Complexes]]", "A . v == l v"], [], "A . A . v", "l^2 v", "l v"),
            (vectors, [], "Det[IdentityMatrix[n] + KroneckerProduct[x, y]]", "1 + x . y", "1 - x . y"),
            (vectors, [], "Norm[x + y]^2", "Norm[x]^2 + 2 x . y + Norm[y]^2", "Norm[x]^2 + Norm[y]^2"),
            (unitary, [], "Norm[U . x]^2", "Norm[x]^2", "2 Norm[x]^2"),
            ([], [], "PauliMatrix[2] . PauliMatrix[3]", "I PauliMatrix[1]", "-I PauliMatrix[1]"),
            (["Element[t, Reals]"], [], "MatrixExp[-I t PauliMatrix[3]]", "Cos[t] IdentityMatrix[2] - I Sin[t] PauliMatrix[3]", "Cos[t] IdentityMatrix[2] + I Sin[t] PauliMatrix[3]"),
        ]
    }
    func testMatricesWithSymPy() async throws { try await check(matrixRows, sympy: true) }
    func testMatricesWithWolfram() async throws { try await check(matrixRows, sympy: false) }

    /// Which of the two is right depends on a convention, so neither may be called wrong.
    private func checkLayout(sympy: Bool) async throws {
        let results = try await StepTable(given: vectors, steps: [
            ("D[Tr[Transpose[A] . B], A]", "B", [.numeric, .verified]), ("D[Tr[Transpose[A] . B], A]", "Transpose[B]", [.unchecked]),
        ]).check(sympy: sympy)
        XCTAssertTrue(results[1].finding.contains("laid out"), results[1].finding)
    }
    func testLayoutWithSymPy() async throws { try await checkLayout(sympy: true) }
    func testLayoutWithWolfram() async throws { try await checkLayout(sympy: false) }

    // Greatest values, endless sums, series and differential equations

    private var analysisRows: [Row] {[
        (["a > 0"], [], "ArgMax[3 - a (x - b)^2, x]", "b", "-b"), (["a > 0"], [], "MaxValue[c - a (x + b)^2, x]", "c", "c - b"),
        (["Abs[g] < 1"], [], "Sum[g^k r[t + k], {k, 0, Infinity}]", "r[t] + g Sum[g^k r[t + k + 1], {k, 0, Infinity}]", "r[t] + Sum[g^k r[t + k + 1], {k, 0, Infinity}]"),
        ([], [], "Cos[x]", "1 - x^2/2 + O[x]^4", "1 + x^2/2 + O[x]^4"), ([], [], "Log[1 + x]", "x - x^2/2 + O[x^3]", "x + O[x^3]"),
        ([], [], "Log[x]", "(x - 1) + O[x - 1]^2", "2 (x - 1) + O[x - 1]^2"),
        (["y[t] == A Exp[-k t]"], [], "D[y[t], t]", "-k y[t]", "k y[t]"),
        ([], [], "Integrate[1/(x - 1), {x, 0, 4}, PrincipalValue -> True]", "Log[3]", "Log[4]"),
    ]}
    func testAnalysisWithSymPy() async throws { try await check(analysisRows, sympy: true) }
    func testAnalysisWithWolfram() async throws { try await check(analysisRows, sympy: false) }

    /// A term below the remainder is named in the finding.
    func testOrderIsNamed() async throws {
        for sympy in [true, false] {
            let results = try await StepTable(steps: [("Exp[x]", "1 + x + O[x]^3", [.wrong])]).check(sympy: sympy)
            XCTAssertTrue(results[0].finding.contains("x^{2}") || results[0].finding.contains("x^2"), results[0].finding)
        }
    }

    // Averages

    private var averageRows: [Row] {[
        (["RandomQuantity[X, Y]"], [], "Expectation[Expectation[Conditioned[X, Y]]]", "Expectation[X]", "2 Expectation[X]"),
        (["RandomQuantity[X, Y]"], [], "Variance[X]", "Expectation[Variance[Conditioned[X, Y]]] + Variance[Expectation[Conditioned[X, Y]]]", "Expectation[Variance[Conditioned[X, Y]]]"),
        (["RandomQuantity[X]", "X > 0"], [], "claim", "Expectation[X^2] >= Expectation[X]^2", "Expectation[X^2] <= Expectation[X]^2"),
        (["k > 0", "X \\[Distributed] ExponentialDistribution[k]"], [], "Expectation[X^2]", "2/k^2", "1/k^2"),
        (["s > 0"], [], "Expectation[(X - m)^2, X \\[Distributed] NormalDistribution[m, s]]", "s^2", "s"),
    ]}
    func testAveragesWithSymPy() async throws { try await check(averageRows, sympy: true) }
    func testAveragesWithWolfram() async throws { try await check(averageRows, sympy: false) }

    /// Without the word that the members of a sample are independent and alike, the variance of their mean only holds if they are.
    private func checkSample(sympy: Bool) async throws {
        let row: Row = (["RandomQuantity[x]", "Element[n, Integers] && n > 0"], [], "Variance[Sum[x[i], {i, 1, n}]/n]", "Variance[x[1]]/n", "Variance[x[1]]")
        try await check([row], sympy: sympy, passing: [.conditional])
    }
    func testSampleWithSymPy() async throws { try await checkSample(sympy: true) }
    func testSampleWithWolfram() async throws { try await checkSample(sympy: false) }

    /// The average over all unitaries, worked out exactly.
    func testAverageOverUnitaries() async throws {
        let given = ["RandomQuantity[U]", "Element[U | V, Matrices[{d, d}, Complexes]] && UnitaryMatrixQ[U] && UnitaryMatrixQ[V]", "Element[A, Matrices[{d, d}, Complexes]]",
                     "Expectation[f[U]] == Expectation[f[V . U]]", "Expectation[f[U]] == Expectation[f[U . V]]"]
        try await check([(given, [], "Expectation[U . A . ConjugateTranspose[U]]", "Tr[A]/d IdentityMatrix[d]", "Tr[A] IdentityMatrix[d]")], sympy: false)
    }

    // What must not happen

    /// A name of which nothing is said may be positive, and entries real. A difference that only shows otherwise is not an error of the paper.
    private func checkUnsaid(sympy: Bool) async throws {
        let open: Set<Verdict> = [.unchecked, .conditional, .needsContext]
        try await StepTable(steps: [("MaxValue[Sqrt[c^2] - (x - b)^2, x]", "c", open), ("MaxValue[Sqrt[c^2] - (x - b)^2, x]", "2 c", caught)]).check(sympy: sympy)
        try await StepTable(given: ["Element[x, Vectors[n]]"], steps: [
            ("Limit[(1 + 2^(-k)) Norm[x]^2, k -> Infinity]", "x . x", open.union([.numeric])), ("Limit[(1 + 2^(-k)) Norm[x]^2, k -> Infinity]", "3 x . x", caught)]).check(sympy: sympy)
    }
    func testUnsaidSignsWithSymPy() async throws { try await checkUnsaid(sympy: true) }
    func testUnsaidSignsWithWolfram() async throws { try await checkUnsaid(sympy: false) }

    /// Both signs are tried, so what holds for positive numbers only does not pass by chance.
    private func checkSigns(sympy: Bool) async throws {
        try await StepTable(given: ["Element[g, Reals]", "Abs[g] < 1"], steps: [
            ("Sum[Sqrt[g^2]^k r[k], {k, 0, Infinity}]", "Sum[g^k r[k], {k, 0, Infinity}]", StepTable.notPassed), ("MaxValue[g - (x - b)^2, x]", "Sqrt[g^2]", StepTable.notPassed),
            ("MaxValue[g - (x - b)^2, x]", "g", [.verified, .numeric])]).check(sympy: sympy)
    }
    func testBothSignsWithSymPy() async throws { try await checkSigns(sympy: true) }
    func testBothSignsWithWolfram() async throws { try await checkSigns(sympy: false) }

    /// Examples that are all of one sort would show only half: terms that always end in zeros, and places that are never the same.
    private func checkCoincidences(sympy: Bool) async throws {
        try await StepTable(given: ["Element[i | j, Integers]", "Element[x, Vectors[n, Reals]]"], steps: [
            ("Sum[a[k] - a[k + 1], {k, 1, Infinity}]", "a[1]", StepTable.notPassed), ("Sum[a[k] - a[k + 2], {k, 1, Infinity}]", "a[1] + a[2]", StepTable.notPassed),
            ("Sum[a[k], {k, 0, Infinity}]", "a[0] + Sum[a[k + 1], {k, 0, Infinity}]", [.verified, .numeric]), ("Sum[a[k], {k, 0, Infinity}]", "Sum[a[k + 1], {k, 0, Infinity}]", caught),
            ("KroneckerDelta[i, j] Norm[x]^2", "0", caught), ("KroneckerDelta[i, j] Norm[x]^2", "KroneckerDelta[j, i] x . x", [.verified, .numeric]),
            ("D[a[i]^2, a[j]]", "0", StepTable.notPassed), ("D[a[i] a[j], a[k]]", "0", StepTable.notPassed)]).check(sympy: sympy)
    }
    func testCoincidencesWithSymPy() async throws { try await checkCoincidences(sympy: true) }
    func testCoincidencesWithWolfram() async throws { try await checkCoincidences(sympy: false) }

    // Cases that random numbers do not meet, and what the context leaves unsaid

    /// A case that applies only where an equation holds is tried there. A step that fails there holds elsewhere, and does not pass.
    private func checkCases(sympy: Bool) async throws {
        let open: Set<Verdict> = [.conditional, .wrong, .needsContext]
        let passing: Set<Verdict> = [.verified, .numeric, .byDefinition]
        let results = try await StepTable(given: ["Element[x, Vectors[n]]"], definitions: ["g :> If[c == 3, 2, 1]"], steps: [
            ("If[c == 3, 2, 1] y", "If[c != 3, 1, 2] y", passing), ("If[c == 3, 2, 1] y", "y", [.conditional]),
            ("Piecewise[{{2, c == 3}}, 1] y", "If[c == 3, 2 y, y]", passing), ("Piecewise[{{2, c == 3}}, 1] y", "y", [.conditional]),
            ("If[c == 3, 2, 1] Integrate[z^2, {z, 0, 1}]", "If[c == 3, 2/3, 1/3]", passing), ("If[c == 3, 2, 1] Integrate[z^2, {z, 0, 1}]", "1/3", [.conditional]),
            ("If[c == 3, 2, 1] x", "If[c != 3, 1, 2] x", passing), ("If[c == 3, 2, 1] x", "x", [.conditional]),
            ("KroneckerDelta[i, j] x", "KroneckerDelta[j, i] x", passing), ("KroneckerDelta[i, j] x", "0 x", open),
            ("If[a + b == 1, 2, 1] y", "If[b == 1 - a, 2, 1] y", passing), ("If[a + b == 1, 2, 1] y", "y", [.conditional]),
            ("If[c == 3, If[d == 2, 1, 1], 1] x", "x", passing), ("If[c == 3, If[d == 2, 2, 1], 1] x", "x", [.conditional]),
            ("g y", "If[c == 3, 2, 1] y", passing), ("g y", "y", [.conditional]),
        ]).check(sympy: sympy)
        XCTAssertTrue(results[1].finding.contains("\\neq 3"), results[1].finding)
        // The context rules the case out, so it does not count.
        try await StepTable(given: ["c > 5"], steps: [("If[c == 3, 2, 1] y", "y", passing), ("If[c == 3, 2, 1] y", "2 y", open)]).check(sympy: sympy)
    }
    func testCasesWithSymPy() async throws { try await checkCases(sympy: true) }
    func testCasesWithWolfram() async throws { try await checkCases(sympy: false) }

    /// A paper may mean positive numbers and real vectors without saying so. Then the step is not wrong, but what is stated counts.
    private func checkUnsaidInMatrices(sympy: Bool) async throws {
        let open: Set<Verdict> = [.conditional, .unchecked]
        try await StepTable(given: ["Element[A, Matrices[{n, n}]]", "Element[x, Vectors[n]]"], steps: [
            ("Sqrt[c^2] (A . x)", "c (A . x)", [.conditional]), ("Sqrt[c^2] (A . x)", "2 c (A . x)", [.wrong]),
            ("Conjugate[c] x", "c x", [.conditional]), ("Conjugate[c] x", "-2 c x", [.wrong]),
            ("Norm[x]^2", "x . x", open), ("Norm[x]^2", "2 x . x", [.wrong]),
            ("ConjugateTranspose[A] . A", "Transpose[A] . A", open), ("ConjugateTranspose[A] . A", "A . A", [.wrong]),
        ]).check(sympy: sympy)
        try await StepTable(given: ["Element[A, Matrices[{n, n}, Complexes]]", "Element[x, Vectors[n, Complexes]]", "Element[c, Reals]"], steps: [
            ("Sqrt[c^2] (A . x)", "Abs[c] (A . x)", [.verified, .numeric]), ("Sqrt[c^2] (A . x)", "c (A . x)", [.wrong]),
            ("Norm[x]^2", "ConjugateTranspose[x] . x", [.verified, .numeric]), ("Norm[x]^2", "x . x", [.wrong]),
        ]).check(sympy: sympy)
    }
    func testUnsaidInMatricesWithSymPy() async throws { try await checkUnsaidInMatrices(sympy: true) }
    func testUnsaidInMatricesWithWolfram() async throws { try await checkUnsaidInMatrices(sympy: false) }

    /// Random numbers meet a false inequality now and then, so a claim has to hold in many more examples than an equation.
    private func checkInequalities(sympy: Bool) async throws {
        let results = try await StepTable(given: vectors, steps: [
            ("x . A . Transpose[A] . x >= 0", "", [.numeric, .verified]), ("x . A . x >= 0", "", caught), ("Abs[x . y] <= Norm[x] Norm[y]", "", [.numeric, .verified]), ("x . y <= Norm[x]", "", caught),
        ]).check(sympy: sympy)
        for result in results where result.verdict == .numeric {
            let count = result.finding.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }.first ?? 0
            XCTAssertGreaterThanOrEqual(count, 20, result.finding)
        }
    }
    func testInequalitiesWithSymPy() async throws { try await checkInequalities(sympy: true) }
    func testInequalitiesWithWolfram() async throws { try await checkInequalities(sympy: false) }

    /// Two negative terms break this step, and they have to come up in every run.
    private func checkSignsOfTerms(sympy: Bool) async throws {
        let given = ["Element[n, Integers] && n > 0"]
        for _ in 1...3 {
            try await StepTable(given: given, steps: [("Log[Product[p[i], {i, 1, n}]]", "Sum[Log[p[i]], {i, 1, n}]", [.conditional, .unchecked, .needsContext, .wrong])]).check(sympy: sympy)
        }
        try await StepTable(given: given + ["p[i] > 0"], steps: [("Log[Product[p[i], {i, 1, n}]]", "Sum[Log[p[i]], {i, 1, n}]", [.verified, .numeric])]).check(sympy: sympy)
    }
    func testSignsOfTermsWithSymPy() async throws { try await checkSignsOfTerms(sympy: true) }
    func testSignsOfTermsWithWolfram() async throws { try await checkSignsOfTerms(sympy: false) }

    /// Two places share the greatest value, and there is none at all where a may be negative.
    func testNoSinglePeak() async throws {
        for sympy in [true, false] {
            try await StepTable(given: ["a > 0"], steps: [("ArgMax[-(x^2 - a^2)^2, x]", "a", StepTable.open), ("ArgMax[-(x^2 - a^2)^2, x]", "2 a", StepTable.notPassed)]).check(sympy: sympy)
            try await StepTable(steps: [("MaxValue[a (x - b)^2, x]", "0", StepTable.open.union([.conditional]))]).check(sympy: sympy)
        }
    }

    /// A step that is off by a constant factor is wrong even with unnamed functions in it. A sign is not: papers write a = -a for zero.
    private func checkFactor(sympy: Bool) async throws {
        try await StepTable(given: ["Element[n, Integers]", "n > 0"], steps: [
            ("Sum[c a[i], {i, 1, n}]", "c Sum[a[i], {i, 1, n}]", [.verified]), ("Sum[c a[i], {i, 1, n}]", "(3/2) c Sum[a[i], {i, 1, n}]", caught)]).check(sympy: sympy)
        try await StepTable(given: ["Element[A, Matrices[{n, n}, Reals]]", "Transpose[A] == -A", "Element[x, Vectors[n, Reals]]"], steps: [
            ("x . A . x", "-x . A . x", [.verified, .numeric, .unchecked, .conditional]), ("x . A . x", "x . x", caught)]).check(sympy: sympy)
    }
    func testConstantFactorWithSymPy() async throws { try await checkFactor(sympy: true) }
    func testConstantFactorWithWolfram() async throws { try await checkFactor(sympy: false) }

    /// What is left open for want of a method says so.
    func testNotSupportedIsSaid() async throws {
        let results = try await StepTable(given: ["RandomQuantity[X]"], steps: [("Expectation[Conditioned[X, X > 0]]", "Expectation[X]", StepTable.notPassed)]).check(sympy: true)
        XCTAssertTrue(results[0].verdict != .unchecked || results[0].finding.contains("does not support"), results[0].finding)
    }
}
