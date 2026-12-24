import XCTest
@testable import QuodCore

/// Sums, products and integrals of terms and functions known only by name: proved by general rules, and never from examples.
final class UnnamedTermTests: XCTestCase {
    private typealias Steps = [(left: String, right: String, allowed: Set<Verdict>)]
    private let whole = ["Element[n | m, Integers]", "n > 0", "m > 0"]
    /// A false step whose sums can be written out is caught.
    private let caught: Set<Verdict> = [.wrong, .needsContext]

    private func checkSums(sympy: Bool) async throws {
        try await StepTable(given: whole, steps: [
            ("Sum[c a[i], {i, 1, n}]", "c Sum[a[i], {i, 1, n}]", [.verified]), ("Sum[c a[i], {i, 1, n}]", "c^2 Sum[a[i], {i, 1, n}]", caught),
            ("Sum[a[i] + b[i], {i, 1, n}]", "Sum[a[i], {i, 1, n}] + Sum[b[i], {i, 1, n}]", [.verified]),
            ("Sum[a[i] b[i], {i, 1, n}]", "Sum[a[i], {i, 1, n}] Sum[b[i], {i, 1, n}]", caught),
            ("Sum[a[i, j], {i, 1, n}, {j, 1, m}]", "Sum[a[i, j], {j, 1, m}, {i, 1, n}]", [.verified]),
            ("Sum[a[i, j], {i, 1, n}, {j, 1, m}]", "Sum[a[j, i], {i, 1, n}, {j, 1, m}]", caught),
            ("Sum[x[i] x[j], {i, 1, n}, {j, 1, n}]", "Sum[x[i], {i, 1, n}]^2", [.verified]), ("Sum[x[i]^2, {i, 1, n}]", "Sum[x[i], {i, 1, n}]^2", caught),
            ("Sum[a[i] + 1, {i, 1, n}]", "n + Sum[a[k], {k, 1, n}]", [.verified]), ("Sum[a[i] + 1, {i, 1, n}]", "1 + Sum[a[k], {k, 1, n}]", caught),
            ("Sum[a[i], {i, 1, n}]", "Sum[a[i + 1], {i, 0, n - 1}]", [.verified]), ("Sum[a[i], {i, 1, n}]", "Sum[a[i], {i, 0, n - 1}]", caught),
            ("Sum[a[i], {i, 1, n + 1}]", "a[n + 1] + Sum[a[i], {i, 1, n}]", [.verified]), ("Sum[a[i], {i, 1, n + 1}]", "a[n] + Sum[a[i], {i, 1, n}]", caught),
        ]).check(sympy: sympy)
    }

    private func checkMeans(sympy: Bool) async throws {
        for x in ["x[i]", "Subscript[x, i]"] {
            try await StepTable(given: ["Element[n, Integers]", "n > 0"], definitions: ["mean :> Sum[\(x), {i, 1, n}]/n"], steps: [
                ("Sum[\(x) - mean, {i, 1, n}]", "0", [.verified]), ("Sum[\(x) - mean, {i, 1, n}]", "mean", caught),
                ("Sum[(\(x) - mean)^2, {i, 1, n}]/n", "Sum[\(x)^2, {i, 1, n}]/n - mean^2", [.verified]),
                ("Sum[(\(x) - mean)^2, {i, 1, n}]/n", "Sum[\(x)^2, {i, 1, n}]/n + mean^2", caught),
            ]).check(sympy: sympy)
        }
    }

    private func checkLogarithms(sympy: Bool) async throws {
        let log = "Log[Product[p[i], {i, 1, n}]]", sum = "Sum[Log[p[i]], {i, 1, n}]"
        for positive in ["ForAll[i, p[i] > 0]", "p[i] > 0"] {
            try await StepTable(given: ["Element[n, Integers]", "n > 0", positive], steps: [
                (log, sum, [.verified]), (log, "Product[Log[p[i]], {i, 1, n}]", caught),
                ("Sqrt[Product[p[i]^2, {i, 1, n}]]", "Product[p[i], {i, 1, n}]", [.verified]),
            ]).check(sympy: sympy)
        }
        // Terms of which no sign is stated: two negative ones make the product positive.
        try await StepTable(given: ["Element[n, Integers]", "n > 0"], steps: [
            (log, sum, [.unchecked, .needsContext, .conditional]), ("Sqrt[Product[p[i]^2, {i, 1, n}]]", "Product[p[i], {i, 1, n}]", [.unchecked, .needsContext, .conditional]),
            ("Product[c p[i], {i, 1, n}]", "c^n Product[p[i], {i, 1, n}]", [.verified]), ("Product[c p[i], {i, 1, n}]", "c Product[p[i], {i, 1, n}]", caught),
        ]).check(sympy: sympy)
    }

