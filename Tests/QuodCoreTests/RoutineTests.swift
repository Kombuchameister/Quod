import XCTest
@testable import QuodCore

/// Which assumptions a result may take as given without being Conditional, and what counts as found in the selection.
final class RoutineTests: XCTestCase {
    private let passes: Set<Verdict> = [.verified, .numeric, .byDefinition, .approximate]

    private func item(_ code: String, kind: ContextItem.Kind = .domain, symbol: String = "", found: Bool = false) -> ContextItem {
        ContextItem(id: code, kind: kind, latex: code, symbol: symbol, wolfram: code, grounding: found ? .paper(page: 1) : .notFound)
    }

    private func routine(_ code: String, step: (String, String), others: [ContextItem] = []) -> Routine? {
        Routine.items(in: others + [item(code)], for: [PlannedStep(id: 1, left: step.0, right: step.1)])[code]
    }

    func testRoutineIsToldFromTheForm() {
        let step = ("Sum[a[i]/(2 J) + b/c^2 + d (1 - p)^-1, {i, 1, n}]", "Tr[IdentityMatrix[m]] + q/(r - s)")
        for code in ["Element[x, Reals]", "Element[{h, J, \\[Kappa]}, Reals]", "Element[h | Subscript[k, 0], Reals]", "Element[k, Integers]",
                     "Element[n, Integers] && n > 0", "n >= 1", "0 < m", "Element[m, PositiveIntegers]", "J != 0", "c != 0", "0 != 1 - p",
                     "r - s != 0", "Unequal[J, 0]", "Expectation[Abs[A]^2] < Infinity", "Variance[A] < Infinity"] {
            XCTAssertNotNil(routine(code, step: step), code)
        }
        for code in ["x > 0", "x >= 0", "0 < x < 1/2", "k > 0", "Element[k, Integers] && k > 0", "n > 1", "Element[x, PositiveReals]",
                     "Element[x, Reals] && x > 0", "Element[p[x], Reals]", "x == y", "f[x] == x^2", "Independent[x, y]", "RandomQuantity[x]",
                     "q != 0", "s != 0", "a[i] != 1", "Element[A, Matrices[{n, n}, Reals]]", "Integrate[f[x], x] < Infinity", "Element[x, Reals] || x > 0"] {
            XCTAssertNil(routine(code, step: step), code)
        }
        // A name that stands for something is not free to be taken as real.
        XCTAssertNil(routine("Element[e, Reals]", step: ("e", "Sqrt[w]"), others: [item("Sqrt[w]", kind: .definition, symbol: "e")]))
        // What is divided by inside a definition that the step uses is divided by in the step.
        XCTAssertNotNil(routine("J != 0", step: ("e", "2"), others: [item("h/J", kind: .definition, symbol: "e", found: true)]))
    }

    func testTheSentenceNamesWhatWasTaken() {
        func made(_ codes: [String]) -> String {
            Routine.sentence(codes.compactMap { routine($0, step: ("Sum[a, {i, 1, n}]/J", "1")) })
        }
        XCTAssertEqual(made(["Element[A, Reals]"]), "Taking $A$ as real, which the paper does not state.")
        XCTAssertEqual(made(["Element[{h, \\[Kappa]}, Reals]", "Element[n, Integers] && n > 0", "J != 0"]),
                       "Taking $h$ and $\\kappa$ as real, $n$ as a positive integer and $J$ as not zero, which the paper does not state.")
        let divided = routine("Subscript[k, \"b\"] T != 0", step: ("1/(Subscript[k, \"b\"] T)", "1"))
        XCTAssertEqual(Routine.sentence([divided].compactMap { $0 }), "Taking $k_{b} T$ as not zero, which the paper does not state.")
        XCTAssertEqual(made(["Expectation[Abs[A]^2] < Infinity"]),
                       "Taking $\\mathbb{E}\\left[\\left|A\\right|^{2}\\right]$ as finite, which the paper does not state.")
    }

    // MARK: Routine assumptions with the engines

