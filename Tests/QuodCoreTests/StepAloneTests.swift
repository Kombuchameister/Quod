import XCTest
@testable import QuodCore

/// What goes wrong in one step, or takes too long, costs only that step.
final class StepAloneTests: XCTestCase {
    private let sane: [(String, String, Set<Verdict>)] = [("w + w", "2 w", [.verified]), ("w + w", "3 w", [.wrong])]

    private func table(_ given: [String], _ steps: [(String, String, Set<Verdict>)], sympy: Bool) async throws {
        try await StepTable(given: given, steps: [sane[0]] + steps + [sane[1]]).check(sympy: sympy)
    }

    /// Letters that the checker's own loops use, and matrices, functions and sums that made Wolfram call itself without end.
    func testNamesOfTheCheckerAreFreeForThePaper() async throws {
        try await table(["Element[a, Reals]"], [
            ("Integrate[DiracDelta[x - a] f[x], {x, -Infinity, Infinity}]", "f[a]", [.verified]),
            ("Integrate[DiracDelta[x - a] f[x], {x, -Infinity, Infinity}]", "f[-a]", StepTable.notPassed),
        ], sympy: false)
        try await table([], [
            ("Sum[g[a, b] g[b, c], {b, 1, 4}]", "Sum[g[b, c] g[a, b], {b, 1, 4}]", [.verified]),
            ("Sum[g[a, b] g[b, c], {b, 1, 4}]", "2 Sum[g[b, c] g[a, b], {b, 1, 4}]", StepTable.notPassed),
        ], sympy: false)
        for name in ["part", "entry", "step", "value"] {
            try await table(["Element[\(name), Matrices[{n, n}, Reals]]"], [
                ("Transpose[\(name) . \(name)]", "Transpose[\(name)] . Transpose[\(name)]", [.verified, .numeric]),
                ("Tr[\(name) . \(name)]", "Tr[\(name)]^2", [.wrong]),
            ], sympy: false)
        }
    }

    private func checkSumAssumption(sympy: Bool) async throws {
        try await table(["Sum[f[i], {i, 1, n}] == 1", "n > 0"], [
            ("2 Sum[f[i], {i, 1, n}]", "2", sympy ? StepTable.passes.union(StepTable.open) : [.verified]),
            ("2 Sum[f[i], {i, 1, n}]", "3", StepTable.notPassed),
            ("Sum[f[i], {i, 1, n}]", "1", [.byDefinition]),
        ], sympy: sympy)
    }

    func testAnAssumptionAboutASumOfAnUnknownFunction() async throws { try await checkSumAssumption(sympy: false) }
    func testSymPyReadsAnAssumptionAboutASum() async throws { try await checkSumAssumption(sympy: true) }

    private func checkGaussians(sympy: Bool) async throws {
        let density = "Exp[-(x - a)^2/(2 s^2)]/(Sqrt[2 Pi] s)"
        let ratio = "Log[(Exp[-(x - a)^2/(2 s^2)]/s)/(Exp[-(x - b)^2/(2 t^2)]/t)]"
        let left = sympy ? "Integrate[\(density) \(ratio), {x, -Infinity, Infinity}]" : "Expectation[\(ratio)]"
        let open = StepTable.open
        try await table(["s > 0", "t > 0", "Element[a | b, Reals]"] + (sympy ? [] : ["RandomQuantity[x, \(density)]"]), [
            (left, "Log[t/s] + (s^2 + (a - b)^2)/(2 t^2) - 1/2", StepTable.passes.union(open)),
            (left, "Log[s/t] + (s^2 + (a - b)^2)/(2 t^2) - 1/2", StepTable.notPassed),
        ], sympy: sympy)
    }

    func testDivergenceOfTwoGaussiansLeavesTimeForTheOtherSteps() async throws { try await checkGaussians(sympy: false) }
    func testSymPyLeavesTimeForTheOtherSteps() async throws { try await checkGaussians(sympy: true) }

