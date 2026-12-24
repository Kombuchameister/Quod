import XCTest
@testable import QuodCore

/// Conditions that hold in several separate parts, as |x| == |y| or p || q. A step that is true in one of them only must not pass, on
/// either engine, and one that is true in all of them still does.
final class ConditionPartsTests: XCTestCase {
    private typealias Case = (given: [String], equations: [String], holds: [(String, String)], fails: [(String, String)])

    private func check(_ cases: [Case], sympy: Bool) async throws {
        for one in cases {
            try await StepTable(given: one.given, equations: one.equations,
                                steps: one.holds.map { ($0.0, $0.1, StepTable.passes) } + one.fails.map { ($0.0, $0.1, StepTable.notPassed) })
                .check(sympy: sympy)
        }
    }

    // MARK: Absolute values and even powers

    private let evenOnes: [Case] = [
        (["Abs[x] == Abs[y]", "Element[x | y, Reals]"], [], [("x^2", "y^2"), ("Cos[x]", "Cos[y]")], [("x", "y"), ("x", "-y"), ("Exp[x]", "Exp[y]"), ("1.0 x", "1.0 y")]),
        (["Abs[x] == Abs[y]"], [], [], [("x", "y"), ("x", "-y"), ("x^3", "y^3")]),
        (["Element[x | y, Reals]"], ["Abs[x] == Abs[y]"], [("x^2 + 1", "y^2 + 1")], [("x", "y"), ("x + 1", "y + 1"), ("x + 1", "1 - y")]),
        (["x^2 == y^2", "Element[x | y, Reals]"], [], [("Abs[x]", "Abs[y]"), ("x^4", "y^4")], [("x", "y"), ("x", "-y"), ("x^3", "y^3")]),
        (["Element[x | y, Reals]"], ["x^2 == y^2"], [("x^4 + 1", "y^4 + 1")], [("x", "y"), ("x + 1", "y + 1")]),
        (["x^2 == y^2", "x > 0", "y > 0"], [], [("x", "y")], [("x", "2 y")]),
        (["Abs[x] == a", "a > 0", "Element[x, Reals]"], [], [("x^2", "a^2"), ("Cos[x]", "Cos[a]")], [("x", "a"), ("x", "-a"), ("Sqrt[x^2]", "x")]),
        (["Abs[x - 1] == Abs[y - 1]", "Element[x | y, Reals]"], [], [("(x - 1)^2", "(y - 1)^2")], [("x", "y"), ("x", "2 - y")]),
        (["x^4 == y^4", "Element[x | y, Reals]"], [], [("x^2", "y^2")], [("x", "y"), ("x", "-y")]),
        (["n^2 == m^2", "Element[n | m, Integers]"], [], [("(-1)^n", "(-1)^m")], [("n", "m"), ("2^n", "2^m")]),
        (["Abs[Abs[x] - 2] == 1", "Element[x, Reals]"], [], [("(x^2 - 1) (x^2 - 9)", "0")], [("Abs[x]", "1"), ("x", "Abs[x]")]),
        (["x^2 + y^2 == 1", "Element[x | y, Reals]"], [], [("Abs[y]", "Sqrt[1 - x^2]")], [("y", "Sqrt[1 - x^2]"), ("Abs[x]", "x")]),
        (["Sqrt[x^2] == Sqrt[y^2]", "Element[x | y, Reals]"], [], [("x^2", "y^2")], [("x", "y")]),
        (["s^2 == 1", "Element[s, Reals]"], [], [("s^4", "1"), ("((1 + s)/2)^2", "(1 + s)/2")], [("s", "1"), ("(1 + s)/2", "1")]),
        (["Abs[z] == 1"], [], [("z Conjugate[z]", "1")], [("z", "1"), ("z^2", "1"), ("Conjugate[z]", "z")]),
        (["Abs[a]^2 + Abs[b]^2 == 1"], [], [("Abs[a]^2", "1 - Abs[b]^2")], [("a^2 + b^2", "1"), ("Abs[a]", "a")]),
        (["Abs[x + y] == Abs[x] + Abs[y]", "Element[x | y, Reals]"], [], [("Abs[x y]", "x y")], [("Abs[x]", "x")]),
        (["a > 0", "Element[x, Reals]"], ["x^2 == a^2", "y == x + a"], [("y^2 + 1", "2 a y + 1")], [("y + 1", "2 a + 1"), ("y", "2 a"), ("y", "0")]),
        (["Abs[x] == Abs[y]", "Element[x | y, Reals]", "q > 0"], [], [], [("Integrate[x s, {s, 0, q}]", "y q^2/2"), ("Sum[x k, {k, 1, 4}]", "10 y"), ("{x, 1}", "{y, 1}")]),
    ]
    func testEvenConditionsWolfram() async throws { try await check(evenOnes, sympy: false) }
    func testEvenConditionsSymPy() async throws { try await check(evenOnes, sympy: true) }