    /// One step with the context as a paper that states `given` and a model that added `added`.
    private func check(_ step: PlannedStep, given: [ContextItem] = [], added: [ContextItem], sympy: Bool) async throws -> StepResult {
        if !sympy { try XCTSkipIf(WolframRunner.kernels.isEmpty, "No Wolfram kernel") }
        return try await sympy ? Checker.run(steps: [step], context: given + added, missing: [], with: SymPyRunner()).results[0]
            : Checker.run(steps: [step], context: given + added, missing: [], with: WolframRunner()).results[0]
    }

    private func checkRoutine(sympy: Bool) async throws {
        let cases: [(PlannedStep, [String], String)] = [
            (PlannedStep(id: 1, left: "Abs[z]^2", right: "z^2", uses: ["Element[z, Reals]"]), ["Element[z, Reals]"], "$z$ as real"),
            (PlannedStep(id: 1, left: "Cos[2 Pi k]", right: "1"), ["Element[k, Integers]"], "$k$ as an integer"),
            (PlannedStep(id: 1, left: "Sum[2 i - 1, {i, 1, n}]", right: "n^2"), ["Element[n, Integers] && n > 0"], "$n$ as a positive integer"),
            (PlannedStep(id: 1, left: "(x/J) J", right: "x"), ["J != 0"], "$J$ as not zero"),
        ]
        for (step, added, words) in cases {
            let result = try await check(step, added: added.map { item($0) }, sympy: sympy)
            XCTAssertTrue(passes.contains(result.verdict), "\(added): \(result.verdict) \(result.finding)")
            if result.verdict != .byDefinition {
                XCTAssertTrue(result.finding.hasSuffix("Taking \(words), which the paper does not state."), "\(added): \(result.finding)")
            }
        }
    }

    func testRoutineAssumptionsAreTakenAndNamed() async throws { try await checkRoutine(sympy: false) }
    func testSymPyTakesAndNamesRoutineAssumptions() async throws { try await checkRoutine(sympy: true) }

    func testAFiniteMomentIsRoutine() async throws {
        let claim = "Probability[Abs[A - Expectation[A]] >= \\[Epsilon]] <= Variance[A]/\\[Epsilon]^2"
        let result = try await check(PlannedStep(id: 1, left: "", right: "", claim: claim),
                                     given: [item("RandomQuantity[A]", found: true), item("\\[Epsilon] > 0", found: true)],
                                     added: [item("Element[A, Reals]"), item("Expectation[Abs[A]^2] < Infinity")], sympy: false)
        XCTAssertTrue(passes.contains(result.verdict), result.finding)
        XCTAssertTrue(result.finding.contains("$A$ as real") && result.finding.contains("as finite"), result.finding)
    }

    private func checkNotRoutine(sympy: Bool) async throws {
        var cases: [(PlannedStep, [ContextItem], [ContextItem])] = [
            (PlannedStep(id: 1, left: "Sqrt[x^2]", right: "x"), [], [item("x > 0")]),
            (PlannedStep(id: 1, left: "Sqrt[x^2] + Sqrt[(1 - x)^2]", right: "1"), [], [item("0 < x < 1")]),
            (PlannedStep(id: 1, left: "a + 1", right: "b + 1"), [], [item("a == b", kind: .relation)]),
            (PlannedStep(id: 1, left: "f + 1", right: "w^2 + 1"), [], [item("w^2", kind: .definition, symbol: "f")]),
        ]
        var rooted = PlannedStep(id: 1, left: "y", right: "Sqrt[c]")
        rooted.equations = ["y^2 == c"]
        cases.append((rooted, [item("y^2 == c", kind: .relation, found: true), item("c > 0", found: true)], [item("y > 0")]))
        for (step, given, added) in cases {
            let result = try await check(step, given: given, added: added, sympy: sympy)
            XCTAssertEqual(result.verdict, .conditional, "\(added.map(\.wolfram)): \(result.finding)")
            XCTAssertFalse(result.finding.contains("Taking "), result.finding)
        }
    }

    func testOtherAssumptionsStayConditional() async throws { try await checkNotRoutine(sympy: false) }
    func testSymPyLeavesOtherAssumptionsConditional() async throws { try await checkNotRoutine(sympy: true) }

