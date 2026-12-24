import XCTest
@testable import QuodCore

/// Equations from real papers that SymPy got wrong or left open, found with `Scripts/papers.py replay --sympy`. Each true step stands
/// beside a false version of it.
final class SymPyPaperTests: XCTestCase {
    private func check(_ steps: [(String, String?)], given: [String], definitions: [(String, String)] = [], inferred: [String] = []) async throws -> [StepResult] {
        let context = definitions.map { ContextItem(id: $0.0, kind: .definition, latex: $0.0, symbol: $0.0, wolfram: $0.1, grounding: .paper(page: 1)) }
            + given.map { ContextItem(id: $0, kind: .domain, latex: $0, wolfram: $0, grounding: .paper(page: 1)) }
            + inferred.map { ContextItem(id: $0, kind: .domain, latex: $0, wolfram: $0, grounding: .notFound) }
        let planned = steps.enumerated().map { PlannedStep(id: $0 + 1, left: $1.1 == nil ? "" : $1.0, right: $1.1 ?? "", claim: $1.1 == nil ? $1.0 : nil) }
        return try await Checker.run(steps: planned, context: context, missing: [], with: SymPyRunner()).results
    }

    /// Steps with a nil right side are statements.
    @discardableResult
    private func expect(_ cases: [(String, String?, Verdict)], given: [String], definitions: [(String, String)] = [], line: UInt = #line) async throws -> [StepResult] {
        let results = try await check(cases.map { ($0.0, $0.1) }, given: given, definitions: definitions)
        for (item, result) in zip(cases, results) {
            XCTAssertEqual(result.verdict, item.2, "\(item.0) == \(item.1 ?? "") gave: \(result.finding)", line: line)
        }
        return results
    }

    // MARK: Fermions with a quadratic relation written in the other order (the Ising chain)

    func testAnticommutatorsOfNewFermions() async throws {
        let (u, v, c, minus) = ("Subscript[u, k]", "Subscript[v, k]", "Subscript[c, k]", "Subscript[c, -k]")
        let gamma = "(Conjugate[\(u)] \(c) + Conjugate[\(v)] ConjugateTranspose[\(minus)])"
        let dagger = "(\(u) ConjugateTranspose[\(c)] + \(v) \(minus))"
        let ofC = "(\(c) ** ConjugateTranspose[\(c)] + ConjugateTranspose[\(c)] ** \(c))"
        let ofMinus = "(ConjugateTranspose[\(minus)] ** \(minus) + \(minus) ** ConjugateTranspose[\(minus)])"
        let product = "\(gamma) ** \(dagger) + \(dagger) ** \(gamma)"
        let given = ["Element[{\(u), \(v)}, Complexes]", "\(ofC) == 1", "\(ofMinus) == 1",
                     "\(c) ** \(minus) + \(minus) ** \(c) == 0",
                     "ConjugateTranspose[\(minus)] ** ConjugateTranspose[\(c)] + ConjugateTranspose[\(c)] ** ConjugateTranspose[\(minus)] == 0"]
        try await expect([
            (product, "Abs[\(u)]^2 \(ofC) + Abs[\(v)]^2 \(ofMinus)", .verified),
            (product, "(3/2) (Abs[\(u)]^2 \(ofC) + Abs[\(v)]^2 \(ofMinus))", .wrong),
            (product, "Abs[\(u)]^2 \(ofC) - Abs[\(v)]^2 \(ofMinus)", .wrong),
            (product, "Abs[\(u)]^2 + Abs[\(v)]^2", .verified)], given: given)
        // Without the relations between c_k and c_-k nothing makes the mixed products cancel.
        let open = try await check([(product, "Abs[\(u)]^2 + Abs[\(v)]^2")], given: Array(given.prefix(3)))[0]
        XCTAssertFalse(Checker.passing.contains(open.verdict.rawValue) || [.verified, .numeric].contains(open.verdict), open.finding)
    }

    // MARK: Vectors written as lists, and fields in n dimensions

    func testListsAndBerryConnections() async throws {
        let m = "{Sin[a/2] Exp[-I b], Cos[a/2]}"
        try await expect([
            ("I Conjugate[\(m)] . D[\(m), b]", "Sin[a/2]^2", .verified), ("I Conjugate[\(m)] . D[\(m), b]", "Cos[a/2]^2", .wrong),
            ("I Conjugate[\(m)] . D[\(m), a]", "0", .verified), ("2 {a, b} + {1, 0}", "{2 a + 1, 2 b}", .verified),
            ("2 {a, b} + {1, 0}", "{2 a, 2 b + 1}", .wrong), ("{a, b} - {a, b}", "0", .verified), ("{a, b} - {b, a}", "0", .wrong)],
            given: ["Element[a | b, Reals]"])
    }

