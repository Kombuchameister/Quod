import XCTest
@testable import QuodCore

/// What was not found, or is known to be false, is not made a fact by the way it is written down.
final class EstablishedTests: XCTestCase {
    private func run(_ steps: [PlannedStep], _ context: [ContextItem], sympy: Bool) async throws -> [StepResult] {
        if !sympy { try XCTSkipIf(WolframRunner.kernels.isEmpty, "No Wolfram kernel") }
        return try await sympy ? Checker.run(steps: steps, context: context, missing: [], with: SymPyRunner()).results
            : Checker.run(steps: steps, context: context, missing: [], with: WolframRunner()).results
    }

    /// Two assumptions that the paper does not state, under these ids. Nil leaves the id to Quod.
    private func plan(_ items: [(id: String?, code: String)], uses: [String]) throws -> Plan {
        let context = items.map { item in
            (item.id.map { "{\"id\":\"\($0)\"," } ?? "{") + "\"kind\":\"domain\",\"latex\":\"\(item.code)\",\"wolfram\":\"\(item.code)\",\"source\":\"inferred\"}"
        }
        let used = uses.map { "\"\($0)\"" }.joined(separator: ",")
        let answer = "{\"context\":[\(context.joined(separator: ","))],\"steps\":[{\"left_wl\":\"Sqrt[x^2]\",\"right_wl\":\"x\",\"uses\":[\(used)]},{\"left_wl\":\"Sqrt[x^2]\",\"right_wl\":\"2 x\",\"uses\":[\(used)]}]}"
        return Planner.plan(from: try JSONValue.parse(Data(answer.utf8)), model: "", paper: nil, page: nil, screen: "")
    }

    private func checkSharedIds(sympy: Bool) async throws {
        let (real, positive) = ("Element[x, Reals]", "x > 0")
        for (items, uses) in [([("a", real), ("a", positive)], ["a"]), ([("a", positive), ("a", real)], ["a"]), ([("a", real), ("b", positive)], ["a", "b"]),
                              ([("c2", real), (nil, positive)], ["c2"]), ([(nil, positive), ("c1", real)], ["c1"])] as [([(id: String?, code: String)], [String])] {
            let plan = try plan(items, uses: uses)
            XCTAssertEqual(Set(plan.context.map(\.id)).count, 2)
            let results = try await run(plan.steps, plan.context, sympy: sympy)
            XCTAssertEqual(results[0].verdict, .conditional, "\(items): \(results[0].finding)")
            XCTAssertTrue(results[0].finding.contains("$x > 0$") || results[0].finding.contains("$x>0$"), results[0].finding)
            XCTAssertFalse([.verified, .numeric, .byDefinition].contains(results[1].verdict), results[1].finding)
        }
        // As a saved report or a caller may still hold them.
        let shared = [real, positive].map { ContextItem(id: "a", kind: .domain, latex: $0, wolfram: $0, grounding: .notFound) }
        let direct = try await run([PlannedStep(id: 1, left: "Sqrt[x^2]", right: "x", uses: ["a"])], shared, sympy: sympy)
        XCTAssertEqual(direct[0].verdict, .conditional, direct[0].finding)
    }
    func testAssumptionsThatShareAnIdStayApartWolfram() async throws { try await checkSharedIds(sympy: false) }
    func testAssumptionsThatShareAnIdStayApartSymPy() async throws { try await checkSharedIds(sympy: true) }

    func testAnEquationIsFoundUnderAnIdThatADefinitionShares() {
        let items = [ContextItem(id: "e", kind: .domain, latex: "", wolfram: "x > 0", grounding: .notFound),
                     ContextItem(id: "e", kind: .relation, latex: "", wolfram: "x == y", grounding: .notFound),
                     ContextItem(id: "e-2", kind: .domain, latex: "", wolfram: "y > 0", grounding: .notFound)]
        let (distinct, ids) = ContextItem.distinct(items)
        XCTAssertEqual(distinct.map(\.id), ["e", "e-3", "e-2"])
        var step = PlannedStep(id: 1, left: "x", right: "y", uses: ["e"])
        step.equations = ["e"]
        XCTAssertEqual(step.pointing(to: ids, in: distinct).uses, ["e", "e-3"])
        XCTAssertEqual(step.pointing(to: ids, in: distinct).equations, ["e-3"])
    }

    private func checkConstants(sympy: Bool) async throws {
        let steps = [("Pi", "3"), ("3", "Pi"), ("E", "2"), ("I", "0"), ("E", "Exp[1]"), ("Z", "3 y")]
            .enumerated().map { PlannedStep(id: $0 + 1, left: $1.0, right: $1.1) }
        let results = try await run(steps, [], sympy: sympy)
        for result in results.prefix(4) { XCTAssertEqual(result.verdict, .wrong, "\(result.step.left) = \(result.step.right): \(result.finding)") }
        XCTAssertTrue(StepTable.passes.contains(results[4].verdict), results[4].finding)
        XCTAssertEqual(results[5].verdict, .byDefinition, results[5].finding)
    }
    /// The model forgot to write capE: the paper is not wrong, but nothing passes either.
    private func checkLetters(sympy: Bool) async throws {
        let named = [("E", "m c^2"), ("I", "V/R"), ("E", "Sin[x] + 2"), ("Pi", "F/A")], numbers = [("E", "Sqrt[2]"), ("E", "Sin[2]"), ("I", "Sqrt[2] E"), ("Pi", "22/7")]
        let steps = (named + numbers).enumerated().map { PlannedStep(id: $0 + 1, left: $1.0, right: $1.1) }
        let results = try await run(steps, [], sympy: sympy)
        for (index, result) in results.enumerated() {
            XCTAssertEqual(result.verdict, index < named.count ? .needsContext : .wrong, "\(result.step.left) = \(result.step.right): \(result.finding)")
            XCTAssertEqual(result.finding.contains("was read as the constant"), index < named.count, result.finding)
        }
    }
    func testALetterReadAsAConstantIsSaidWolfram() async throws { try await checkLetters(sympy: false) }
    func testALetterReadAsAConstantIsSaidSymPy() async throws { try await checkLetters(sympy: true) }

    func testAConstantIsNoNewNameWolfram() async throws { try await checkConstants(sympy: false) }
    func testAConstantIsNoNewNameSymPy() async throws { try await checkConstants(sympy: true) }
}