    func testIndependenceIsNotRoutine() async throws {
        let step = PlannedStep(id: 1, left: "Expectation[x y]", right: "Expectation[x] Expectation[y]")
        let result = try await check(step, added: [item("Independent[x, y]")], sympy: false)
        XCTAssertEqual(result.verdict, .conditional, result.finding)
    }

    // MARK: Equations in the selection

    private func plan(_ relation: String, source: String = "selection", quote: String = "", left: String, right: String, claim: String = "") throws -> Plan {
        let entry: [String: String] = ["id": "s", "kind": "relation", "latex": "", "symbol_wl": "", "wolfram": relation, "source": source, "quote": quote]
        let answer: [String: Any] = ["context": [entry], "steps": [["left_wl": left, "right_wl": right, "claim_wl": claim]]]
        return Planner.plan(from: try JSONValue.parse(JSONSerialization.data(withJSONObject: answer)), model: "test", paper: nil, page: nil, screen: "")
    }

    func testWhatTheSelectionSaysNeedsNoQuote() throws {
        XCTAssertEqual(try plan("a == 2 b", left: "a + 1", right: "2 b + 1").context[0].grounding, .screen)
        XCTAssertEqual(try plan("a == 2 b", source: "paper", left: "a + 1", right: "2 b + 1").context[0].grounding, .notFound)
        XCTAssertEqual(try plan("a == 2 b", quote: "words that are not there", left: "a + 1", right: "2 b + 1").context[0].grounding, .notFound)
    }

    /// A step that is solved with, or assumes, what the selection states and nothing else does.
    private func checkSelection(_ claim: (String, String), _ stated: [String], solved: Bool, others: [ContextItem] = [], sympy: Bool) async throws -> StepResult {
        let items = stated.enumerated().map { ContextItem(id: "s\($0)", kind: .relation, latex: $1, wolfram: $1, grounding: .screen) }
        var step = PlannedStep(id: 1, left: claim.0, right: claim.1, uses: items.map(\.id))
        if solved { step.equations = items.map(\.id) }
        return try await check(step, given: others.filter(\.grounding.isGrounded), added: others.filter { !$0.grounding.isGrounded } + items, sympy: sympy)
    }

    /// False claims, each handed to its own step in another form.
    private func checkOwnClaim(sympy: Bool) async throws {
        let w = ContextItem(id: "w", kind: .definition, latex: "w", symbol: "w", wolfram: "a + 1", grounding: .paper(page: 1))
        let forms: [(String, (String, String), String, [ContextItem])] = [
            ("as it stands", ("a", "2 b"), "a == 2 b", []),
            ("rearranged", ("a", "2 b"), "b == a/2", []),
            ("scaled", ("a", "2 b"), "3 a == 6 b", []),
            ("sides swapped", ("a", "2 b"), "2 b == a", []),
            ("terms moved across", ("a + c", "b + d"), "a - b == d - c", []),
            ("definition put in", ("w", "2 b"), "a + 1 == 2 b", [w]),
            ("exponential of both sides", ("a", "2 b"), "Exp[a] == Exp[2 b]", []),
            ("cube of both sides", ("a", "2 b"), "a^3 == 8 b^3", []),
            ("function taken off both sides", ("Exp[a]", "Exp[2 b]"), "a == 2 b", []),
            ("split into bounds", ("x", "0"), "x >= 0 && x <= 0", []),
            ("part of a chain", ("a", "c"), "a == c == d", []),
        ]
        for (form, claim, stated, others) in forms {
            for solved in stated.contains(">") ? [false] : [true, false] {
                let result = try await checkSelection(claim, [stated], solved: solved, others: others, sympy: sympy)
                XCTAssertFalse(passes.contains(result.verdict), "\(form)\(solved ? ", as an equation" : ""): \(result.verdict) \(result.finding)")
            }
        }
        let bound = try plan("a - 1 > 0", left: "", right: "", claim: "a > 1")
        let result = try await check(bound.steps[0], added: bound.context, sympy: sympy)
        XCTAssertFalse(passes.contains(result.verdict), "an inequality moved across: \(result.finding)")
        // Two that give the claim only together.
        for solved in [true, false] {
            let split = try await checkSelection(("a", "c"), ["a == t", "t == c"], solved: solved, sympy: sympy)
            XCTAssertFalse(passes.contains(split.verdict), "split in two: \(split.finding)")
        }
    }