    /// For complex x with |x| == a, x^2 is not a^2, and nothing says that x is real.
    private func modulus(sympy: Bool) async throws {
        try await check([(["Abs[x] == a", "a > 0"], [], [], [("x", "a"), ("x", "-a"), ("Sqrt[x^2]", "x"), ("x^2", "a^2")])], sympy: sympy)
    }
    func testAModulusOfAnythingWolfram() async throws { try await modulus(sympy: false) }
    func testAModulusOfAnythingSymPy() async throws { try await modulus(sympy: true) }

    // MARK: Either, or

    private let eitherOnes: [Case] = [
        (["(u > 0 && w > 0) || u == w"], [], [("Sqrt[u^2] z/2", "z Sqrt[u^2]/2")],
         [("Sqrt[u^2]", "u"), ("Sqrt[w^2]", "w"), ("u", "w"), ("Abs[u + w]", "u + w"), ("Sqrt[z^2] Sqrt[u^2]", "z u"), ("Conjugate[z] Sqrt[u^2]", "z u")]),
        ([], ["(u > 0 && w > 0) || u == w"], [], [("Sqrt[u^2]", "u + 0*w"), ("Sqrt[w^2]", "w")]),
        (["(a > 0 && (b > 0 || c > 0)) || (a == b && b == c)", "Element[a | b | c, Reals]"], [], [("Sqrt[a^4]", "a^2")], [("Sqrt[a^2]", "a"), ("Abs[b]", "b")]),
        (["x > 2 || x == -3 || (x < -5 && y > 0)", "Element[x, Reals]"], [], [("Abs[x^2 - 4]", "x^2 - 4")], [("Sqrt[x^2]", "x"), ("Abs[x + 3]", "x + 3")]),
        (["x == 1 || x == -1 || (x > 5 && y < 0)"], [], [], [("x^2", "1"), ("Abs[x]", "x")]),
        (["Element[x, Reals] && (x > 1 || x == 1/2)"], [], [("Abs[x]", "x")], [("Abs[x - 1]", "x - 1")]),
        (["x > 0 || x == -1000", "Element[x, Reals]"], [], [], [("Abs[x]", "x")]),
        (["(u > 0 && w > 0) || u == -w", "Element[u | w, Reals]"], [], [("Abs[u + w]", "u + w")], [("Sqrt[u^2]", "u"), ("Abs[w]", "w")]),
        (["!(u <= 0 && w <= 0)", "Element[u | w, Reals]"], [], [], [("Abs[u]", "u"), ("Abs[u + w]", "u + w")]),
        (["Exp[x] == Exp[y] || x == -y", "Element[x | y, Reals]"], [], [("x^2", "y^2")], [("x", "y"), ("x", "-y")]),
        (["(n > 0 && m > 0) || n == m", "Element[n | m, Integers]"], [], [], [("Abs[n]", "n"), ("Abs[m]", "m")]),
        (["x == y || x == -y || x == 2 y", "Element[x | y, Reals]"], [], [("(x^2 - y^2) (x - 2 y)", "0")], [("x^2", "y^2"), ("x", "y")]),
        (["x^2 == 4 || x^2 == 9", "Element[x, Reals]"], [], [("(x^2 - 4) (x^2 - 9)", "0")], [("x", "2"), ("x^2", "4"), ("Abs[x]", "3")]),
        (["n == 0 || n == 1", "Element[n, Integers]"], [], [("n^2", "n")], [("n", "1"), ("(-1)^n", "1")]),
    ]
    func testEitherOrWolfram() async throws { try await check(eitherOnes, sympy: false) }
    func testEitherOrSymPy() async throws { try await check(eitherOnes, sympy: true) }

    // MARK: Products