    func testVectorCalculus() async throws {
        let at = "[x, y, z]", r = "{x, y, z}"
        try await expect([
            ("Curl[Curl[F\(at), \(r)], \(r)]", "Grad[Div[F\(at), \(r)], \(r)] - Laplacian[F\(at), \(r)]", .verified),
            ("Curl[Curl[F\(at), \(r)], \(r)]", "Grad[Div[F\(at), \(r)], \(r)] + Laplacian[F\(at), \(r)]", .needsContext),
            ("Div[u\(at) F\(at), \(r)]", "u\(at) Div[F\(at), \(r)] + F\(at) . Grad[u\(at), \(r)]", .verified),
            ("Div[u\(at) F\(at), \(r)]", "u\(at) Div[F\(at), \(r)] - F\(at) . Grad[u\(at), \(r)]", .needsContext)], given: [])
        let few = try await check([("Div[Grad[u[Array[x, n]], Array[x, n]], Array[x, n]]", "Laplacian[u[Array[x, n]], Array[x, n]]")],
                                  given: ["Element[n, Integers] && n >= 1"])[0]
        XCTAssertTrue(few.finding.contains("Proved in 1, 2 and 3 dimensions, but not for every $n$"), few.finding)
    }

    func testFokkerPlanckForTheSurprisal() async throws {
        let x = "Array[x, n]", p = "p[Sequence @@ Array[x, n], t]", s = "s"
        let given = ["Element[n, Integers] && n >= 1", "Element[G, Matrices[{n, n}, Reals]] && DiagonalMatrixQ[G]", "\(p) > 0"]
        try await expect([
            ("Div[G . Grad[\(p), \(x)] - f[\(x)] \(p), \(x)]", "Div[G . Grad[\(p), \(x)], \(x)] - \(p) Div[f[\(x)], \(x)] - f[\(x)] . Grad[\(p), \(x)]", .numeric),
            ("Grad[\(p), \(x)]", "-\(p) Grad[\(s), \(x)]", .numeric),
            ("Grad[\(p), \(x)]", "\(p) Grad[\(s), \(x)]", .needsContext),
            ("Laplacian[\(p), \(x)]", "-\(p) Laplacian[\(s), \(x)] + \(p) Grad[\(s), \(x)] . Grad[\(s), \(x)]", .numeric),
            ("Laplacian[\(p), \(x)]", "-\(p) Laplacian[\(s), \(x)] - \(p) Grad[\(s), \(x)] . Grad[\(s), \(x)]", .needsContext)],
            given: given, definitions: [("f", "f"), (s, "-Log[\(p)]")])
    }

    // MARK: Functions known only by name

    func testFunctionsKnownOnlyByName() async throws {
        let ode = try await check([("psi''[x]", "-k^2 psi[x]"), ("D[f[g[x]], x]", "f'[x] g'[x]"), ("D[f[g[x]], x]", "f'[g[x]] g'[x]")], given: [])
        XCTAssertEqual(ode.map(\.verdict), [.needsContext, .needsContext, .verified], "\(ode.map(\.finding))")
        XCTAssertTrue(ode[0].finding.contains("does not hold for every choice of") && ode[0].finding.contains("does not state"), ode[0].finding)
        // An equation of motion is used, and functions that would break it are never used against a step.
        try await expect([("psi''[x]/2", "-k^2 psi[x]/2", .verified)], given: ["psi''[x] == -k^2 psi[x]"])
        let broken = try await check([("psi''[x]/2", "k^2 psi[x]")], given: ["psi''[x] == -k^2 psi[x]"])[0]
        XCTAssertTrue([.unchecked, .needsContext].contains(broken.verdict), broken.finding)
    }

    // MARK: Matrices that depend on time (a Lindblad equation)