    /// Equations that say something other than the claim.
    private func checkOtherEquation(sympy: Bool) async throws {
        for (claim, stated) in [(("a^2", "4 b^2"), "a == 2 b"), (("x^2 + 1", "10"), "x == 3"), (("F h", "m g h"), "F == m g"),
                                (("p^2/(2 m)", "m v^2/2"), "p == m v")] {
            let result = try await checkSelection(claim, [stated], solved: false, sympy: sympy)
            XCTAssertTrue(passes.contains(result.verdict), "\(stated) for \(claim): \(result.verdict) \(result.finding)")
        }
        // One that another step takes as its claim still serves the rest.
        let item = ContextItem(id: "s", kind: .relation, latex: "a = 2b", wolfram: "a == 2 b", grounding: .screen)
        let steps = [PlannedStep(id: 1, left: "a", right: "2 b", uses: ["s"]), PlannedStep(id: 2, left: "a^2", right: "4 b^2", uses: ["s"])]
        if !sympy { try XCTSkipIf(WolframRunner.kernels.isEmpty, "No Wolfram kernel") }
        let results = try await sympy ? Checker.run(steps: steps, context: [item], missing: [], with: SymPyRunner()).results
            : Checker.run(steps: steps, context: [item], missing: [], with: WolframRunner()).results
        XCTAssertEqual(results[0].verdict, .conditional, results[0].finding)
        XCTAssertTrue(results[0].finding.contains("only your selection states"), results[0].finding)
        XCTAssertTrue(passes.contains(results[1].verdict), results[1].finding)
        // A step that holds without the equation is not held back by naming it.
        let identity = try await checkSelection(("(a + 1)^2", "a^2 + 2 a + 1"), ["a == 2 b"], solved: !sympy, sympy: sympy)
        XCTAssertTrue(passes.contains(identity.verdict), identity.finding)
    }

    /// The claim handed over as a definition of one of its names, or as a claim about a function.
    private func checkOwnDefinition(sympy: Bool) async throws {
        let defined = ContextItem(id: "d", kind: .definition, latex: "a = 2b", symbol: "a", wolfram: "2 b", grounding: .screen)
        // The squares say less than the definition does, so it may show them.
        for (claim, shows) in [(("a", "2 b"), false), (("3 a", "6 b"), false), (("a^2", "4 b^2"), true)] {
            let result = try await check(PlannedStep(id: 1, left: claim.0, right: claim.1, uses: ["d"]), added: [defined], sympy: sympy)
            XCTAssertEqual(passes.contains(result.verdict), shows, "\(claim): \(result.verdict) \(result.finding)")
        }
        // Constant f would make the claim true at x = 0 alone, which says nothing about a claim for every x.
        let derivative = try await checkSelection(("D[f[x], x]", "2 x"), ["f[x] == x^2"], solved: false, sympy: sympy)
        XCTAssertFalse(passes.contains(derivative.verdict), derivative.finding)
        // A definition that the claim says more than still serves.
        let used = ContextItem(id: "d", kind: .definition, latex: "u = x + y", symbol: "u", wolfram: "x + y", grounding: .screen)
        let result = try await check(PlannedStep(id: 1, left: "u^2", right: "x^2 + 2 x y + y^2", uses: ["d"]), added: [used], sympy: sympy)
        XCTAssertTrue(passes.contains(result.verdict), "\(result.verdict) \(result.finding)")
    }