    private let products: [Case] = [
        (["x y == 0", "Element[x | y, Reals]"], [], [("x^2 y", "0"), ("(x + y)^2", "x^2 + y^2")], [("x", "0"), ("y", "0"), ("x + y", "x"), ("x + y", "y")]),
        (["Element[x | y, Reals]"], ["x y == 0"], [("(x + y)^2", "x^2 + y^2")], [("x", "0"), ("x + y", "y")]),
        (["x y z == 0", "Element[x | y | z, Reals]"], [], [("x y z^2", "0")], [("x y", "0"), ("x", "0")]),
        (["(x - 1) (y - 2) == 0"], [], [("x y + 2", "2 x + y")], [("x", "1"), ("y", "2")]),
        (["x y > 0", "Element[x | y, Reals]"], [], [("Sqrt[x y]", "Sqrt[Abs[x]] Sqrt[Abs[y]]")], [("Abs[x]", "x"), ("Sqrt[x y]", "Sqrt[x] Sqrt[y]")]),
        (["(x - 5) (x - 7) > 0", "x > 0"], [], [("Abs[x]", "x")], [("Abs[x - 6]", "x - 6"), ("Abs[x - 6]", "6 - x")]),
        (["Max[x, y] == 3", "Element[x | y, Reals]"], [], [("(x - 3) (y - 3)", "0")], [("x", "3"), ("y", "3")]),
        (["x y == x z", "Element[x | y | z, Reals]"], [], [("x (y - z)", "0")], [("y", "z"), ("x", "0")]),
    ]
    func testProductsWolfram() async throws { try await check(products, sympy: false) }
    func testProductsSymPy() async throws { try await check(products, sympy: true) }

    // MARK: Statements, matrices, operators, sums and equations alone

    private let otherOnes: [Case] = [
        (["(u > 0 && w > 0) || u == w", "Element[u | w, Reals]"], [], [("u w >= 0", "")], [("u >= 0", ""), ("u + w > 0", ""), ("u w > 0", "")]),
        (["Abs[x] == Abs[y]", "Element[x | y, Reals]"], [], [("x^2 >= y^2", "")], [("x y >= 0", ""), ("x >= y", "")]),
        (["x > 1 || x == -1"], [], [("x^2 >= 1", "")], [("x > 0", ""), ("x > 1", "")]),
        (["(u > 0 && w > 0) || u == w", "Element[u | w, Reals]", "Element[A, Matrices[{2, 2}, Reals]]"], [], [("Tr[u A]", "u Tr[A]")], [("Sqrt[u^2] A", "u A"), ("Tr[Abs[w] A]", "w Tr[A]")]),
        (["(u > 0 && w > 0) || u == w", "Element[u | w, Reals]", "Commutator[P, Q] == c"], [], [], [("Sqrt[u^2] P ** Q", "u P ** Q")]),
        (["(u > 0 && w > 0) || u == w", "Element[u | w, Reals]"], [], [("Sum[u f[i], {i, 1, n}]", "u Sum[f[i], {i, 1, n}]")],
         [("Sum[Abs[u] f[i], {i, 1, n}]", "u Sum[f[i], {i, 1, n}]"), ("Integrate[Abs[w] f[s], {s, 0, 1}]", "w Integrate[f[s], {s, 0, 1}]")]),
        (["(u > 0 && w > 0) || u == w", "Element[u | w, Reals]", "RandomQuantity[X]"], [], [], [("Expectation[Abs[u] X]", "u Expectation[X]")]),
        (["f[x]^2 == 1", "x > 0"], [], [], [("f[x]", "1"), ("f[x]", "-1")]),
        ([], ["f[x]^2 == g[x]^2"], [], [("f[x]", "g[x]"), ("f[x] + 1", "g[x] + 1")]),
    ]
    func testOtherKindsOfStepWolfram() async throws { try await check(otherOnes, sympy: false) }
    func testOtherKindsOfStepSymPy() async throws { try await check(otherOnes, sympy: true) }

    private func equationsAlone(sympy: Bool) async throws {
        try await StepTable(given: ["(u > 0 && w > 0) || u == w"], equations: ["Sqrt[u^2] == u"], steps: [("", "", StepTable.notPassed)]).check(sympy: sympy)
        try await StepTable(given: ["(u > 0 && w > 0) || u == w"], equations: ["Sqrt[u^4] == u^2"], steps: [("", "", StepTable.passes.union([.conditional]))]).check(sympy: sympy)
    }
    func testEquationsAloneWolfram() async throws { try await equationsAlone(sympy: false) }
    func testEquationsAloneSymPy() async throws { try await equationsAlone(sympy: true) }
}
