import XCTest
@testable import QuodCore

/// A quote is found whatever became of its spacing and lost signs, but not where the page says something else.
final class QuoteTests: XCTestCase {
    private func finds(_ quote: String, in page: String) -> Bool { Paper(title: "", pages: [page]).page(quoting: quote, hint: nil) != nil }

    private func expect(_ found: Bool, _ pairs: [(quote: String, page: String)], line: UInt = #line) {
        for (quote, page) in pairs { XCTAssertEqual(finds(quote, in: page), found, "\"\(quote)\" on \"\(page)\"", line: line) }
    }

    func testAPageThatContradictsTheQuoteIsNotItsPage() {
        expect(false, [
            ("Throughout we assume x > 0 for this calculation", "Throughout we assume x < 0 for this calculation."),
            ("Throughout we assume x > 0 for this calculation", "Throughout we assume x ≥ 0 for this calculation."),
            ("Throughout we assume x > 0 for this calculation", "Throughout we assume -x > 0 for this calculation."),
            ("Throughout we assume x > 0 for this calculation", "Throughout we do not assume x > 0 for this calculation."),
            ("Throughout we assume x > 0 for this calculation", "Throughout we assume y > 0 for this calculation."),
            ("Throughout we assume x > 0 for this calculation", "Throughout we assume x > 1 for this calculation."),
            ("we assume x > 0", "Here we do not assume x > 0."), ("we assume x > 0", "We don’t assume x > 0. If we assume x < 0, all is well."),
            ("x is real", "Here x is not real."), ("x is real", "Here x is unreal"), ("x is real and small", "Here max is real and small"),
            ("so that m^2 = 1", "so that m^2 = -1 holds"), ("so that m^2 = 1", "so that m2 = −1 holds"), ("so that m^2 = -1", "so that m^2 = 1 holds"), ("m² = 1 here", "so m² ≠ 1 here"),
            ("m² = 1 here", "so m² \u{338}= 1 here"), ("m² = 1 here", "so m² =\u{338} 1 here"), ("with m2 = 1", "with m2 = 10 for all"), ("with m2 = 1", "with m2 = 1.5 for all"), ("with m2 = 1", "with m2 = 1 − ε for all"),
            ("e^x decays", "where e^-x decays"), ("x^2 + 1 = y", "with x^3 + 1 = y"), ("x^2 + 1 = y", "with x^2 − 1 = y"), ("x^2 + 1 = y", "with x_2 + 1 = y"),
            ("a = 1.5 b", "with a = 15 b"), ("a = 15 b", "with a = 1.5 b"), ("k ∈ S for all", "with k ∉ S for all"), ("of order 105 atoms", "of order 10^5 atoms"),
            ("x > 0 and y > 0", "Let 1/x > 0 and y > 0"), ("negative values of k", "for non-negative values of k"), ("dependent variables", "of independent variables"),
            ("x > 0 is assumed", "It holds unless x > 0 is assumed"), ("mass m > 0", "mass m > 0 is not assumed"),
            ("we assume that the mass parameter of the field is positive everywhere", "Here we assume that the mass parameter of the field is negative everywhere."),
            ("the operators of different sites in the chain commute with each other", "Now the operators of different sites in the chain anticommute with each other."),
            ("the operators of different sites in the chain commute with each other", "Now the operators of different sites in the chain do not commute with each other."),
        ])
    }

    /// X and x are two symbols, also where the PDF lost the spaces round them or a word is misread.
    func testASymbolInTheOtherCaseIsAnotherSymbol() {
        expect(false, [
            ("Throughout we assume x > 0 for this calculation", "Throughout we assume X > 0 for this calculation. The variable x is strictly negative."),
            ("Throughout we assume X > 0 for this calculation", "Throughout we assume x > 0 for this calculation."),
            ("we assume x > 0 holds", "we assumeX>0holds"), ("where X > 0 holds", "wherex>0holds"), ("x is real and small", "Xis real and small"),
            ("so that γ > 0 holds", "so that Γ > 0 holds"), ("with 𝑥 > 0 here", "with 𝑋 > 0 here"), ("so that a_n > 0", "so that A_n > 0"), ("so that v_i = 0", "so that V_i = 0"),
            ("with kBT > 1 here", "with KBT > 1 here"), ("the factor e^(At) decays", "the factor e^(at) decays"), ("where xy = 1 holds", "where XY = 1 holds"), ("where dx = 1 holds", "where dX = 1 holds"),
            ("A commutes with the rest", "Here a commutes with the rest"),
            ("we assume that the parameter x of the scalar field is positive everywhere", "Here we assume that the pararneter X of the scalar field is positive everywhere."),
            ("we assume that the mass parameter x of the scalar field is positive everywhere", "Here we assume that the rnass parameter X of the scalar field is positive everywhere."),
        ])
        expect(true, [
            ("Let x > 0 be given", "Then let x > 0 be given"), ("let x > 0 be given", "It ends. Let x > 0 be given"), ("in the limit x > 0", "In the limit x > 0"), ("Assume that x > 0", "we as-\nsume that x > 0"),
            ("Let x > 0 be given", "then letx>0be given"), ("Theorem on X > 0", "THEOREM on X > 0"), ("with X > 0 here", "with 𝑋 > 0 here"), ("so that Γ > 0 holds", "so that Γ > 0 holds"),
            // The other symbol may stand on the page too.
            ("we take x > 0", "First we take X > 0. Then we take x > 0."),
            ("we assume that the mass parameter X of the scalar field is positive everywhere", "It ends. We assume that the rnass parameter X of the scalar field is positive everywhere."),
        ])
        let page = Paper(title: "", pages: ["Throughout we assume X > 0 for this calculation."])
        XCTAssertFalse(page.holds("Throughout we assume x > 0 for this calculation"), "The document in front would be sent without asking")
        XCTAssertTrue(page.holds("Throughout we assume X > 0 for this calculation"))
    }