    private func checkIntegrals(sympy: Bool) async throws {
        let f = "Integrate[f[x], {x, a, b}]", g = "Integrate[g[x], {x, a, b}]"
        try await StepTable(given: ["Element[a | b | c, Reals]", "k > 0"], steps: [
            ("Integrate[c f[x], {x, a, b}]", "c \(f)", [.verified]), ("Integrate[c f[x], {x, a, b}]", "2 c \(f)", StepTable.notPassed),
            ("Integrate[f[x] + g[x], {x, a, b}]", "\(f) + \(g)", [.verified]), ("Integrate[f[x] + g[x], {x, a, b}]", "\(f) - \(g)", StepTable.notPassed),
            ("Integrate[f[x] g[x], {x, a, b}]", "\(f) \(g)", StepTable.notPassed),
            (f, "-Integrate[f[t], {t, b, a}]", [.verified]), (f, "Integrate[f[x], {x, a, c}] + Integrate[f[x], {x, c, b}]", [.verified]),
            ("Integrate[f[k x], {x, a, b}]", "Integrate[f[u], {u, k a, k b}]/k", [.verified]),
            ("Integrate[f[k x], {x, a, b}]", "Integrate[f[u], {u, k a, k b}]", StepTable.notPassed),
            ("Integrate[2 x f[x^2], {x, 0, b}]", "Integrate[f[u], {u, 0, b^2}]", [.verified]),
            ("Integrate[f[k x], {x, -Infinity, Infinity}]", "Integrate[f[u], {u, -Infinity, Infinity}]/k", [.verified]),
            ("Integrate[f[x + a], {x, 0, Infinity}]", "Integrate[f[x], {x, 0, Infinity}]", StepTable.notPassed),
        ]).check(sympy: sympy)
    }

    private func checkParts(sympy: Bool) async throws {
        let left = "Integrate[f'[x] g[x], {x, a, b}]", moved = "Integrate[f[x] g'[x], {x, a, b}]"
        try await StepTable(given: ["f[a] == 0", "f[b] == 0"], steps: [
            (left, "-\(moved)", [.verified]), (left, moved, StepTable.notPassed),
        ]).check(sympy: sympy)
        try await StepTable(steps: [
            (left, "f[b] g[b] - f[a] g[a] - \(moved)", [.verified]), (left, "-\(moved)", StepTable.notPassed),
        ]).check(sympy: sympy)
        // Over all x the ends have to be known.
        let far = (left: "Integrate[f'[x] g[x], {x, -Infinity, Infinity}]", right: "Integrate[f[x] g'[x], {x, -Infinity, Infinity}]")
        try await StepTable(given: ["Limit[f[x] g[x], x -> Infinity] == 0", "Limit[f[x] g[x], x -> -Infinity] == 0"], steps: [
            (far.left, "-\(far.right)", StepTable.open.union([.verified])), (far.left, far.right, StepTable.notPassed),
        ]).check(sympy: sympy)
        try await StepTable(steps: [(far.left, "-\(far.right)", StepTable.open)]).check(sympy: sympy)
    }

    /// Rules that hold for finite ranges and continuous functions, used where they don't.
    private func checkTraps(sympy: Bool) async throws {
        try await StepTable(given: ["Element[n, Integers]", "n > 0"], steps: [
            ("Integrate[f[x + 1] - f[x], {x, -Infinity, Infinity}]", "0", StepTable.notPassed),
            ("Integrate[(f[x] - f[2 x])/x, {x, 0, 1}]", "-Integrate[f[u]/u, {u, 1, 2}]", StepTable.notPassed),
            ("Sum[a[i] - a[i + 1], {i, 1, Infinity}]", "a[1]", StepTable.notPassed),
            ("Sum[a[i], {i, 1, n - 5}]", "Sum[a[i], {i, 1, n}] - a[n] - a[n - 1] - a[n - 2] - a[n - 3] - a[n - 4]", StepTable.notPassed),
            ("Integrate[f'[x] ArcTan[1/x] - f[x]/(1 + x^2), {x, -1, 1}]", "f[1] Pi/4 + f[-1] Pi/4", StepTable.notPassed),
        ]).check(sympy: sympy)
        // Values that the context may rule out show nothing.
        try await StepTable(given: ["Sum[a[i], {i, 1, n}] == 1"], steps: [
            ("Sum[a[i], {i, 1, n}]", "2 a[1]", StepTable.open), ("Sum[a[i], {i, 1, n}]", "1", StepTable.passes),
        ]).check(sympy: sympy)
        try await StepTable(given: ["a[i] == c"], steps: [("Sum[a[i], {i, 1, n}]", "n c", StepTable.open.union(StepTable.passes))]).check(sympy: sympy)
    }

    /// Written out for a few whole numbers: evidence, and the finding says what was tried.
    private func checkEvidence(sympy: Bool) async throws {
        let results = try await StepTable(given: ["Element[n, Integers]", "n > 0"], steps: [
            ("Sum[a[i, j], {i, 1, n}, {j, 1, i}]", "Sum[a[i, j], {j, 1, n}, {i, j, n}]", [.numeric]),
            ("Sum[a[i, j], {i, 1, n}, {j, 1, i}]", "Sum[a[i, j], {j, 1, n}, {i, 1, n}]", caught),
        ]).check(sympy: sympy)
        XCTAssertTrue(results[0].finding.contains("written out for $n=2$, $n=3$"), results[0].finding)
        XCTAssertTrue(results[0].finding.contains("not proved"), results[0].finding)
        XCTAssertTrue(results[1].finding.contains("every choice of $a$"), results[1].finding)
    }