    func testDerivativesOfMatrices() async throws {
        let rho = ["Element[d, Integers] && d > 0", #"Element[\[Rho][t], Matrices[{d, d}, Complexes]] && HermitianMatrixQ[\[Rho][t]]"#, "Element[H, Matrices[{d, d}, Complexes]] && HermitianMatrixQ[H]", "Element[t, Reals]"]
        let motion = #"D[\[Rho][t], t] == -I (H . \[Rho][t] - \[Rho][t] . H)"#
        try await expect([
            (#"D[Tr[MatrixPower[\[Rho][t], 2]], t]"#, #"Tr[D[MatrixPower[\[Rho][t], 2], t]]"#, .verified),
            (#"D[Tr[\[Rho][t] . \[Rho][t]], t]"#, #"3 Tr[\[Rho][t] . D[\[Rho][t], t]]"#, .wrong),
            (#"D[Tr[\[Rho][t] . \[Rho][t]], t]"#, "0", .wrong)], given: rho)
        let still = try await check([(#"D[Tr[MatrixPower[\[Rho][t], 2]], t]"#, "0"), (#"D[Tr[\[Rho][t] . \[Rho][t]], t]"#, #"2 Tr[\[Rho][t] . D[\[Rho][t], t]]"#),
                                     (#"D[Tr[H . \[Rho][t] . H . \[Rho][t]], t]"#, "Tr[H]")], given: rho + [motion])
        XCTAssertTrue([.verified, .numeric].contains(still[0].verdict) && [.verified, .numeric].contains(still[1].verdict), "\(still.map(\.finding))")
        XCTAssertEqual(still[2].verdict, .wrong, still[2].finding)
        let results = try await check([
            ("D[Inverse[A[t]], t]", "-Inverse[A[t]] . D[A[t], t] . Inverse[A[t]]"), ("D[Inverse[A[t]], t]", "Inverse[A[t]] . D[A[t], t] . Inverse[A[t]]"),
            ("D[A[t] . A[t], t]", "A[t] . D[A[t], t] + D[A[t], t] . A[t]"), ("D[A[t] . A[t], t]", "2 A[t] . D[A[t], t]"),
            ("D[MatrixExp[2 t B], t]", "2 B . MatrixExp[2 t B]"), ("D[MatrixExp[2 t B], t]", "B . MatrixExp[2 t B]")],
            given: ["Element[A[t], Matrices[{n, n}, Reals]] && Det[A[t]] != 0", "Element[B, Matrices[{n, n}, Reals]]", "Element[t, Reals]"])
        for (index, result) in results.enumerated() {
            XCTAssertTrue(index % 2 == 0 ? [.verified, .numeric].contains(result.verdict) : result.verdict == .wrong, "\(index): \(result.finding)")
        }
        // A[t] need not commute with its derivative, and no rule covers this.
        try await expect([("D[MatrixExp[A[t]], t]", "D[A[t], t] . MatrixExp[A[t]]", .unchecked)], given: ["Element[A[t], Matrices[{n, n}, Reals]]", "Element[t, Reals]"])
    }

    // MARK: Averages (Huang et al. 2020)

    private static let i = "Subscript[OverHat[\\[Rho]], i]", j = "Subscript[OverHat[\\[Rho]], j]"
    private static let apart = "Expectation[Tr[capO . KroneckerProduct[\(i), \(j)]]]", joined = "Tr[capO . KroneckerProduct[Expectation[\(i)], Expectation[\(j)]]]"
    private static let states = #"Tr[capO . KroneckerProduct[\[Rho], \[Rho]]]"#
    private static let shapes = ["Element[n, Integers] && n > 0", #"Element[\[Rho], Matrices[{d, d}, Complexes]]"#, "Element[capO, Matrices[{d^2, d^2}, Complexes]]"]
    private static let means = [#"Expectation[\#(i)] == \[Rho]"#, #"Expectation[\#(j)] == \[Rho]"#]

    func testTwoIndependentSnapshots() async throws {
        let size = [("d", "2^n")], sizes = ["Element[\(Self.i) | \(Self.j), Matrices[{d, d}, Complexes]]"], independent = "Independent[\(Self.i), \(Self.j)]"
        let results = try await expect([(Self.apart, Self.joined, .verified), (Self.joined, Self.states, .verified), (Self.apart, "(3/2) \(Self.states)", .wrong),
                                        (Self.apart, Self.states.replacingOccurrences(of: "Tr[", with: "Tr[Transpose["  ).replacingOccurrences(of: ". Kron", with: "] . Kron"), .wrong)],
                                       given: Self.shapes + sizes + Self.means + [independent], definitions: size)
        XCTAssertTrue(results[0].finding.contains("Taken as random") && results[0].finding.contains(#"\hat{\rho}"#), results[0].finding)
        XCTAssertFalse(results[2].finding.contains("Sym(") || results[2].finding.contains("c1q"), results[2].finding)
        // Independence that Quod did not find in the paper is named, and only the first step rests on it.
        let steps: [(String, String?)] = [(Self.apart, Self.joined), (Self.joined, Self.states)]
        let supposed = try await check(steps, given: Self.shapes + sizes + Self.means, definitions: size, inferred: [independent])
        XCTAssertEqual(supposed.map(\.verdict), [.conditional, .verified], "\(supposed.map(\.finding))")
        XCTAssertTrue(supposed[0].finding.contains("find in the paper"), supposed[0].finding)
        // Without it the step must not pass, and neither may the second without the means.
        let silent = try await check(steps, given: Self.shapes + sizes, definitions: size)
        XCTAssertEqual(silent.map(\.verdict), [.conditional, .wrong], "\(silent.map(\.finding))")
        XCTAssertTrue(silent[0].finding.contains("Independent"), silent[0].finding)
        // The mean gives the size, but complex matrices can have a real mean.
        try await expect([(Self.apart, Self.joined, .verified)], given: Self.shapes + Self.means + [independent], definitions: size)
        try await expect([("Expectation[x . ConjugateTranspose[x]]", "Expectation[x . Transpose[x]]", .wrong)], given: ["Element[r, Matrices[{d, d}, Reals]]", "Expectation[x] == r"])
    }

    func testScalarAverages() async throws {
        try await expect([
            ("Expectation[(x - Expectation[x])^2]", "Expectation[x^2] - Expectation[x]^2", .verified),
            ("Expectation[(x - Expectation[x])^2]", "Expectation[x^2] + Expectation[x]^2", .wrong),
            ("Expectation[Exp[x] y^2]", "Expectation[Exp[x]] Expectation[y^2]", .verified), ("Expectation[Exp[x]]", "Exp[Expectation[x]]", .wrong),
            ("Expectation[x^2] >= Expectation[x]^2", nil, .numeric), ("Expectation[x^2] <= Expectation[x]^2", nil, .wrong)],
            given: ["Element[x | y, Reals]", "Independent[x, y]"])
        try await expect([("Expectation[(x + m)^2]", "s^2 + m^2", .verified), ("Expectation[(x + m)^2]", "s^2 + 2 m^2", .wrong), ("Variance[x]", "s^2", .verified)],
                         given: ["Element[x, Reals]", "Expectation[x] == 0", "Expectation[x^2] == s^2"])
    }

    func testIndependenceIsTakenExactlyAsStated() async throws {
        let whole = ("Expectation[x y z]", "Expectation[x] Expectation[y] Expectation[z]"), real = "Element[x | y | z, Reals]"
        try await expect([(whole.0, whole.1, .verified)], given: [real, "Independent[x, y, z]"])
        try await expect([(whole.0, whole.1, .unchecked)], given: [real, "Independent[x, y]", "Independent[y, z]", "Independent[x, z]"])
        try await expect([(whole.0, whole.1, .conditional), ("Expectation[x y z]", "Expectation[x y] Expectation[z]", .verified)], given: [real, "Independent[{x, y}, z]"])
    }

    /// Where the facts can't be kept to, or can't all hold, nothing is called true or false.
    func testAveragesThatShowNothing() async throws {
        try await expect([("Expectation[x]", "1", .conditional)], given: ["Element[x, Reals]", "Expectation[x] == 1", "Expectation[x] == 2"])
        try await expect([("Expectation[(x + 1)^2]", "3", .conditional)], given: ["Element[x, Reals]", "Expectation[x] == 1", "Expectation[x^2] == 0"])
        try await expect([("Expectation[Tr[a . b]]", "Tr[a . b]", .unchecked)], given: ["Element[a | b, Matrices[{d, d}, Complexes]]"])
        try await expect([("Expectation[f[x]]", "Expectation[x^2]", .unchecked)], given: ["RandomQuantity[x]", "ForAll[y, f[y] == y^2]"])
        // z is random too, and x_i under a sum stands for many quantities.
        try await expect([("Expectation[x z]", "z Expectation[x]", .wrong), ("Expectation[x z]", "Expectation[x^3]", .numeric)],
                         given: ["Element[x | z, Reals]", "RandomQuantity[x]", "z == x^2"])
        try await expect([("Expectation[Sum[Subscript[x, i], {i, 1, n}]]", "Expectation[Sum[Subscript[x, j], {j, 1, n}]]", .unchecked)],
                         given: ["RandomQuantity[Subscript[x, i], Subscript[x, j]]"])
        // f takes equal values at equal arguments.
        let same = try await check([("Expectation[f[(x + 1)^2]]", "Expectation[f[x^2 + 2 x + 1]]"), ("Expectation[f[Sin[x]^2 + Cos[x]^2]]", "f[1]")], given: ["RandomQuantity[x]"])
        XCTAssertTrue(same.allSatisfy { [.verified, .numeric].contains($0.verdict) }, "\(same.map(\.finding))")
        try await expect([("Expectation[f[Tr[A . B]]]", "Expectation[f[Tr[B . A]]]", .unchecked)], given: ["Element[A | B, Matrices[{n, n}, Complexes]]", "RandomQuantity[A, B]"])
    }

    func testNoCounterexampleFromADistributionThatIsOnlyNamed() async throws {
        let haar = ["d > 1", "Element[d, Integers]", "Element[capO, Matrices[{d, d}, Complexes]]", "Element[U | V, Matrices[{d, d}, Complexes]] && UnitaryMatrixQ[U]"]
        let moment: [(String, String?)] = [("Expectation[U . capO . ConjugateTranspose[U]]", "(Tr[capO]/d) IdentityMatrix[d]")]
        for (known, shown) in [(#"RandomQuantity[U] && Distributed[U, Subscript[\[Mu], "H"]]"#, #"\sim"#), ("RandomQuantity[U] && Expectation[f[U]] == Expectation[f[U . V]]", #"\mathbb{E}"#)] {
            let result = try await check(moment, given: haar + [known])[0]
            XCTAssertEqual(result.verdict, .unchecked, result.finding)
            XCTAssertTrue(result.finding.contains("could not tell whether") && result.finding.contains(shown), result.finding)
        }
        try await expect([(moment[0].0, moment[0].1, .wrong)], given: haar + ["RandomQuantity[U]"])
        // The distribution limits the values in a step without an average too.
        try await expect([("Floor[x/2]", "0", .unchecked), ("(x + 1)^2", "x^2 + 2 x + 1", .verified)],
                         given: ["RandomQuantity[x] && Distributed[x, UniformDistribution[{0, 1}]]"])
    }

    func testProbabilitiesAndVariances() async throws {
        let one = ["Element[A | c, Reals]", "RandomQuantity[A]", "e > 0"]
        try await expect([
            ("Probability[Abs[A - Expectation[A]] >= e] <= Variance[A]/e^2", nil, .numeric),
            ("Probability[Abs[A - Expectation[A]] >= e] > Variance[A]/e^2", nil, .wrong),
            ("Variance[c A]", "c^2 Variance[A]", .verified), ("Variance[c A]", "c Variance[A]", .wrong)], given: one)
        try await expect([("Probability[Abs[A - Expectation[A]] >= e] <= Variance[A]/e^2", nil, .numeric)], given: one,
                         definitions: [("Variance", "Function[{z}, Expectation[z^2] - Expectation[z]^2]")])
        try await expect([
            ("Variance[A + B]", "Variance[A] + Variance[B] + 2 Covariance[A, B]", .verified), ("Variance[A + B]", "Variance[A] + Variance[B]", .conditional),
            ("Probability[Conditioned[A > 1, B > 1]] Probability[B > 1]", "Probability[A > 1 && B > 1]", .verified)], given: ["Element[A | B, Reals]", "RandomQuantity[A, B]"])
    }

    // MARK: Averages over a density (the evidence bound of a Bayesian neural network)

    func testAveragesOverADensity() async throws {
        let q = #"Subscript[q, \[Theta]][w]"#, kl = [("KL", "Function[{a, b}, Integrate[a Log[a/b], w]]")]
        let bayes = [#"\[Pi][w, capD] == p[w] p[capD, w]/p[capD]"#, #"\[Pi][w, capD] == p[w, capD]"#]
        let given = ["RandomQuantity[w, \(q)]", "p[capD] > 0"]
        let bound = "Expectation[Log[\(q)/p[w]] - Log[p[capD, w]]] + Log[p[capD]]"
        let results = try await expect([("KL[\(q), p[w, capD]]", bound, .verified), ("KL[\(q), p[w, capD]]", "(3/2) (\(bound))", .wrong),
                                        (bound, "KL[\(q), p[w]] - Expectation[Log[p[capD, w]]] + Log[p[capD]]", .verified)], given: given + bayes, definitions: kl)
        XCTAssertTrue(results[0].finding.contains("with density"), results[0].finding)
        // Without Bayes' rule nothing says how p(w), p(D) and p(w|D) are related.
        try await expect([("KL[\(q), p[w, capD]]", bound, .needsContext)], given: given, definitions: kl)

        let plain = ["RandomQuantity[x, q[x]]"]
        try await expect([("Expectation[Log[q[x]/p[x]]] >= 0", nil, .numeric), ("Expectation[Log[q[x]/p[x]]] <= 0", nil, .wrong)], given: plain + ["Integrate[p[x], x] == 1"])
        try await expect([
            ("Expectation[Log[q[x]/p[x]]] >= 0", nil, .conditional),
            ("Expectation[x^2]", "Integrate[x^2 q[x], {x, -Infinity, Infinity}]", .verified), ("Expectation[x^2]", "Integrate[x^2 p[x], {x, -Infinity, Infinity}]", .wrong),
            ("Expectation[(x - Expectation[x])^2]", "Expectation[x^2] - Expectation[x]^2", .verified),
            ("Expectation[(x - Expectation[x])^2]", "Expectation[x^2] + Expectation[x]^2", .wrong),
            // A density may be more than 1, and points say nothing of a change of variable.
            ("Integrate[q[x]^2, x] <= 1", nil, .wrong)], given: plain)
        let shifted = try await check([("Expectation[f[x + 1]] + Integrate[q[x - a], x]", "Expectation[f[x + 1]] + 1")], given: plain)[0]
        XCTAssertNotEqual(shifted.verdict, .wrong, shifted.finding)
        try await expect([("D[Expectation[f[x]], t]", "Expectation[f[x] D[Log[Subscript[q, t][x]], t]]", .verified),
                          ("D[Expectation[f[x]], t]", "Expectation[D[Log[Subscript[q, t][x]], t]]", .wrong)], given: ["RandomQuantity[x, Subscript[q, t][x]]"])
        try await expect([("Expectation[(x + 1)^2]", "Expectation[x^2] + 1", .verified), ("Expectation[(x + 1)^2]", "Expectation[x^2] + 3", .wrong)], given: plain + ["Expectation[x] == 0"])
        try await expect([("Expectation[x y]", "Expectation[x] Expectation[y]", .unchecked)], given: plain + ["RandomQuantity[y, p[y]]"])
    }

    func testAveragesOverADensityWrittenOut() async throws {
        try await expect([("Expectation[x]", "1/k", .verified), ("Expectation[x]", "2/k", .wrong)], given: ["RandomQuantity[x, k Exp[-k x]]", "x > 0", "k > 0"])
        // Not a density, since its integral is not 1.
        try await expect([("Expectation[x^2]", "1/2", .unchecked)], given: ["RandomQuantity[x, Exp[-x^2]]"])
    }

    /// p(w|D) with a bar, a Function of a density, and ForAll.
    func testConditionalDensitiesAsAModelWritesThem() async throws {
        let q = #"Subscript[q, \[Theta]]"#, kl = ("KL", "Function[{a, b}, Integrate[a Log[a/b], w]]")
        for bar in ["|", #"\[Conditioned]"#] {
            let posterior = "p[w \(bar) capD]", likelihood = "p[capD \(bar) w]"
            let given = ["\(posterior) == p[w] \(likelihood)/p[capD]", "RandomQuantity[w, \(q)[w]]", "p[capD] > 0",
                         "ForAll[w, Implies[\(q)[w] > 0, p[w] > 0 && \(likelihood) > 0]]", "Expectation[Abs[Log[\(q)[w]/p[w]]]] < Infinity"]
            let bound = "Expectation[Log[\(q)[w]/p[w]] - Log[\(likelihood)]] + Log[p[capD]]"
            let elbo = "Function[{\(q)}, -KL[\(q)[w], p[w]] + Expectation[Log[\(likelihood)]]]"
            try await expect([("KL[\(q)[w], \(posterior)]", bound, .verified), ("KL[\(q)[w], \(posterior)]", "(3/2) (\(bound))", .wrong),
                              (bound, "-F[\(q)] + Log[p[capD]]", .verified), (bound, "F[\(q)] + Log[p[capD]]", .wrong)],
                             given: given, definitions: [kl, ("F", elbo)])
            // p(w|D) is not p(w, D).
            try await expect([("KL[\(q)[w], p[w, capD]]", bound, .wrong)], given: given, definitions: [kl])
        }
    }
}