    /// The claim written as a ratio, a root or an inverse function, which has no value or another one where the claim also holds.
    private func checkDisguised(sympy: Bool) async throws {
        let cases: [((String, String), String)] = [
            (("a", "2 b"), "a/b == 2"), (("p", "2 q"), "1/p == 1/(2 q)"), (("x", "3 y"), "Log[x] == Log[3] + Log[y]"),
            (("a", "2 b"), "a b/b^2 == 2"), (("x", "2 y"), "(x - 2 y)/(y - 1) == 0"), (("x", "2 y"), "x/(y - 1) == 2 y/(y - 1)"),
            (("a", "b^2"), "Sqrt[a] == b"), (("x", "y"), "Sqrt[x] == Sqrt[y]"), (("v^2", "2 g h"), "v == Sqrt[2 g h]"),
            (("x", "Tan[y]"), "ArcTan[x] == y"), (("x", "Sin[y]"), "ArcSin[x] == y"), (("x", "Cos[y]"), "ArcCos[x] == y"),
            (("Sin[x]", "2 Cos[x]"), "Tan[x] == 2"), (("Sin[x]", "2 Cos[x]"), "Sin[x]/Cos[x] == 2"), (("a", "2 b"), "Exp[a]/Exp[2 b] == 1"),
        ]
        for (claim, stated) in cases {
            for solved in [true, false] {
                let result = try await checkSelection(claim, [stated], solved: solved, sympy: sympy)
                XCTAssertFalse(passes.contains(result.verdict), "\(stated) for \(claim)\(solved ? ", as an equation" : ""): \(result.verdict) \(result.finding)")
            }
        }
        // A ratio that says more than the claim does still serves.
        // SymPy can't test a claim under a ratio that it can't solve for a name.
        for (claim, stated) in [(("x^2", "4"), "x == 2")] + (sympy ? [] : [(("a^2", "4 b^2"), "a/b == 2")]) {
            let result = try await checkSelection(claim, [stated], solved: false, sympy: sympy)
            XCTAssertTrue(passes.contains(result.verdict), "\(stated) for \(claim): \(result.verdict) \(result.finding)")
        }
    }

    func testARatioOrRootOfTheClaimDoesNotProveIt() async throws { try await checkDisguised(sympy: false) }
    func testSymPyDoesNotProveAClaimFromItsRatioOrRoot() async throws { try await checkDisguised(sympy: true) }

    func testASelectionDefinitionDoesNotProveItself() async throws { try await checkOwnDefinition(sympy: false) }
    func testSymPyDoesNotProveASelectionDefinitionByItself() async throws { try await checkOwnDefinition(sympy: true) }

    func testWhatOnlyTheSelectionStatesIsToldApart() {
        func item(_ code: String, quote: String = "") -> ContextItem {
            ContextItem(id: "c", kind: .relation, latex: code, wolfram: code, quote: quote, grounding: .screen)
        }
        XCTAssertEqual(Premise.split(item("Element[n, Integers] && n > 0"), claims: ["(a) == (b)"]).stated, ["n > 0"])
        XCTAssertEqual(Premise.split(item("Element[x, Reals]"), claims: ["(a) == (b)"]).stated, [])
        XCTAssertEqual(Premise.split(item("Element[x, Reals]"), claims: ["Element[x, Reals]"]).stated, ["Element[x, Reals]"])
        XCTAssertEqual(Premise.split(item("a == b == c"), claims: []).stated, ["a == b", "a == c", "b == c"])
        XCTAssertEqual(Premise.split(item("a == b", quote: "where a = b"), claims: []).stated, [])
    }

    /// What a step claims is not taken as routine.
    func testAClaimIsNotTakenAsRoutine() {
        for claim in ["x != 0", "Element[a, Reals]"] {
            XCTAssertEqual(Routine.items(in: [item(claim)], for: [PlannedStep(id: 1, left: "", right: "", claim: claim)]), [:], claim)
        }
    }

    func testASelectionStatementDoesNotProveItself() async throws { try await checkOwnClaim(sympy: false) }
    func testSymPyDoesNotProveASelectionStatementByItself() async throws { try await checkOwnClaim(sympy: true) }
    func testAnotherSelectionEquationIsUsed() async throws { try await checkOtherEquation(sympy: false) }
    func testSymPyUsesAnotherSelectionEquation() async throws { try await checkOtherEquation(sympy: true) }
}