    /// A free index is a whole number in the range of the sum, and i may be j until it is said not to be.
    private func checkIndices(sympy: Bool) async throws {
        let picked = "Sum[KroneckerDelta[i, j] a[i], {i, 1, n}]", row = "Sum[A[i, k] b[k], {k, 1, n}]"
        try await StepTable(given: ["Element[n, Integers]", "n > 0"], steps: [
            (picked, "a[j]", StepTable.open.union([.verified, .numeric, .conditional])), (picked, "2 a[j]", StepTable.notPassed),
            ("\(row) + Sum[A[i, k] c[k], {k, 1, n}]", "Sum[A[i, k] (b[k] + c[k]), {k, 1, n}]", [.verified]), (row, "Sum[A[k, i] b[k], {k, 1, n}]", caught),
            ("D[Sum[x[i], {i, 1, n}], x[j]]", "1", StepTable.passes.union(StepTable.open)), ("D[Sum[x[i], {i, 1, n}], x[j]]", "0", StepTable.notPassed),
            ("D[Sum[x[i]^2, {i, 1, n}], x[j]]", "0", StepTable.notPassed), ("Sum[D[x[i]^2, x[j]], {i, 1, n}]", "0", StepTable.notPassed),
            ("D[x[i]^2, x[j]]", "0", StepTable.notPassed),
            ("D[Log[Sum[Exp[z[i]], {i, 1, n}]], z[j]]", "-Exp[z[j]]/Sum[Exp[z[i]], {i, 1, n}]", StepTable.notPassed),
        ]).check(sympy: sympy)
        try await StepTable(given: ["i != j"], steps: [
            ("D[x[i]^2 + x[j]^2, x[j]]", "2 x[j]", [.verified]), ("D[x[i]^2 + x[j]^2, x[j]]", "2 x[i]", StepTable.notPassed),
        ]).check(sympy: sympy)
        try await StepTable(steps: [
            ("D[x[1]^2 + x[2]^2, x[1]]", "2 x[1]", [.verified]), ("D[m q'[t]^2/2 - V[q[t]], q'[t]]", "m q'[t]", [.verified]),
        ]).check(sympy: sympy)
    }

    /// Asked of a sum's variable while it is still a name, EvenQ says no.
    private func checkQuestionsAskedOfTheVariable(sympy: Bool) async throws {
        try await StepTable(given: ["Element[n, Integers]", "n > 0"], steps: [
            ("Sum[If[EvenQ[i], a[i], 0], {i, 1, n}]", "0", StepTable.notPassed), ("Sum[Boole[EvenQ[i]] a[i], {i, 1, n}]", "0", StepTable.notPassed),
            ("Sum[If[EvenQ[i], i, 0], {i, 1, 10}]", "30", StepTable.open.union([.verified])), ("Sum[If[EvenQ[i], i, 0], {i, 1, 10}]", "0", StepTable.notPassed),
        ]).check(sympy: sympy)
    }

    func testIndicesOnWolfram() async throws { try await checkIndices(sympy: false) }
    func testIndicesOnSymPy() async throws { try await checkIndices(sympy: true) }
    func testQuestionsAskedOfTheVariableOnWolfram() async throws { try await checkQuestionsAskedOfTheVariable(sympy: false) }
    func testQuestionsAskedOfTheVariableOnSymPy() async throws { try await checkQuestionsAskedOfTheVariable(sympy: true) }
    func testSumsOnWolfram() async throws { try await checkSums(sympy: false) }
    func testSumsOnSymPy() async throws { try await checkSums(sympy: true) }
    func testMeansOnWolfram() async throws { try await checkMeans(sympy: false) }
    func testMeansOnSymPy() async throws { try await checkMeans(sympy: true) }
    func testLogarithmsOnWolfram() async throws { try await checkLogarithms(sympy: false) }
    func testLogarithmsOnSymPy() async throws { try await checkLogarithms(sympy: true) }
    func testIntegralsOnWolfram() async throws { try await checkIntegrals(sympy: false) }
    func testIntegralsOnSymPy() async throws { try await checkIntegrals(sympy: true) }
    func testPartsOnWolfram() async throws { try await checkParts(sympy: false) }
    func testPartsOnSymPy() async throws { try await checkParts(sympy: true) }
    func testTrapsOnWolfram() async throws { try await checkTraps(sympy: false) }
    func testTrapsOnSymPy() async throws { try await checkTraps(sympy: true) }
    func testEvidenceOnWolfram() async throws { try await checkEvidence(sympy: false) }
    func testEvidenceOnSymPy() async throws { try await checkEvidence(sympy: true) }
}
