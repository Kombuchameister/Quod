import XCTest
@testable import QuodCore

/// What Quod said wrongly about equations in real papers, found with Scripts/papers.py. The Wolfram tests are left out where there is no kernel.
final class PaperFindingsTests: XCTestCase {
    private func check(_ steps: [(String, String?)], given: [String], definitions: [(String, String)] = [], sympy: Bool = false) async throws -> [StepResult] {
        if !sympy { try XCTSkipIf(WolframRunner.kernels.isEmpty, "No Wolfram kernel") }
        let context = definitions.map { ContextItem(id: $0.0, kind: .definition, latex: $0.0, symbol: $0.0, wolfram: $0.1, grounding: .paper(page: 1)) }
            + given.map { ContextItem(id: $0, kind: .domain, latex: $0, wolfram: $0, grounding: .paper(page: 1)) }
        let planned = steps.enumerated().map { PlannedStep(id: $0 + 1, left: $1.1 == nil ? "" : $1.0, right: $1.1 ?? "", claim: $1.1 == nil ? $1.0 : nil) }
        return try await sympy ? Checker.run(steps: planned, context: context, missing: [], with: SymPyRunner()).results
            : Checker.run(steps: planned, context: context, missing: [], with: WolframRunner()).results
    }
    private let square = ["Element[n, Integers] && n > 0", "Element[A | B, Matrices[{n, n}, Reals]]"]
    private let trace: [(String, String?)] = [("Tr[A . B]", "Tr[B . A]"), ("Tr[A . B]", "2 Tr[B . A]")]

    // MARK: Vectors of a length given as a letter

    private let vectors = ["Element[n, Integers] && n > 0", "Element[x, Vectors[n, Reals]]", "Element[y, Vectors[n, Reals]]"]
    private let passes: Set<Verdict> = [.verified, .numeric, .byDefinition, .approximate]

    /// Cauchy-Schwarz the wrong way round is an equality for length 1, which is all that was tried.
    private func checkVectorLengths(sympy: Bool) async throws {
        let claims: [(String, String?)] = [("(x . y)^2 >= (x . x) (y . y)", nil), ("(x . y)^2 <= (x . x) (y . y)", nil)]
        for context in [vectors, vectors + ["n > 1"], ["Element[x, Vectors[3, Reals]]", "Element[y, Vectors[3, Reals]]"]] {
            let results = try await check(claims, given: context, sympy: sympy)
            XCTAssertEqual(results[0].verdict, .wrong, "\(context): \(results[0].finding)")
            XCTAssertEqual(results[1].verdict, .numeric, "\(context): \(results[1].finding)")
        }
        // A vector before a matrix, and the outer product beside the inner one.
        let steps: [(String, String?)] = [("x . A . y", "y . Transpose[A] . x"), ("x . A . y", "x . Transpose[A] . y"),
                                          ("Tr[x . Transpose[y]]", "y . x"), ("Tr[x . Transpose[y]]", "2 y . x"),
                                          ("(x . y) x", "(x . Transpose[x]) . y"), ("(x . y) x", "(y . Transpose[y]) . x")]
        let results = try await check(steps, given: vectors + ["Element[A, Matrices[{n, n}, Reals]]"], sympy: sympy)
        for (index, result) in results.enumerated() {
            if index % 2 == 0 { XCTAssertTrue(passes.contains(result.verdict), "\(steps[index]): \(result.finding)") }
            else { XCTAssertFalse(passes.contains(result.verdict), "\(steps[index]): \(result.finding)") }
        }
    }

    func testVectorsAreNotTestedWithLengthOne() async throws {
        try await checkVectorLengths(sympy: false)
        // The KroneckerProduct of two vectors added to a matrix is their outer product.
        let lemma = "Det[A] (1 + y . Inverse[A] . x)"
        let results = try await check([("Det[A + KroneckerProduct[x, y]]", lemma), ("Det[A + 2 KroneckerProduct[x, y]]", lemma)],
                                      given: vectors + ["Element[A, Matrices[{n, n}, Reals]] && Det[A] != 0"])
        XCTAssertTrue(passes.contains(results[0].verdict), results[0].finding)
        XCTAssertEqual(results[1].verdict, .wrong, results[1].finding)
    }
    func testSymPyDoesNotTestVectorsWithLengthOne() async throws { try await checkVectorLengths(sympy: true) }