    func testSpacingLineBreaksAndLostSignsAreForgiven() {
        expect(true, [
            ("Throughout we assume x > 0 for this calculation", "Throughout we as-\nsume x >0 for this\ncalculation."),
            ("Throughout we assume x > 0 for this calculation", "Throughout we assume x 0 for this calculation."),
            ("Throughout we assume x ≥ 0 for this calculation", "Throughout we assume x > 0 for this calculation."),
            ("Throughout we assume λ > 0 for this calculation", "Throughout we assume l > 0 for this calculation."),
            ("where x > 0 holds", "wherex>0holds"), ("x > 0 holds", "wherex>0holds"), ("so that m^2 = 1", "so that m2 = 1 holds"), ("so that m^2 = -1", "so that m2 = – 1, say"), ("with m² = 1", "with m^2 = 1"), ("with x^2 > y", "with x2 > y."),
            ("i ≠ j here", "with i ̸= j here"), ("i ≠ j here", "with i 6= j here"), ("i != j here", "with i ≠ j here"), ("x <= 1 here", "for x ⩽ 1 here"), ("10^5 atoms", "105 atoms"), ("β = 2/m and", "where β ≡ 2\nm\nand"),
            ("a non-negative number", "a nonnegative number"), ("an n-dimensional space", "an n dimensional space"), ("is non-degenerate", "is non-\ndegenerate"),
            ("the partition function of the classical ideal gas follows at once from the integral", "Then the partition functlon of the classical ideal gas follows at once from the integral."),
            ("we assume that the density p(x) is normalized on the interval", "so we assume that the density\np x\n( )\nis normalized on the interval"),
            // Another place on the page may say the opposite, as long as one says this.
            ("x is real", "Where x is not real, it fails. So x is real."), ("we take x > 0", "First we take x < 0. Then we take x > 0."),
            ("not equal to zero", "k is not equal to zero"), ("the sum does not converge", "Here the sum does not converge."),
        ])
    }

    /// The whole way from the model's answer to the verdict.
    private func checkAnotherStatement(sympy: Bool) async throws {
        if !sympy { _ = try wolframKernel() }
        let answer = try JSONValue.parse(Data(#"""
        {"latex":["\\sqrt{x^2}=x"],"context":[{"id":"a","kind":"domain","latex":"x>0","symbol_wl":"","parameters":[],"wolfram":"x > 0","source":"paper",
          "quote":"Throughout we assume x > 0 for this calculation","page":1}],
         "steps":[{"left_wl":"Sqrt[x^2]","right_wl":"x","uses":["a"]}],"missing":[],"need_pages":[],"problem":""}
        """#.utf8))
        for (claim, verdict) in [("x > 0", Verdict.verified), ("x < 0", .conditional), ("X > 0", .conditional)] {
            let paper = Paper(title: "p", pages: ["Throughout we assume \(claim) for this calculation."])
            let plan = Planner.plan(from: answer, model: "m", paper: paper, page: 1, screen: "")
            let result = try await sympy ? Checker.run(steps: plan.steps, context: plan.context, missing: [], with: SymPyRunner()).results[0]
                : Checker.run(steps: plan.steps, context: plan.context, missing: [], with: WolframRunner()).results[0]
            XCTAssertEqual(result.verdict, verdict, "\(claim): \(result.finding)")
            if verdict == .conditional { XCTAssertTrue(result.finding.contains("did not find in the paper"), result.finding) }
        }
    }
    func testAnAssumptionThatThePaperStatesOtherwiseIsNoFactWolfram() async throws { try await checkAnotherStatement(sympy: false) }
    func testAnAssumptionThatThePaperStatesOtherwiseIsNoFactSymPy() async throws { try await checkAnotherStatement(sympy: true) }
}