    func testSymPyReadsWhatUsedToBreakTheWholeCheck() async throws {
        try await table(["Element[a | b, Reals]"], [
            ("Integrate[a x, x]", "a x^2/2", [.verified]), ("Integrate[a x, x]", "a x^2/3", [.wrong]),
            ("Sqrt[a^2 b^2]", "Abs[a b]", [.verified, .numeric]), ("Sqrt[a^2]", "a", [.conditional]), ("Sqrt[a^2]", "2 a", [.wrong]),
            ("SeriesCoefficient[Exp[x], {x, 0, 3}]", "1/6", [.verified]), ("SeriesCoefficient[Exp[x], {x, 0, 3}]", "1/3", [.wrong]),
            ("Signature[{2, 1, 3}]", "-1", [.verified]), ("Signature[{2, 1, 3}]", "1", [.wrong]),
            ("Grad[x^2 y, {x, y}]", "{2 x y, x^2}", [.verified]), ("Grad[x^2 y, {x, y}]", "{2 x y, x}", [.wrong]),
        ], sympy: true)
        // The first range is the outer one.
        try await table([], [
            ("Integrate[x y, {x, 0, 1}, {y, 0, x}]", "1/8", [.verified, .numeric]), ("Integrate[x y, {x, 0, 1}, {y, 0, x}]", "1/4", [.wrong]),
            ("Sum[i j, {i, 1, 3}, {j, 1, i}]", "25", [.verified, .numeric]), ("Sum[i j, {i, 1, 3}, {j, 1, i}]", "36", [.wrong]),
        ], sympy: true)
        try await table(["Element[A, Matrices[{n, n}, Reals]]"], [
            ("Tr[A]", "Sum[A[[i, i]], {i, 1, n}]", StepTable.passes.union(StepTable.open)),
            ("Tr[A]", "2 Sum[A[[i, i]], {i, 1, n}]", StepTable.notPassed),
        ], sympy: true)
    }

    /// They have no value at a complex number, and away from its point a delta function is 0 whatever stands in front of it.
    func testSymPyStepsAndDeltaFunctions() async throws {
        let passesOrOpen = StepTable.passes.union(StepTable.open)
        try await table([], [
            ("D[HeavisideTheta[x], x]", "DiracDelta[x]", passesOrOpen), ("D[HeavisideTheta[x], x]", "2 DiracDelta[x]", StepTable.notPassed),
            ("DiracDelta[2 x]", "DiracDelta[x]/2", passesOrOpen), ("DiracDelta[2 x]", "DiracDelta[x]/3", StepTable.notPassed),
            ("HeavisideTheta[x] + HeavisideTheta[-x]", "1", passesOrOpen), ("HeavisideTheta[x] + HeavisideTheta[-x]", "2", StepTable.notPassed),
            ("Piecewise[{{x, x > 0}}, 0]", "(x + Abs[x])/2", passesOrOpen), ("Piecewise[{{x, x > 0}}, 0]", "Abs[x]", StepTable.notPassed),
        ], sympy: true)
    }

    func testAStepThatCannotBeReadCostsOnlyItself() async throws {
        let results = try await StepTable(steps: [sane[0], ("Sin[x", "1", StepTable.open), sane[1]]).check(sympy: true)
        XCTAssertNil(results[0].refusal)
        XCTAssertNotNil(results[1].refusal)
        XCTAssertTrue(results[1].finding.contains("could not work with this step"), results[1].finding)
    }

    /// The model is asked once to write unreadable code properly. What was checked at first is kept unless that did better.
    func testASecondTryNeverCostsTheFirst() async throws {
        let engine = Engine()
        func plan(_ id: Int) -> Plan { Plan(latex: [], context: [], steps: [PlannedStep(id: id, left: "x", right: "x")], missing: [], model: "") }
        func checked(_ refusals: [String?]) -> Engine.Checked {
            let results = refusals.enumerated().map { index, refusal -> StepResult in
                var result = StepResult(step: PlannedStep(id: index, left: "x", right: "x"), verdict: refusal == nil ? .verified : .unchecked, finding: "")
                result.refusal = refusal
                return result
            }
            return (results, "", [:], "", .sympy)
        }
        var asked = 0
        func outcome(_ first: [String?]?, _ second: [String?]?) async throws -> Int {
            try await engine.checked(plan(1), again: { _ in asked += 1; return plan(2) }, run: { plan in
                guard let refusals = plan.steps[0].id == 1 ? first : second else { throw WolframRefusal(message: "whole", fromSymPy: true) }
                return checked(refusals)
            }).plan.steps[0].id
        }
        var chosen = try await outcome([nil, nil], [nil, nil]); XCTAssertEqual(chosen, 1); XCTAssertEqual(asked, 0)
        chosen = try await outcome([nil, "bad"], [nil, nil]); XCTAssertEqual(chosen, 2)
        chosen = try await outcome([nil, "bad"], [nil, "worse"]); XCTAssertEqual(chosen, 1)
        chosen = try await outcome([nil, "bad"], nil); XCTAssertEqual(chosen, 1)
        chosen = try await outcome(nil, [nil]); XCTAssertEqual(chosen, 2); XCTAssertEqual(asked, 4)
        do { _ = try await outcome(nil, nil); XCTFail("Both tries failed") } catch is WolframRefusal {}
    }

