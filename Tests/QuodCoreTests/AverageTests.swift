import XCTest
@testable import QuodCore

/// Averages over randomness: what Quod reads, and how it shows it.
final class AverageReadingTests: XCTestCase {
    func testDescriptionsInWordsAreNotCode() {
        for prose in ["Expectation over the random unitaries and measurement outcomes", "Function[{x}, average of x over outcomes]",
                      "the unknown quantum state", "density matrix describing some quantum system"] {
            XCTAssertTrue(Planner.isProse(prose), prose)
        }
        for code in ["2 m capE", "hbar omega tau", "Tr[capO . KroneckerProduct[a, b]]", #"Subscript[k, "in the bulk of it"] x"#, "a b c d e f",
                     "Element[n, Integers] && n > 0", #"\[Gamma] \[Omega] t"#, "Integrate[f[x], {x, 0, a}]", "kB T Log[Z]", "-I hbar D[psi[x], x]"] {
            XCTAssertFalse(Planner.isProse(code), code)
        }
    }

    func testWhatIsGivenInWordsIsListedAsMissing() throws {
        let answer = try JSONValue.parse(Data(#"""
        {"latex": ["x"], "context": [
          {"id": "e", "kind": "definition", "latex": "\\mathbb{E}", "symbol_wl": "capE", "parameters": ["x"], "wolfram": "Expectation over the random unitaries and measurement outcomes", "source": "inferred", "quote": "", "page": null},
          {"id": "m", "kind": "relation", "latex": "", "symbol_wl": "", "parameters": [], "wolfram": "Expectation[x] == m", "source": "inferred", "quote": "", "page": null}],
         "steps": [{"operation": "", "left_wl": "the mean of all outcomes", "right_wl": "m", "claim_wl": "", "uses": [], "is_approximation": false, "tolerance": null, "note": "", "equations": []}],
         "missing": [], "need_pages": [], "defines": "", "problem": ""}
        """#.utf8))
        let plan = Planner.plan(from: answer, model: "test", paper: nil, page: nil, screen: "")
        XCTAssertEqual(plan.context.map(\.id), ["m"])
        XCTAssertEqual(plan.missing.map(\.wolfram), ["capE"])
        XCTAssertTrue(plan.steps[0].left.isEmpty && plan.steps[0].note.contains("words"))
    }

    func testAccentsAndAveragesAreSetAsMaths() {
        XCTAssertEqual(Checker.tidy(#"\text{Expectation}\left(\text{$\rho $hat}_i\right)"#), #"\mathbb{E}\left(\hat{\rho}_i\right)"#)
        XCTAssertEqual(Checker.tidy(#"\text{xhat}+\text{$\psi $bar}+\text{$\rho $AB}"#), #"\hat{x}+\bar{\psi}+\rho\text{AB}"#)
        XCTAssertEqual(Checker.tidy(#"\text{chart}+\text{Tr}"#), #"\text{chart}+\text{Tr}"#)
    }

    /// The PDF of Huang et al. (2020) stores the hats of a line together, before the letters they belong to.
    func testQuotesAreFoundWhateverBecameOfTheirAccents() {
        let page = "one could predict it using two independent snapshots\u{2C6}\n\u{2C6}\n\u{3C1}i,\n\u{3C1}j,i \u{338}= j. Because of independence, the caf\u{E9} is \u{2C6}a."
        let paper = Paper(title: "", pages: ["Nothing of the kind.", page])
        for quote in ["using two independent snapshots\u{2C6} \u{3C1}i, \u{2C6} \u{3C1}j,i \u{338}= j", "two independent snapshots \u{3C1}\u{302}i, \u{3C1}\u{302}j, i \u{2260} j", "the cafe is \u{E2}"] {
            XCTAssertEqual(paper.page(quoting: quote, hint: nil), 2, quote)
        }
        XCTAssertNil(paper.page(quoting: "using two dependent snapshots\u{2C6} \u{3C1}i", hint: nil))
        XCTAssertNil(paper.page(quoting: "two independent snapshots\u{2C6} \u{3C3}i, \u{2C6} \u{3C3}j", hint: nil), "Other letters are another quote")
    }

    func testSymPySaysThatItCannotCheckAverages() async throws {
        let step = PlannedStep(id: 1, left: "Expectation[x + y]", right: "Expectation[x] + Expectation[y]")
        let result = try await Checker.run(steps: [step], context: [], missing: [], with: SymPyRunner()).results[0]
        XCTAssertEqual(result.verdict, .unchecked)
        XCTAssertTrue(result.finding.contains("Wolfram"), result.finding)
    }
}

/// These start a Wolfram kernel, and are left out where there is none.
final class AverageKernelTests: XCTestCase {
    private static let step1 = (#"Expectation[Tr[capO . KroneckerProduct[Subscript[\[Rho]hat, i], Subscript[\[Rho]hat, j]]]]"#,
                                #"Tr[capO . KroneckerProduct[Expectation[Subscript[\[Rho]hat, i]], Expectation[Subscript[\[Rho]hat, j]]]]"#)
    private static let shapes = ["Element[n, Integers] && n > 0", #"Element[\[Rho], Matrices[{d, d}, Complexes]]"#,
                                 #"Element[Subscript[\[Rho]hat, i], Matrices[{d, d}, Complexes]] && Element[Subscript[\[Rho]hat, j], Matrices[{d, d}, Complexes]]"#,
                                 "Element[capO, Matrices[{d^2, d^2}, Complexes]]", "i != j"]
    private static let means = [#"Expectation[Subscript[\[Rho]hat, i]] == \[Rho]"#, #"Expectation[Subscript[\[Rho]hat, j]] == \[Rho]"#]
    private static let apart = #"Independent[Subscript[\[Rho]hat, i], Subscript[\[Rho]hat, j]]"#

    /// Steps with a nil right side are statements.
    private func check(_ steps: [(String, String?)], given: [String], inferred: [String] = [], definitions: [(String, String)] = []) async throws -> [StepResult] {
        try XCTSkipIf(WolframRunner.kernels.isEmpty, "No Wolfram kernel")
        let context = definitions.map { ContextItem(id: $0.0, kind: .definition, latex: $0.0, symbol: $0.0, wolfram: $0.1, grounding: .paper(page: 1)) }
            + given.map { ContextItem(id: $0, kind: .domain, latex: $0, wolfram: $0, grounding: .paper(page: 1)) }
            + inferred.map { ContextItem(id: $0, kind: .domain, latex: $0, wolfram: $0, grounding: .notFound) }
        let planned = steps.enumerated().map { PlannedStep(id: $0 + 1, left: $1.1 == nil ? "" : $1.0, right: $1.1 ?? "", claim: $1.1 == nil ? $1.0 : nil) }
        return try await Checker.run(steps: planned, context: context, missing: [], with: WolframRunner()).results
    }

    /// The equation of Huang et al. (2020) that Quod could not check: E tr(O ρ̂ᵢ⊗ρ̂ⱼ) = tr(O Eρ̂ᵢ⊗Eρ̂ⱼ) = tr(O ρ⊗ρ).
    func testTwoIndependentSnapshots() async throws {
        let steps: [(String, String?)] = [Self.step1, (Self.step1.1, #"Tr[capO . KroneckerProduct[\[Rho], \[Rho]]]"#)]
        let size = [("d", "2^n")]
        let stated = try await check(steps, given: Self.shapes + Self.means + [Self.apart], definitions: size)
        XCTAssertEqual(stated.map(\.verdict), [.verified, .verified], "\(stated.map(\.finding))")
        XCTAssertTrue(stated[0].finding.contains(#"\hat{\rho}"#), stated[0].finding)
        XCTAssertFalse(stated[0].readLeft.contains("$"), stated[0].readLeft)

        // Independence that Quod did not find in the paper is named, and only the first step rests on it.
        let supposed = try await check(steps, given: Self.shapes + Self.means, inferred: [Self.apart], definitions: size)
        XCTAssertEqual(supposed.map(\.verdict), [.conditional, .verified], "\(supposed.map(\.finding))")
        XCTAssertTrue(supposed[0].finding.contains("find in the paper"), supposed[0].finding)

        // Without it the step must not pass, and neither may the second without the means.
        let silent = try await check(steps, given: Self.shapes, definitions: size)
        XCTAssertEqual(silent[0].verdict, .conditional, silent[0].finding)
        XCTAssertTrue(silent[0].finding.contains("Independent"), silent[0].finding)
        XCTAssertEqual(silent[1].verdict, .wrong, silent[1].finding)
    }

    /// The snapshots have the size of the state that is their mean, so not finding their size in the paper is no condition.
    func testAStatedMeanGivesTheSize() async throws {
        let given = Self.shapes.filter { !$0.contains("hat") } + Self.means
        let guessed = Self.shapes.filter { $0.contains("hat") }
        let steps: [(String, String?)] = [Self.step1, (Self.step1.1, #"Tr[capO . KroneckerProduct[\[Rho], \[Rho]]]"#),
                                          (Self.step1.0, #"2 Tr[capO . KroneckerProduct[\[Rho], \[Rho]]]"#)]
        let results = try await check(steps, given: given + [Self.apart], inferred: guessed, definitions: [("d", "2^n")])
        XCTAssertEqual(results.map(\.verdict), [.verified, .verified, .wrong], "\(results.map(\.finding))")
        let dependent = try await check([Self.step1], given: given, inferred: guessed, definitions: [("d", "2^n")])
        XCTAssertEqual(dependent[0].verdict, .conditional, dependent[0].finding)
        // Only the size carries over: complex matrices can have a real mean.
        let real = try await check([("Expectation[x . ConjugateTranspose[x]]", "Expectation[x . Transpose[x]]")], given: ["Element[r, Matrices[{d, d}, Reals]]", "Expectation[x] == r"])
        XCTAssertNotEqual(real[0].verdict, .verified, real[0].finding)
        XCTAssertNotEqual(real[0].verdict, .numeric, real[0].finding)
    }

    func testScalarAverages() async throws {
        let results = try await check([
            ("Expectation[(x - Expectation[x])^2]", "Expectation[x^2] - Expectation[x]^2"),
            ("Expectation[(x - Expectation[x])^2]", "Expectation[x^2] + Expectation[x]^2"),
            ("Expectation[x^2]", "Expectation[x]^2"),
            ("Expectation[Exp[x] y^2]", "Expectation[Exp[x]] Expectation[y^2]"),
            ("Expectation[Exp[x]]", "Exp[Expectation[x]]"),
            ("Expectation[x^2] >= Expectation[x]^2", nil),
            ("Expectation[x^2] <= Expectation[x]^2", nil),
        ], given: ["Element[x | y, Reals]", "Independent[x, y]"])
        XCTAssertEqual(results.map(\.verdict), [.verified, .wrong, .wrong, .verified, .wrong, .numeric, .wrong], "\(results.map(\.finding))")
    }

    func testIndependenceIsTakenExactlyAsStated() async throws {
        let triple: [(String, String?)] = [("Expectation[x y z]", "Expectation[x] Expectation[y] Expectation[z]")]
        let real = "Element[x | y | z, Reals]"
        let together = try await check(triple, given: [real, "Independent[x, y, z]"])
        XCTAssertEqual(together[0].verdict, .verified, together[0].finding)
        let pairs = try await check(triple, given: [real, "Independent[x, y]", "Independent[y, z]", "Independent[x, z]"])
        XCTAssertEqual(pairs[0].verdict, .unchecked, "Independent two by two does not suffice: \(pairs[0].finding)")
        let grouped = try await check(triple + [("Expectation[x y z]", "Expectation[x y] Expectation[z]")], given: [real, "Independent[{x, y}, z]"])
        XCTAssertEqual(grouped.map(\.verdict), [.conditional, .verified], "\(grouped.map(\.finding))")
    }

    func testMeansThatCannotHoldTogetherProveNothing() async throws {
        let result = try await check([("Expectation[x]", "1")], given: ["Element[x, Reals]", "Expectation[x] == 1", "Expectation[x] == 2"])[0]
        XCTAssertEqual(result.verdict, .conditional, result.finding)
    }

    func testAnAverageOfNothingRandomIsNotChecked() async throws {
        let result = try await check([("Expectation[Tr[a . b]]", "Tr[a . b]")], given: ["Element[a | b, Matrices[{d, d}, Complexes]]"])[0]
        XCTAssertEqual(result.verdict, .unchecked, result.finding)
        XCTAssertTrue(result.finding.contains("random"), result.finding)
    }

    func testStatedTracesAreKeptInTrials() async throws {
        let results = try await check([("Tr[r]^2", "1"), ("Tr[KroneckerProduct[r, r]]", "1"), ("Tr[r . r]", "1"), ("Tr[r . r] <= 1", nil)],
                                      given: ["Element[r, Matrices[{d, d}, Complexes]] && PositiveSemidefiniteMatrixQ[r] && Tr[r] == 1"])
        XCTAssertEqual(results.map(\.verdict), [.numeric, .numeric, .wrong, .numeric], "\(results.map(\.finding))")
    }

    func testSizesMadeFromOtherSizes() async throws {
        let given = ["Element[n, Integers] && n > 0", "Element[a1 | a2 | b1 | b2, Matrices[{2^n, 2^n}, Complexes]]", "Element[capO, Matrices[{4^n, 4^n}, Complexes]]", "0 < p < 1"]
        let results = try await check([
            ("p Tr[capO . KroneckerProduct[a1, b1]] + (1 - p) Tr[capO . KroneckerProduct[a2, b1]]", "Tr[capO . KroneckerProduct[p a1 + (1 - p) a2, b1]]"),
            ("p Tr[capO . KroneckerProduct[a1, b1]] + (1 - p) Tr[capO . KroneckerProduct[a2, b2]]", "Tr[capO . KroneckerProduct[p a1 + (1 - p) a2, p b1 + (1 - p) b2]]"),
            ("Tr[IdentityMatrix[2^n] + 0 a1]", "2 n"),
        ], given: given)
        XCTAssertEqual(results.map(\.verdict), [.verified, .wrong, .wrong], "\(results.map(\.finding))")
    }
}
