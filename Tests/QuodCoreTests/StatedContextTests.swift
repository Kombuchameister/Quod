import XCTest
@testable import QuodCore

/// What the context states must be used, or else the step stays open: values that break it show nothing.
final class StatedContextTests: XCTestCase {
    func testANamedDistributionIsUsed() async throws {
        let normal = "x \\[Distributed] NormalDistribution[m, s]", poisson = "y \\[Distributed] PoissonDistribution[l]"
        try await StepTable(given: [normal], steps: [
            ("Expectation[x^2]", "m^2 + s^2", [.verified]), ("Expectation[x^2]", "m^2 - s^2", [.wrong]),
            ("Variance[x]", "s^2", [.verified]), ("Expectation[Exp[x]]", "Exp[m + s^2/2]", [.verified]),
            ("Expectation[Exp[x]]", "Exp[m + s^2]", [.wrong]),
        ]).check(sympy: false)
        try await StepTable(given: [normal, poisson, "Independent[x, y]"], steps: [
            ("Expectation[x y]", "m l", [.verified]), ("Expectation[x y]", "m + l", [.wrong]),
        ]).check(sympy: false)
        try await StepTable(given: ["x \\[Distributed] UniformDistribution[{0, a}]"], definitions: ["z :> x^2"], steps: [
            ("Expectation[z]", "a^2/3", [.verified]), ("Expectation[z]", "a^2/2", [.wrong]),
            ("Probability[x > a/4]", "3/4", [.verified]), ("Abs[x]", "x", [.verified, .numeric]),
        ]).check(sympy: false)
    }

    /// Not known to be independent, or following no distribution Wolfram knows: open unless it holds for every distribution.
    func testADistributionThatCannotBeUsedLeavesTheStepOpen() async throws {
        let results = try await StepTable(given: ["x \\[Distributed] NormalDistribution[m, s]", "y \\[Distributed] PoissonDistribution[l]"], steps: [
            ("Expectation[x y]", "m l", StepTable.open), ("Expectation[x + y]", "m + l", [.verified]),
        ]).check(sympy: false)
        XCTAssertTrue(results[0].finding.contains("could not tell whether those values satisfy"), results[0].finding)
        try await StepTable(given: ["z \\[Distributed] lawOfZ[a]"], steps: [
            ("Expectation[z^2]", "a^2", StepTable.open), ("Expectation[2 z]", "2 Expectation[z]", [.verified, .numeric]),
            ("Abs[z]", "z^2", StepTable.open),
        ]).check(sympy: false)
    }

    func testSymPyWritesNamedDistributionsOut() async throws {
        try await StepTable(given: ["x \\[Distributed] UniformDistribution[{0, 1}]"], steps: [
            ("Expectation[x^2]", "1/3", [.verified, .numeric]), ("Expectation[x^2]", "1/2", [.wrong]), ("Floor[x/2]", "0", StepTable.open),
            ("(x + 1)^2", "x^2 + 2 x + 1", [.verified]), ("y + y", "3 y", [.wrong]),
        ]).check(sympy: true)
    }

    private func checkMatrixEquations(sympy: Bool) async throws {
        let square = "Element[A, Matrices[{n, n}, Reals]]", vector = "Element[v, Vectors[n, Reals]]"
        let eigen: [(String, String, Set<Verdict>)] = [
            ("A . A . v", "l^2 v", StepTable.open.union([.verified, .numeric])), ("A . A . v", "l^3 v", StepTable.notPassed),
            ("A . A . v", "A . (A . v)", [.verified, .numeric]),
        ]
        try await StepTable(given: [square, vector, "A . v == l v"], steps: eigen).check(sympy: sympy)
        try await StepTable(given: [square, vector], equations: ["A . v == l v"], steps: Array(eigen.prefix(2))).check(sympy: sympy)
        try await StepTable(given: ["Element[A | B, Matrices[{n, n}, Reals]]", "A . B == IdentityMatrix[n]"], steps: [
            ("Inverse[A]", "B", StepTable.open.union([.verified, .numeric])), ("Inverse[A]", "2 B", StepTable.notPassed),
            ("Tr[A . B]", "Tr[B . A]", [.verified, .numeric]),
        ]).check(sympy: sympy)
        // An equation about other matrices takes nothing away from a step.
        try await StepTable(given: ["Element[A | B | F, Matrices[{n, n}, Reals]]", vector, "F . v == l v"], steps: [
            ("A . B", "B . A", [.wrong]), ("Transpose[A . B]", "Transpose[B] . Transpose[A]", [.verified, .numeric]),
        ]).check(sympy: sympy)
        // One that the values can be drawn to satisfy is used.
        try await StepTable(given: [square, "Transpose[A] . A == IdentityMatrix[n]"], steps: [
            ("Det[A]^2", "1", [.verified, .numeric]), ("Det[A]^2", "2", [.wrong]),
        ]).check(sympy: sympy)
    }

    func testAMatrixEquationIsUsedOrLeavesTheStepOpen() async throws { try await checkMatrixEquations(sympy: false) }
    func testSymPyUsesAMatrixEquationOrLeavesTheStepOpen() async throws { try await checkMatrixEquations(sympy: true) }
}