    /// A step that was shown to be wrong is still in the report after a second try, whatever that leaves out or writes otherwise.
    func testASecondTryAccountsForEveryStep() async throws {
        typealias Said = (left: String, right: String, verdict: Verdict)
        func plan(_ steps: [Said], _ equation: String? = nil) -> (plan: Plan, results: [StepResult]) {
            let planned = steps.enumerated().map { index, said -> PlannedStep in
                var step = PlannedStep(id: index + 1, left: said.left, right: said.right)
                if equation != nil { step.equations = ["e"] }
                return step
            }
            let context = equation.map { [ContextItem(id: "e", kind: .relation, latex: "", wolfram: $0, grounding: .screen)] } ?? []
            let results = zip(planned, steps).map { step, said -> StepResult in
                var result = StepResult(step: step, verdict: said.verdict, finding: "")
                if said.left.contains("Sin[x") && !said.left.contains("]") { result.refusal = "It could not be read." }
                return result
            }
            return (Plan(latex: [], context: context, steps: planned, missing: [], model: ""), results)
        }
        func verdicts(_ first: (plan: Plan, results: [StepResult]), _ second: (plan: Plan, results: [StepResult])) async throws -> (all: [Verdict], overall: Verdict) {
            var tries = 0
            let chosen = try await Engine().checked(first.plan, again: { _ in second.plan }, run: { _ in
                tries += 1
                return (tries == 1 ? first.results : second.results, "", [:], "", .sympy)
            })
            XCTAssertEqual(chosen.plan.steps.count, chosen.checked.results.count)
            let report = Report(plan: chosen.plan, results: chosen.checked.results, script: "", limits: [], kernel: "", seconds: 0)
            return (chosen.checked.results.map(\.verdict), report.overall)
        }
        let unread: Said = ("Sin[x", "1 x", .unchecked), read: Said = ("Sin[x]", "1 x", .verified), wrong: Said = ("1", "2", .wrong), right: Said = ("w + w", "2 w", .verified)
        let first = plan([unread, wrong, right])
        // Repaired, in any order and spacing.
        for second in [[read, wrong, right], [right, read, wrong], [read, wrong, ("w+w", "2  w", .numeric)], [("1 x", "Sin[x]", .verified), wrong, right]] as [[Said]] {
            let got = try await verdicts(first, plan(second))
            XCTAssertEqual(Set(got.all).contains(.unchecked), false, "\(second)")
            XCTAssertEqual(got.overall, .wrong)
        }
        // Left out, replaced, turned round, or suddenly passing; and the unread step gone or another one in its place.
        for second in [[read], [read, right], [read, ("1", "1", .verified), right], [read, ("2", "3", .wrong), right], [read, ("1", "2", .verified), right], [read, read, right],
                       [wrong, right], [wrong, right, right], [("a", "a", .verified), wrong, right]] as [[Said]] {
            let got = try await verdicts(first, plan(second))
            XCTAssertEqual(got.all, [.unchecked, .wrong, .verified], "\(second)")
            XCTAssertEqual(got.overall, .wrong)
        }
        // The same words with another equation are another claim.
        let solved: Said = ("y", "2 x", .wrong)
        var got = try await verdicts(plan([unread, solved], "y == x"), plan([read, solved], "y  ==  x"))
        XCTAssertEqual(got.all, [.verified, .wrong])
        got = try await verdicts(plan([unread, solved], "y == x"), plan([read, solved], "y == 3 x"))
        XCTAssertEqual(got.all, [.unchecked, .wrong])
        XCTAssertEqual(Engine.leftOut(first.plan, plan([read]).plan).count, 1)
        XCTAssertEqual(Engine.leftOut(first.plan, first.plan), [])
    }
}