    // MARK: Delta functions, which are zero wherever they are sampled

    func testAgreementBetweenDeltaFunctionsAtTestPointsIsNoEvidence() async throws {
        let results = try await check([("DiracDelta[a x]", "DiracDelta[x]"), ("D[HeavisideTheta[x], x]", "2 DiracDelta[x]"),
                                       ("D[HeavisideTheta[x], x]", "DiracDelta[x]"),
                                       ("Integrate[DiracDelta[x - a] Cos[x], {x, -Infinity, Infinity}]", "Cos[a]")],
                                      given: ["a > 0"])
        for result in results.prefix(2) { XCTAssertFalse(passes.contains(result.verdict), result.finding) }
        for result in results.suffix(2) { XCTAssertTrue(passes.contains(result.verdict), result.finding) }
    }

    // MARK: Assumptions about what is random that Quod can't use (Mele 2024, eq. 50)

    func testNoCounterexampleFromADistributionThatIsOnlyNamed() async throws {
        let haar = ["d > 1", "Element[d, Integers]", "Element[capO, Matrices[{d, d}, Complexes]]", "Element[U | V, Matrices[{d, d}, Complexes]] && UnitaryMatrixQ[U]"]
        let moment: [(String, String?)] = [("Expectation[U . capO . ConjugateTranspose[U]]", "(Tr[capO]/d) IdentityMatrix[d]")]
        for (known, shown) in [(#"RandomQuantity[U] && Distributed[U, Subscript[\[Mu], "H"]]"#, #"\sim"#), ("RandomQuantity[U] && Expectation[f[U]] == Expectation[f[U . V]]", #"\mathbb{E}"#)] {
            let result = try await check(moment, given: haar + [known])[0]
            XCTAssertEqual(result.verdict, .unchecked, result.finding)
            XCTAssertTrue(result.finding.contains("could not tell whether") && result.finding.contains(shown), result.finding)
            XCTAssertFalse(result.finding.contains("unicode"), result.finding)
        }
        // Over unitaries of no stated kind it is false, and what can be tested is still tested.
        let any = try await check(moment, given: haar + ["RandomQuantity[U]"])[0]
        XCTAssertEqual(any.verdict, .wrong, any.finding)
        let mean = try await check([("Expectation[U . capO]", "2 M . capO")], given: haar + ["Element[M, Matrices[{d, d}, Complexes]]", "Expectation[U] == M"].filter { !$0.contains("Unitary") } + ["Element[U | V, Matrices[{d, d}, Complexes]]"])[0]
        XCTAssertEqual(mean.verdict, .wrong, mean.finding)
    }

    // MARK: Assumptions that Wolfram answers for the name of a matrix (Murphy 2025, eq. 2.13)

    func testWhatIsSaidOfAMatrixIsNoContradiction() async throws {
        for known in ["Dimensions[A] == {n, n}", "Length[A] == n", "MatrixQ[A]", "SquareMatrixQ[A]"] {
            let results = try await check(trace, given: square + [known])
            XCTAssertEqual(results.map(\.verdict), [.verified, .wrong], "\(known): \(results.map(\.finding))")
        }
        // Random matrices do not satisfy these, so they give no counterexample; the true step must still be proved.
        for known in ["And @@ Flatten[Table[A[[i, j]] >= 0, {i, n}, {j, n}]] && And @@ Table[Sum[A[[i, j]], {j, 1, n}] == 1, {i, n}]", "AllTrue[Flatten[A], # >= 0 &]"] {
            let results = try await check(trace, given: square + [known])
            XCTAssertEqual(results[0].verdict, .verified, "\(known): \(results[0].finding)")
            XCTAssertFalse([.verified, .numeric].contains(results[1].verdict) || results[1].finding.contains("contradict"), "\(known): \(results[1].finding)")
        }
        let real = try await check([("Sqrt[c[1]^2]", "c[1]")], given: ["And @@ Table[c[i] > 0, {i, 2}]", "c[1] < 0"])[0]
        XCTAssertTrue(real.finding.contains("contradict"), real.finding)
    }

    func testInequalitiesBetweenVectorsHoldEntryByEntry() async throws {
        let given = ["Element[n, Integers] && n > 0", "Element[u | v | w, Vectors[n, Reals]]", "And @@ Thread[u <= v]"]
        let results = try await check([("And @@ Thread[2 u <= 2 v]", nil), ("And @@ Thread[v <= u]", nil), ("And @@ Thread[u <= w]", nil)], given: given)
        XCTAssertEqual(results[0].verdict, .numeric, results[0].finding)
        for result in results.dropFirst() { XCTAssertFalse([.verified, .numeric].contains(result.verdict), result.finding) }
        XCTAssertFalse(results[0].readLeft.contains("@@") || results[0].readLeft.contains("Apply"), results[0].readLeft)
        let free = try await check([("And @@ Thread[u <= v]", nil)], given: Array(given.prefix(2)))[0]
        XCTAssertEqual(free.verdict, .wrong, free.finding)
    }

    /// Sums of powers of a matrix known only by name can not be proved, but tested in examples where they settle. The finding says so.
    func testSumsOfMatrixPowersAreTriedInExamples() async throws {
        let given = ["Element[n, Integers] && n > 0", "Element[T, Matrices[{n, n}, Reals]]", "Element[r, Vectors[n, Reals]]", "0 <= g < 1"]
        let sum = "Sum[g^k MatrixPower[T, k] . r, {k, 0, Infinity}]"
        let start = Date()
        let results = try await check([(sum, "Inverse[IdentityMatrix[n] - g T] . r"), ("Limit[Sum[g^k MatrixPower[T, k] . r, {k, 0, m - 1}], m -> Infinity]", sum)], given: given)
        for result in results {
            XCTAssertEqual(result.verdict, .numeric, result.finding)
            XCTAssertTrue(result.finding.contains("not proved"), result.finding)
        }
        let wrong = try await check([(sum, "Inverse[IdentityMatrix[n] + g T] . r"), (sum, "2 Inverse[IdentityMatrix[n] - g T] . r")], given: given)
        for result in wrong { XCTAssertEqual(result.verdict, .wrong, result.finding) }
        XCTAssertLessThan(Date().timeIntervalSince(start), 45)
    }

    func testBothPassesFitIntoTheTimeAllowed() throws {
        let step = PlannedStep(id: 1, left: "a", right: "b")
        XCTAssertTrue(Checker.call(steps: [step], context: [], seconds: 50).hasSuffix(",\n  50\n]"))
        XCTAssertFalse(Checker.call(steps: [step], context: []).contains("50"))
    }

    // MARK: Sides that are the same once the definitions are put in (Aste and Chung 2016, eq. 8)

    func testOperatorsThatAreTheSameByDefinition() async throws {
        for sympy in [false, true] {
            let results = try await check([("capB ** c - c ** capB", "(h ** b) ** c - c ** (h ** b)"), ("b ** c", "b ** c")],
                                          given: ["h ** b + b ** h == 0"], definitions: [("capB", "h ** b")], sympy: sympy)
            XCTAssertEqual(results[0].verdict, .byDefinition, "SymPy: \(sympy). \(results[0].finding)")
            XCTAssertTrue(results[1].finding.contains("same expression"), results[1].finding)
        }
    }

    func testSymPyFindsNoContradictionEither() async throws {
        for known in ["Dimensions[A] == {n, n}", "MatrixQ[A]"] {
            let results = try await check(trace, given: ["Element[n, Integers] && n > 0", "Element[A, Matrices[{n, n}, Reals]]", "Element[B, Matrices[{n, n}, Reals]]", known], sympy: true)
            XCTAssertFalse(results[0].verdict == .wrong || results[0].finding.contains("contradict"), "\(known): \(results[0].finding)")
        }
    }

    /// Checks each step, and that none of the false ones passes.
    private func expect(_ cases: [(String, String?, Verdict)], given: [String], definitions: [(String, String)] = [], line: UInt = #line) async throws {
        let results = try await check(cases.map { ($0.0, $0.1) }, given: given, definitions: definitions)
        for (item, result) in zip(cases, results) {
            XCTAssertEqual(result.verdict, item.2, "\(item.0) == \(item.1 ?? "") gave: \(result.finding)", line: line)
        }
    }

    // MARK: Matrices that depend on time (a Lindblad equation, 2024)

    func testDerivativesOfMatrices() async throws {
        let rho = ["Element[d, Integers] && d > 0", #"Element[\[Rho][t], Matrices[{d, d}, Complexes]] && HermitianMatrixQ[\[Rho][t]]"#, "Element[H, Matrices[{d, d}, Complexes]] && HermitianMatrixQ[H]", "Element[t, Reals]"]
        let motion = #"D[\[Rho][t], t] == -I (H . \[Rho][t] - \[Rho][t] . H)"#
        try await expect([
            (#"D[Tr[MatrixPower[\[Rho][t], 2]], t]"#, #"Tr[D[MatrixPower[\[Rho][t], 2], t]]"#, .verified),
            (#"D[Tr[\[Rho][t] . \[Rho][t]], t]"#, #"2 Tr[\[Rho][t] . D[\[Rho][t], t]]"#, .verified),
            (#"D[Tr[\[Rho][t] . \[Rho][t]], t]"#, #"3 Tr[\[Rho][t] . D[\[Rho][t], t]]"#, .wrong),
            (#"D[Tr[\[Rho][t] . \[Rho][t]], t]"#, "0", .wrong)], given: rho)
        try await expect([(#"D[Tr[MatrixPower[\[Rho][t], 2]], t]"#, "0", .verified)], given: rho + [motion])
        try await expect([
            ("D[Inverse[A[t]], t]", "-Inverse[A[t]] . D[A[t], t] . Inverse[A[t]]", .verified),
            ("D[Inverse[A[t]], t]", "Inverse[A[t]] . D[A[t], t] . Inverse[A[t]]", .wrong),
            ("D[A[t] . A[t], t]", "2 A[t] . D[A[t], t]", .wrong),
            ("D[Log[Det[A[t]]], t]", "Tr[Inverse[A[t]] . D[A[t], t]]", .verified),
            ("D[MatrixExp[2 t B], t]", "B . MatrixExp[2 t B]", .wrong),
            // A[t] need not commute with its derivative, and no rule covers this.
            ("D[MatrixExp[A[t]], t]", "D[A[t], t] . MatrixExp[A[t]]", .unchecked)],
            given: ["Element[A[t], Matrices[{n, n}, Reals]] && Det[A[t]] != 0", "Element[B, Matrices[{n, n}, Reals]]", "Element[t, Reals]"])
    }

    // MARK: Grad, Div, Curl and Laplacian of fields known only by name (a Fokker-Planck equation)

    func testVectorCalculus() async throws {
        let at = "[x, y, z]", r = "{x, y, z}"
        try await expect([
            ("Curl[Curl[F\(at), \(r)], \(r)]", "Grad[Div[F\(at), \(r)], \(r)] - Laplacian[F\(at), \(r)]", .verified),
            ("Curl[Curl[F\(at), \(r)], \(r)]", "Grad[Div[F\(at), \(r)], \(r)] + Laplacian[F\(at), \(r)]", .needsContext),
            ("Div[u\(at) F\(at), \(r)]", "u\(at) Div[F\(at), \(r)] + F\(at) . Grad[u\(at), \(r)]", .verified),
            ("Div[u\(at) F\(at), \(r)]", "u\(at) Div[F\(at), \(r)] - F\(at) . Grad[u\(at), \(r)]", .needsContext)], given: [])
        let any = ["Element[n, Integers] && n >= 1", "Element[x, Vectors[n, Reals]]", "Element[A, Matrices[{n, n}, Reals]]"]
        try await expect([("Grad[x . A . x, x]", "2 A . x", .numeric), ("Div[x, x]", "n", .numeric), ("Div[x, x]", "n + 1", .wrong)], given: any + ["SymmetricMatrixQ[A]"])
        try await expect([("Grad[x . A . x, x]", "2 A . x", .wrong)], given: any)
        // What the components can't show of a matrix is no ground for a counterexample. Whole orthogonal matrices are drawn instead.
        try await expect([("Grad[(A . x) . (A . x), x]", "2 x", .numeric), ("Grad[(A . x) . (A . x), x]", "x", .wrong)], given: any + ["OrthogonalMatrixQ[A]"])
        let few = try await check([("Div[Grad[u[Array[x, n]], Array[x, n]], Array[x, n]]", "Laplacian[u[Array[x, n]], Array[x, n]]")], given: [any[0]])[0]
        XCTAssertTrue(few.finding.contains("Proved in 1, 2 and 3 dimensions, but not for every $n$"), few.finding)
    }

    func testFokkerPlanckForTheSurprisal() async throws {
        let x = "Array[x, n]", p = "p[Sequence @@ Array[x, n], t]", s = "s"
        let given = ["Element[n, Integers] && n >= 1", "Element[G, Matrices[{n, n}, Reals]] && DiagonalMatrixQ[G]", "\(p) > 0"]
        // The definition f(x) = f, which says nothing, must not count as a circle.
        try await expect([
            ("Div[G . Grad[\(p), \(x)] - f[\(x)] \(p), \(x)]", "Div[G . Grad[\(p), \(x)], \(x)] - \(p) Div[f[\(x)], \(x)] - f[\(x)] . Grad[\(p), \(x)]", .numeric),
            ("Grad[\(p), \(x)]", "-\(p) Grad[\(s), \(x)]", .numeric),
            ("Grad[\(p), \(x)]", "\(p) Grad[\(s), \(x)]", .needsContext),
            ("Laplacian[\(p), \(x)]", "-\(p) Laplacian[\(s), \(x)] + \(p) Grad[\(s), \(x)] . Grad[\(s), \(x)]", .numeric)],
            given: given, definitions: [("f", "f"), (s, "-Log[\(p)]")])
    }

    /// A statement about a function known only by name can depend on what the paper says of it, so a failure is not called wrong.
    func testFunctionsKnownOnlyByName() async throws {
        let ode = try await check([("psi''[x]", "-k^2 psi[x]"), ("D[f[g[x]], x]", "f'[x] g'[x]"), ("D[f[g[x]], x]", "f'[g[x]] g'[x]")], given: [])
        XCTAssertEqual(ode.map(\.verdict), [.needsContext, .needsContext, .verified], "\(ode.map(\.finding))")
        XCTAssertTrue(ode[0].finding.contains("does not hold for every choice of") && ode[0].finding.contains("does not state"), ode[0].finding)
        // Functions that would break an assumption are never used against a step.
        try await expect([("psi''[x]/2", "k^2 psi[x]", .unchecked)], given: ["psi''[x] == -k^2 psi[x]"])
    }

    // MARK: Probabilities and variances (Chebyshev's inequality for random states)

    func testProbabilitiesAndVariances() async throws {
        let one = ["Element[A | c, Reals]", "RandomQuantity[A]", "e > 0"]
        try await expect([
            ("Probability[Abs[A - Expectation[A]] >= e] <= Variance[A]/e^2", nil, .numeric),
            ("Probability[Abs[A - Expectation[A]] >= e] > Variance[A]/e^2", nil, .wrong),
            ("Variance[c A]", "c^2 Variance[A]", .verified), ("Variance[c A]", "c Variance[A]", .wrong)], given: one)
        try await expect([("Probability[Abs[A - Expectation[A]] >= e] <= Variance[A]/e^2", nil, .numeric)], given: one,
                         definitions: [("Variance", "Function[{z}, Expectation[z^2] - Expectation[z]^2]")])
        let two = ["Element[A | B, Reals]", "RandomQuantity[A, B]"]
        try await expect([
            ("Variance[A + B]", "Variance[A] + Variance[B] + 2 Covariance[A, B]", .verified),
            ("Variance[A + B]", "Variance[A] + Variance[B]", .conditional),
            ("Probability[Conditioned[A > 1, B > 1]] Probability[B > 1]", "Probability[A > 1 && B > 1]", .verified)], given: two)
        try await expect([("Variance[NormalDistribution[0, s]]", "s^2", .verified)], given: ["s > 0"])
    }

    // MARK: Averages over a stated density (the evidence bound of a Bayesian neural network)

    func testAveragesOverADensity() async throws {
        let q = #"Subscript[q, \[Theta]][w]"#, kl = [("KL", "Function[{a, b}, Integrate[a Log[a/b], w]]")]
        let bayes = [#"\[Pi][w, capD] == p[w] p[capD, w]/p[capD]"#, #"\[Pi][w, capD] == p[w, capD]"#]
        let given = ["RandomQuantity[w, \(q)]", "p[capD] > 0"]
        let bound = "Expectation[Log[\(q)/p[w]] - Log[p[capD, w]]] + Log[p[capD]]"
        try await expect([("KL[\(q), p[w, capD]]", bound, .verified), ("KL[\(q), p[w, capD]]", "(3/2) (\(bound))", .wrong),
                          (bound, "KL[\(q), p[w]] - Expectation[Log[p[capD, w]]] + Log[p[capD]]", .verified)], given: given + bayes, definitions: kl)
        // Without Bayes' rule nothing says how p(w), p(D) and p(w|D) are related.
        try await expect([("KL[\(q), p[w, capD]]", bound, .needsContext)], given: given, definitions: kl)

        let plain = ["RandomQuantity[x, q[x]]"], normal = plain + ["Integrate[p[x], x] == 1"]
        try await expect([("Expectation[Log[q[x]/p[x]]] >= 0", nil, .numeric), ("Expectation[Log[q[x]/p[x]]] <= 0", nil, .wrong)], given: normal)
        try await expect([
            ("Expectation[Log[q[x]/p[x]]] >= 0", nil, .conditional),
            ("Expectation[x^2]", "Integrate[x^2 q[x], {x, -Infinity, Infinity}]", .verified),
            ("Expectation[x^2]", "Integrate[x^2 p[x], {x, -Infinity, Infinity}]", .wrong),
            ("Expectation[(x - Expectation[x])^2]", "Expectation[x^2] - Expectation[x]^2", .verified),
            ("Expectation[(x - Expectation[x])^2]", "Expectation[x^2] + Expectation[x]^2", .wrong)], given: plain)
        try await expect([
            ("D[Expectation[f[x]], t]", "Expectation[f[x] D[Log[Subscript[q, t][x]], t]]", .verified),
            ("D[Expectation[f[x]], t]", "Expectation[D[Log[Subscript[q, t][x]], t]]", .wrong)], given: ["RandomQuantity[x, Subscript[q, t][x]]"])
        try await expect([("Expectation[x]", "1/k", .verified), ("Expectation[x]", "2/k", .wrong)], given: ["RandomQuantity[x, k Exp[-k x]]", "x > 0", "k > 0"])
        // Not a density, since its integral is not 1; and x and y not said to be independent.
        try await expect([("Expectation[x^2]", "1/2", .unchecked)], given: ["RandomQuantity[x, Exp[-x^2]]"])
        try await expect([("Expectation[x y]", "Expectation[x] Expectation[y]", .unchecked)], given: plain + ["RandomQuantity[y, p[y]]"])
    }

    /// The notation Terra chose for the same equation: p(w|D) with a bar, a Function inside a definition, and ForAll.
    func testConditionalDensitiesAsAModelWritesThem() async throws {
        XCTAssertEqual(ContextItem.definition(of: "f", parameters: ["a", "b"], as: "Function[{a, b}, a b]"), "f :> Function[{a, b}, a b]")
        XCTAssertEqual(ContextItem.definition(of: "f", parameters: ["a"], as: "Function[{b}, a b]"), "f :> Function[{a}, Function[{b}, a b]]")
        XCTAssertEqual(ContextItem.definition(of: "f", parameters: ["a"], as: "Function[{a}, a^2][3]"), "f :> Function[{a}, Function[{a}, a^2][3]]")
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
        // A stated average is kept to: values that break it are no counterexample.
        try await expect([("Expectation[(x + 1)^2]", "Expectation[x^2] + 1", .unchecked), ("Expectation[(x + 1)^2]", "Expectation[x^2] + 2 Expectation[x] + 1", .verified)],
                         given: ["RandomQuantity[x, q[x]]", "Expectation[x] == 0"])
    }
}
