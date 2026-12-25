import XCTest
@testable import QuodCore

/// An endless sum or integral passes only where it has a value, whatever its first terms are continued to.
final class EndlessSumTests: XCTestCase {
    private let powers = "Sum[x^n, {n, 0, Infinity}]", weighted = "Sum[n x^n, {n, 0, Infinity}]"

    private func check(_ given: [String], _ steps: [(String, String, Set<Verdict>)], sympy: Bool, line: UInt = #line) async throws {
        try await StepTable(given: given, steps: steps).check(sympy: sympy, line: line)
    }

    private func checkGeometric(sympy: Bool) async throws {
        let pass: Set<Verdict> = [.verified, .numeric], none: Set<Verdict> = [.unchecked]
        let sums = [(powers, "1/(1 - x)", "2/(1 - x)"), (weighted, "x/(1 - x)^2", "x/(1 + x)^2")]
        for (given, true_, false_) in [(["0 < x", "x < 1"], pass, [.wrong]), (["x > 1"], none, none), (["x == 1"], none, none), (["x < -1"], none, none),
                                       (["Element[x, Reals]"], [.conditional], [.wrong, .conditional, .unchecked]), ([], [.conditional], [.wrong, .conditional, .unchecked])] as [([String], Set<Verdict>, Set<Verdict>)] {
            try await check(given, sums.flatMap { [($0.0, $0.1, true_), ($0.0, $0.2, false_)] }, sympy: sympy)
        }
        // The condition is named, and the sum on the other side or in an equation is no way round it.
        let named = try await StepTable(given: ["Element[x, Reals]"], steps: [(powers, "1/(1 - x)", [.conditional])]).check(sympy: sympy)
        XCTAssertTrue(named[0].finding.contains("| x|") || named[0].finding.contains("|x|") || named[0].finding.contains("{x}"), named[0].finding)
        try await check(["x > 1", "Element[y, Reals]"], [("1/(1 - x)", powers, none), ("y \(powers)", "Sum[y x^n, {n, 0, Infinity}]", none)], sympy: sympy)
        try await StepTable(given: ["x > 1"], equations: ["S == \(powers)"], steps: [("S", "1/(1 - x)", StepTable.notPassed)]).check(sympy: sympy)
        // Where the first power is left out, the claim about the sign holds only where there is a sum.
        try await check(["x > 1"], [("\(powers) < 0", "", StepTable.notPassed)], sympy: sympy)
    }
    func testAGeometricSumPassesOnlyWhereItConvergesWolfram() async throws { try await checkGeometric(sympy: false) }
    func testAGeometricSumPassesOnlyWhereItConvergesSymPy() async throws { try await checkGeometric(sympy: true) }

    private func checkOthers(sympy: Bool) async throws {
        let none = StepTable.open, pass = StepTable.passes
        try await check([], [
            ("Sum[(-1)^n, {n, 0, Infinity}]", "1/2", none), ("Sum[(-1)^n n, {n, 0, Infinity}]", "-1/4", none), ("Sum[1/n, {n, 1, Infinity}]", "3", none),
            ("Sum[1/n^2, {n, 1, Infinity}]", "Pi^2/6", pass), ("Sum[1/n^2, {n, 1, Infinity}]", "Pi^2/5", [.wrong]),
            ("Sum[(-1)^n/(2 n + 1), {n, 0, Infinity}]", "Pi/4", pass), ("Sum[x^n/n!, {n, 0, Infinity}]", "Exp[x]", pass), ("Sum[x^n/n!, {n, 0, Infinity}]", "Exp[-x]", [.wrong]),
        ], sympy: sympy)
        let level = "Sum[Exp[-b w (n + 1/2)], {n, 0, Infinity}]"
        try await check(["b > 0", "w > 0"], [(level, "1/(2 Sinh[b w/2])", pass), (level, "1/(2 Cosh[b w/2])", [.wrong])], sympy: sympy)
        try await check([], [(level, "1/(2 Sinh[b w/2])", [.conditional, .unchecked])], sympy: sympy)
        try await check(["0 < p", "p < 1"], [("Sum[k p (1 - p)^(k - 1), {k, 1, Infinity}]", "1/p", pass), ("Sum[k p (1 - p)^(k - 1), {k, 1, Infinity}]", "2/p", [.wrong])], sympy: sympy)
        try await check(["x > 1"], [("Product[1 + x^(2^n), {n, 0, Infinity}]", "1/(1 - x)", none)], sympy: sympy)
    }
    func testOtherEndlessSumsWolfram() async throws { try await checkOthers(sympy: false) }
    func testOtherEndlessSumsSymPy() async throws { try await checkOthers(sympy: true) }

    /// The first 10^40 terms of 1/(n Log[n]) add up to about 5.
    private func checkSlow(sympy: Bool) async throws {
        let none = StepTable.open, pass = StepTable.passes
        func sum(_ term: String) -> String { "Sum[\(term), {n, 3, Infinity}]" }
        try await check([], ["1/(n Log[n])", "1/(n Log[n] Log[Log[n]])", "1/(n Sqrt[Log[n]])", "-1/(n Log[n])", "1/(n Log[n] + 1)", "3/(2 - 4 n Log[n])"].map { (sum($0), "2 \(sum($0))/2", none) }, sympy: sympy)
        // These have a value, though the first and the second take as long to show it, and the last has it only since its signs alternate.
        try await check([], ["1/(n Log[n]^2)", "1/n^(11/10)", "Log[n]/n^2", "(-1)^n/(n Log[n])"].map { (sum($0), "2 \(sum($0))/2", pass) }, sympy: sympy)
        try await check(["a > 0"], [(sum("a/(n Log[n])"), "2 a \(sum("1/(n Log[n])"))/2", none), (sum("a/(n Log[n]^2)"), "2 \(sum("a/(n Log[n]^2)"))/2", pass)], sympy: sympy)
        try await check([], [("Integrate[1/(x Log[x]), {x, 2, Infinity}]", "4", none), ("Integrate[1/(x Log[x]^2), {x, 2, Infinity}]", "1/Log[2]", pass)], sympy: sympy)
    }
    func testASumThatGrowsSlowlyHasNoValueWolfram() async throws { try await checkSlow(sympy: false) }
    func testASumThatGrowsSlowlyHasNoValueSymPy() async throws { try await checkSlow(sympy: true) }

    private func checkIntegrals(sympy: Bool) async throws {
        let decay = "Integrate[Exp[x t], {t, 0, Infinity}]"
        try await check(["x < 0"], [(decay, "-1/x", StepTable.passes), (decay, "1/x", [.wrong])], sympy: sympy)
        try await check(["x > 0"], [(decay, "-1/x", StepTable.open)], sympy: sympy)
        try await check(["Element[x, Reals]"], [(decay, "-1/x", [.conditional])], sympy: sympy)
    }
    func testAnIntegralToInfinityPassesOnlyWhereItConvergesWolfram() async throws { try await checkIntegrals(sympy: false) }
    func testAnIntegralToInfinityPassesOnlyWhereItConvergesSymPy() async throws { try await checkIntegrals(sympy: true) }
}
