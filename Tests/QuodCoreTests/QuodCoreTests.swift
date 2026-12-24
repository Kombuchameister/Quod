import CoreGraphics
import Foundation
import PDFKit
import XCTest
@testable import QuodCore

final class QuodCoreTests: XCTestCase {
    private let paper = Paper(title: "p", pages: [
        "We consider a particle of mass m > 0 in a trap of stiff-\nness k. The natural frequency is ω0 = √k/m throughout.",
        "The partition function follows from the oscillator levels. This result is used below. (7)",
        "The screened potential decays exponentially with distance. This result is used below. (8)",
    ])

    func testQuotesAreFoundAcrossLineBreaksButNotInvented() {
        XCTAssertEqual(paper.page(quoting: "particle of mass m>0 in a trap of stiffness k", hint: 3), 1)
        XCTAssertEqual(paper.page(quoting: "The screened potential decays", hint: nil), 3)
        XCTAssertNil(paper.page(quoting: "the damping rate is positive", hint: nil))
        XCTAssertNil(paper.page(quoting: "m", hint: nil), "Too short to mean anything")
        // One word misread among many is fine; other words are not.
        XCTAssertEqual(paper.page(quoting: "The partition functlon follows from the oscillator levels. This result", hint: nil), 2)
        XCTAssertNil(paper.page(quoting: "The partition function diverges from the critical temperature downwards", hint: nil))
    }

    func testPageIsFoundFromWhatIsOnScreen() {
        XCTAssertEqual(paper.page(showing: "Z = 1/x (8)", window: "File Edit View\nThe screened potential decays exponentially with dlstance. This result is used below."), 3)
        XCTAssertNil(paper.page(showing: "x", window: "Inbox Drafts Sent"))
    }

    func testLongPaperIsCutAndSaysWhichPagesWereSent() {
        let long = Paper(title: "l", pages: (1...40).map { "page \($0) " + String(repeating: "word ", count: 100) })
        let (text, sent) = long.excerpt(around: 30, limit: 5_000)
        XCTAssertTrue(sent.contains(30) && sent.contains(1) && sent.count < 12)
        XCTAssertTrue(text.contains("=== Page 30 ==="))
        XCTAssertEqual(Engine.ranges([1, 2, 3, 7, 9, 10]), "1–3, 7, 9–10")
    }

    func testGroundingIsDecidedByThePaperNotTheModel() throws {
        let answer = try JSONValue.parse(Data(#"""
        {"latex":["$x$"],"context":[
          {"id":"a","kind":"domain","latex":"m>0","symbol_wl":"","parameters":[],"wolfram":"m > 0","source":"paper","quote":"particle of mass m > 0","page":1},
          {"id":"b","kind":"domain","latex":"k>0","symbol_wl":"","parameters":[],"wolfram":"k > 0","source":"paper","quote":"where k is strictly positive","page":1},
          {"id":"c","kind":"definition","latex":"f","symbol_wl":"f","parameters":["x"],"wolfram":"x^2","source":"inferred","quote":"","page":null}],
         "steps":[{"left_wl":"a","right_wl":"b","tolerance":5},{"left_wl":"c","right_wl":"d","tolerance":0.01}],"missing":[],"need_pages":[],"problem":""}
        """#.utf8))
        let plan = Planner.plan(from: answer, model: "m", paper: paper, page: 1, screen: "")
        XCTAssertEqual(plan.context.map(\.grounding), [.paper(page: 1), .notFound, .notFound])
        XCTAssertEqual(plan.context[2].code, "f :> Function[{x}, x^2]")
        XCTAssertEqual(plan.steps.map(\.id), [1, 2])
        XCTAssertEqual(plan.steps.map(\.tolerance), [nil, 0.01], "A tolerance that lets anything pass is dropped")
        XCTAssertEqual(plan.latex, ["x"])
    }

    private func judged(_ tag: String, without: String? = nil, approximation: Bool = false, missing: [MissingContext] = []) -> StepResult {
        let step = PlannedStep(id: 1, left: "k x", right: "y", uses: ["b"], isApproximation: approximation)
        let context = [ContextItem(id: "a", kind: .domain, latex: "m>0", wolfram: "m > 0", grounding: .paper(page: 1)),
                       ContextItem(id: "b", kind: .domain, latex: "k>0", wolfram: "k > 0", grounding: .notFound)]
        return Checker.judge(step, .object(["tag": .string(tag)]), without: without.map { .object(["tag": .string($0)]) }, context: context, missing: missing)
    }

    func testVerdictsNeverOverstate() {
        XCTAssertEqual(judged("VERIFIED").verdict, .verified)
        XCTAssertEqual(judged("VERIFIED", without: "VERIFIED").verdict, .verified, "Holds without what isn't in the paper")
        let resting = judged("VERIFIED", without: "CONDITIONAL")
        XCTAssertEqual(resting.verdict, .conditional)
        XCTAssertTrue(resting.finding.contains("k>0") && !resting.finding.contains("m>0"))
        XCTAssertEqual(judged("NUMERIC_OK").verdict, .numeric)
        XCTAssertEqual(judged("VERIFIED", approximation: true).verdict, .approximate)
        XCTAssertEqual(judged("COUNTEREXAMPLE").verdict, .wrong)
        for tag in ["SAME_TEXT", "CONTRADICTORY", "CIRCULAR", "TIMEOUT", "UNDEFINED", "SHAPES", "INCONCLUSIVE", "UNREAD_ASSUMPTIONS", "something new"] { XCTAssertEqual(judged(tag).verdict, .unchecked, tag) }
        XCTAssertEqual(judged("BY_ASSUMPTION").verdict, .byDefinition)
        XCTAssertEqual(judged("UNSURE_ASSUMPTIONS").verdict, .conditional)
    }

    func testMissingContextExplainsAFailureOnlyWhenTheSymbolIsThere() {
        XCTAssertEqual(judged("COUNTEREXAMPLE", missing: [MissingContext(latex: "k", wolfram: "k", why: "")]).verdict, .needsContext)
        XCTAssertEqual(judged("COUNTEREXAMPLE", missing: [MissingContext(latex: "q", wolfram: "q", why: "")]).verdict, .wrong)
        XCTAssertTrue(Checker.mentions("Subscript[k, 0]", in: "2 Subscript[k,0] x"))
        XCTAssertFalse(Checker.mentions("k", in: "kappa + Tank"))
    }

    func testNamingSomethingIsNotAnError() {
        func verdict(_ left: String, _ right: String, _ context: [ContextItem] = []) -> Verdict {
            Checker.judge(PlannedStep(id: 1, left: left, right: right), .object(["tag": .string("COUNTEREXAMPLE")]), without: nil, context: context, missing: []).verdict
        }
        XCTAssertEqual(verdict("Z", "Sum[Exp[-b n], {n, 0, Infinity}]"), .byDefinition)
        XCTAssertEqual(verdict(#"Subscript[\[Omega], 0]"#, "Sqrt[k/m]"), .byDefinition)
        XCTAssertEqual(verdict("Z", "Z + 1"), .wrong)
        XCTAssertEqual(verdict("2 Z", "x"), .wrong)
        let defined = ContextItem(id: "z", kind: .definition, latex: "Z", symbol: "Z", wolfram: "2", grounding: .paper(page: 1))
        XCTAssertEqual(verdict("Z", "3", [defined]), .wrong)
        let limited = ContextItem(id: "z", kind: .domain, latex: "x>0", wolfram: "x > 0", grounding: .paper(page: 1))
        XCTAssertEqual(verdict("x", "x^2", [limited]), .wrong)
    }

    func testReplies() {
        XCTAssertEqual(JSONValue.object(in: "Here:\n```json\n{\"a\": 1}\n```")?["a"]?.intValue, 1)
        XCTAssertNil(JSONValue.object(in: "no"))
        XCTAssertEqual(Checker.tidy(#"\text{6.6$\grave{ }$*${}^{\wedge}$-34} x"#), #"6.6 \times 10^{-34} x"#)
        XCTAssertEqual(Checker.tidy(#"e_n+e^x+\theta _1"#), #"E_n+e^x+\theta _1"#)
        XCTAssertEqual(Checker.tidy(#"\text{capC} + \text{capE}_0 + \text{cape} + \text{capEmpty}"#), #"C + E_0 + \text{cape} + \text{capEmpty}"#)
        XCTAssertEqual(Checker.shortened("x -> 3.790540930914946"), "x = 3.79054")
        XCTAssertEqual(Checker.shortened("m -> 29/5, Subscript[F, 0] -> 7, Subscript[\u{3C9}, 0] -> 2.5000000001"), "m = 29/5, $F_{0}$ = 7, $\u{3C9}_{0}$ = 2.5")
        XCTAssertEqual(Checker.shortened(#"Subscript[E, kin] -> 1, Subscript[g, 1, 2][x] -> 3, Subscript[k, "B"] -> 4"#), #"$E_{\text{kin}}$ = 1, $g_{1,2}$[x] = 3, $k_{B}$ = 4"#)
        // A name that holds more than letters and numbers stays as Wolfram writes it.
        XCTAssertEqual(Checker.shortened("Subscript[x, n + 1] -> 2"), "Subscript[x, n + 1] = 2")
    }

    func testRequests() throws {
        let question = Question(system: "s", document: "d", pictures: [("Page 1:", Data([0xFF, 0xD8]))], ask: "a", schema: Planner.schema)
        let claude = ModelClient.claudeRequest(question, model: "claude-opus-5-6", effort: "low")
        XCTAssertEqual(claude["output_config"]?["effort"]?.stringValue, "low")
        XCTAssertNil(claude["temperature"])
        let blocks = try XCTUnwrap(claude["messages"]?.arrayValue?.first?["content"]?.arrayValue)
        XCTAssertNotNil(blocks.first?["cache_control"])
        XCTAssertEqual(blocks[2]["source"]?["media_type"]?.stringValue, "image/jpeg")
        let gemini = try ModelClient.geminiRequest(question, effort: "medium")
        XCTAssertEqual(gemini["generationConfig"]?["responseMimeType"]?.stringValue, "application/json")
        XCTAssertEqual(gemini["generationConfig"]?["thinkingConfig"]?["thinkingLevel"]?.stringValue, "MEDIUM")
    }

    func testAFailureAgainstAnEquationThePaperDoesNotStateSettlesNothing() {
        func result(_ grounding: Grounding) -> Verdict {
            var step = PlannedStep(id: 1, left: "h", right: "1/w")
            step.equations = ["e"]
            let equation = ContextItem(id: "e", kind: .relation, latex: "", wolfram: "h w == 2", grounding: grounding)
            return Checker.judge(step, .object(["tag": .string("COUNTEREXAMPLE")]), without: nil, context: [equation], missing: []).verdict
        }
        XCTAssertEqual(result(.notFound), .needsContext)
        XCTAssertEqual(result(.paper(page: 1)), .wrong)
    }

    func testAnEquationGoesIntoItsStepAndNotAmongTheAssumptions() {
        var step = PlannedStep(id: 1, left: "h", right: "1/w")
        step.equations = ["e"]
        let context = [ContextItem(id: "e", kind: .relation, latex: "", wolfram: "h w == 1", grounding: .notFound),
                       ContextItem(id: "d", kind: .domain, latex: "", wolfram: "w > 0", grounding: .notFound)]
        let call = Checker.call(steps: [step], context: context)
        XCTAssertTrue(call.contains("Hold[w > 0]") && call.contains("{Hold[h, 1/w], None, Hold[h w == 1]}"), call)
    }

    func testModelLists() {
        let codex = ModelCatalog.codex(Data(#"{"models":[{"slug":"gpt-6.2-sol","display_name":"GPT-6.2-Sol","visibility":"list","input_modalities":["text","image"],"supported_reasoning_levels":[{"effort":"low"},{"effort":"medium"}]},{"slug":"h","visibility":"hide"},{"slug":"t","visibility":"list","input_modalities":["text"]}]}"#.utf8))
        XCTAssertEqual(codex, [ModelChoice(id: "gpt-6.2-sol", name: "GPT-6.2-Sol", levels: ["low", "medium"])])
        let claude = ModelCatalog.claude(Data(#"{"data":[{"id":"c","display_name":"C","capabilities":{"image_input":{"supported":true},"effort":{"supported":true,"low":{"supported":true},"max":{"supported":false}}}}]}"#.utf8))
        XCTAssertEqual(claude, [ModelChoice(id: "c", name: "C", levels: ["low"])])
        let gemini = ModelCatalog.gemini(Data(#"{"models":[{"name":"models/gemini-4-carbon","displayName":"Gemini Carbon","thinking":true,"supportedGenerationMethods":["generateContent"]},{"name":"models/gemini-4-neon","thinking":true,"supportedGenerationMethods":["generateContent"]},{"name":"models/gemini-embedding-2","supportedGenerationMethods":["embedContent"]}]}"#.utf8))
        XCTAssertEqual(gemini.map(\.levels), [["low", "medium", "high"], ["low", "medium", "high", "xhigh"]])
        XCTAssertEqual(ModelProvider.label("gpt-6.2-sol", "medium"), "gpt-6.2-sol, medium thinking")
        XCTAssertEqual(ModelProvider.codex.defaultModel, "gpt-6.1-terra")
        XCTAssertEqual(ModelProvider.codex.defaultEffort, "high")
    }

    func testCodexCanOnlyAnswer() {
        for feature in ["code_mode_host", "shell_tool", "unified_exec", "apps", "plugins", "multi_agent"] { XCTAssertTrue(ModelClient.codexLocks.contains("features.\(feature)=false"), feature) }
    }

    func testClaudeIsReachedOnlyByItsAPI() {
        XCTAssertEqual(ModelProvider.allCases, [.codex, .claude, .gemini])
        // Claude Code was once a choice and is still in some people's settings.
        let saved = UserDefaults.standard.string(forKey: ModelProvider.providerKey)
        defer { UserDefaults.standard.set(saved, forKey: ModelProvider.providerKey) }
        UserDefaults.standard.set("claudeCode", forKey: ModelProvider.providerKey)
        XCTAssertTrue(ModelProvider.allCases.contains(.current))
    }

    func testNothingIsSentToAModelWithoutAMathEngine() async throws {
        // Port 9 answers nothing, so an engine that asked the model first would fail with another reason.
        var engine = Engine(provider: .gemini, backend: .automatic)
        engine.client = ModelClient(.gemini, base: URL(string: "http://127.0.0.1:9"), key: "none")
        engine.requireMathEngine = { _, _ in throw QuodError("no engine") }
        let selection = Selection(clipboardText: "1 + 1 = 2")
        let report = Report(plan: Plan(latex: [], context: [], steps: [], missing: [], model: ""), results: [], script: "", limits: [], kernel: "", seconds: 0)
        for ask in [{ _ = try await engine.check(selection) }, { _ = try await engine.plot(selection) }, { _ = try await engine.refine(report, instruction: "x > 0") }] as [() async throws -> Void] {
            do { try await ask(); XCTFail("It went on") } catch { XCTAssertEqual(error.localizedDescription, "no engine") }
        }
    }

    func testWhichMathEngineIsRequired() async throws {
        func works(_ preference: MathBackendPreference, wolfram: Bool, sympy: Bool) async -> Bool {
            (try? await MathBackendPreference.requireEngine(preference, forPlot: false, wolfram: { wolfram ? nil : "None." }, sympy: { sympy })) != nil
        }
        for wolfram in [true, false] {
            for sympy in [true, false] {
                let found = [await works(.automatic, wolfram: wolfram, sympy: sympy), await works(.wolfram, wolfram: wolfram, sympy: sympy), await works(.sympy, wolfram: wolfram, sympy: sympy)]
                XCTAssertEqual(found, [wolfram || sympy, wolfram, sympy])
            }
        }
    }

    func testPDFAddresses() {
        XCTAssertTrue(PaperFinder.looksLikePDF(URL(string: "https://arxiv.org/pdf/1234.5678")!))
        XCTAssertTrue(PaperFinder.looksLikePDF(URL(string: "https://x.org/a/B.PDF?download=1")!))
        XCTAssertFalse(PaperFinder.looksLikePDF(URL(string: "https://arxiv.org/abs/1234.5678")!))
    }

    func testSafariAddressFieldAndPages() {
        XCTAssertEqual(Accessible.fullAddress("https://arxiv.org/pdf/1234.5678v1")?.absoluteString, "https://arxiv.org/pdf/1234.5678v1")
        XCTAssertEqual(Accessible.fullAddress("file:///Users/me/a%20paper.pdf")?.isFileURL, true)
        for text in ["", "arxiv.org", "arxiv.org/pdf/1234.5678", "inflation spectral index", "https://", "javascript:alert(1)"] {
            XCTAssertNil(Accessible.fullAddress(text), text)
        }
        XCTAssertTrue(Accessible.isPage(role: "AXPage", names: [nil, nil]))
        XCTAssertTrue(Accessible.isPage(role: "AXGroup", names: ["Page 12", nil]))
        XCTAssertFalse(Accessible.isPage(role: "AXGroup", names: ["Page 12 of 30", "Homepage"]))
    }
}

/// These start a Wolfram kernel, and are left out where there is none.
final class KernelTests: XCTestCase {
    func testAKernelThatWorksSaysWhichVersionItIs() async throws {
        let kernel = try XCTUnwrap(WolframRunner.kernels.first, "No Wolfram kernel")
        let (version, problem) = await WolframRunner.test(kernel)
        XCTAssertEqual(version?.first?.isNumber, true, problem)
    }

    private func verdicts(_ steps: [(String, String)], _ context: [ContextItem] = []) async throws -> [StepResult] {
        try XCTSkipIf(WolframRunner.kernels.isEmpty, "No Wolfram kernel")
        let planned = steps.enumerated().map { PlannedStep(id: $0.offset + 1, left: $0.element.0, right: $0.element.1) }
        return try await Checker.run(steps: planned, context: context, missing: [], with: WolframRunner()).results
    }
    private func domain(_ code: String, _ grounding: Grounding = .paper(page: 1)) -> ContextItem {
        ContextItem(id: code, kind: .domain, latex: code, wolfram: code, grounding: grounding)
    }
    private func definition(_ symbol: String, _ value: String, _ parameters: [String] = []) -> ContextItem {
        ContextItem(id: symbol, kind: .definition, latex: symbol, symbol: symbol, parameters: parameters, wolfram: value, grounding: .paper(page: 1))
    }

    func testRightAndWrongSteps() async throws {
        let found = try await verdicts([
            ("(a+b)^2", "a^2+2 a b+b^2"), ("Sqrt[x^2]", "x"), ("D[x Exp[-m x], x]", "(1+m x) Exp[-m x]"), ("x+1", "x+1"),
            ("6.6*^-34 BesselJ[1/3,m]", "3.3*^-34 BesselJ[1/3,m]"), ("Integrate[Exp[-m x^2],{x,-Infinity,Infinity}]", "Sqrt[Pi/m]"),
        ], [domain("m > 0")])
        XCTAssertEqual(found.map(\.verdict), [.verified, .conditional, .wrong, .unchecked, .wrong, .verified])
        XCTAssertTrue(found[1].finding.contains("x\\geq 0"))
    }

    func testWolframSolvesAListedEquationAndShowsWhatItWasGiven() async throws {
        try XCTSkipIf(WolframRunner.kernels.isEmpty, "No Wolfram kernel")
        func step(_ id: Int, _ formula: String) -> PlannedStep {
            var step = PlannedStep(id: id, left: "h", right: formula)
            step.equations = ["e"]
            return step
        }
        let motion = ContextItem(id: "e", kind: .relation, latex: "", wolfram: "m (D[x[t], {t, 2}] + g D[x[t], t] + v^2 x[t]) == f Exp[-I w t]", grounding: .notFound)
        let ansatz = ContextItem(id: "x", kind: .definition, latex: "", symbol: "x", parameters: ["t"], wolfram: "h f Exp[-I w t]", grounding: .notFound)
        let context = [motion, ansatz] + ["m > 0", "g > 0", "v > 0", "Element[w, Reals]", "f != 0"].map { domain($0) }
        let run = try await Checker.run(steps: [step(1, "1/(m (v^2 - w^2 - I g w))"), step(2, "1/(m (v^2 - w^2 + I g w))")],
                                        context: context, missing: [], with: WolframRunner())
        XCTAssertEqual(run.results.map(\.verdict), [.conditional, .needsContext])
        XCTAssertEqual(run.results.map(\.decided), ["True", "False"])
        XCTAssertTrue(run.results.allSatisfy { $0.statement.contains("Resolve[ForAll[{") }, run.results[0].statement)
        // The statement is the listed lines as they are: definitions bound, the rest the condition, the formula what they imply.
        let asked = Checker.laidOut(run.results[0].statement)
        XCTAssertTrue(run.results[0].asWritten, asked)
        for line in ["With[{", "x = Function[{t}, h*f*Exp[", "m > 0 &&", "Element[w, Reals] &&", "m*(D[x[t], {t, 2}]", "h == "] {
            XCTAssertTrue(asked.contains(line), "\(line) is missing from\n\(asked)")
        }
        // Solving only shows what a wrong formula should have been.
        XCTAssertTrue(run.results[0].solved.isEmpty && !run.results[1].solved.isEmpty)
        XCTAssertTrue(run.shown[motion.code]?.contains("x''(t)") == true || run.shown[motion.code]?.contains("\\partial") == true, run.shown[motion.code] ?? "")
        XCTAssertEqual(context.compactMap { run.shown[$0.code] }.count, context.count, "Everything listed is drawn from what ran")
        let off = try await Checker.run(steps: [step(1, "1/w")], context: [ansatz], missing: [], with: WolframRunner())
        XCTAssertEqual(off.results[0].verdict, .unchecked)
    }

    func testAnyNumberOfEquationsAreSolvedTogether() async throws {
        try XCTSkipIf(WolframRunner.kernels.isEmpty, "No Wolfram kernel")
        func equation(_ id: String, _ code: String) -> ContextItem { ContextItem(id: id, kind: .relation, latex: "", wolfram: code, grounding: .paper(page: 1)) }
        func verdicts(_ ids: [String], _ context: [ContextItem], _ right: String, _ wrong: String) async throws -> [Verdict] {
            let steps = [right, wrong].enumerated().map { offset, formula in
                var step = PlannedStep(id: offset + 1, left: "h", right: formula)
                step.equations = ids
                return step
            }
            return try await Checker.run(steps: steps, context: context, missing: [], with: WolframRunner()).results.map(\.verdict)
        }
        let domains = ["r > 0", "c > 0", "w > 0", "v != 0"].map { domain($0) }
        let algebraic = [equation("a", "v == r j + q/c"), equation("b", "j == -I w q"), equation("d", "q == h c v")]
        let first = try await verdicts(["a", "b", "d"], algebraic + domains, "1/(1 - I w r c)", "1/(1 + I w r c)")
        XCTAssertEqual(first, [.verified, .wrong])

        // With nothing to say that the drive isn't zero, the statement is False there, and that is what gets said.
        var open = PlannedStep(id: 1, left: "h", right: "1/(1 - I w r c)")
        open.equations = ["a", "b", "d"]
        let loose = try await Checker.run(steps: [open], context: algebraic + Array(domains.dropLast()), missing: [], with: WolframRunner()).results[0]
        XCTAssertEqual([loose.decided, loose.verdict.rawValue], ["False", Verdict.conditional.rawValue], loose.finding)
        XCTAssertTrue(loose.finding.contains("v") && loose.finding.contains("\\neq 0"), loose.finding)

        let differential = [equation("a", "r D[p[t], t] + p[t]/c == v Exp[-I w t]"), equation("b", "n[t] == D[p[t], t]"),
                            definition("p", "h c v Exp[-I w t]", ["t"]), definition("n", "a Exp[-I w t]", ["t"])]
        let second = try await verdicts(["a", "b"], differential + domains, "1/(1 - I w r c)", "1/(1 - I w r)")
        XCTAssertEqual(second, [.verified, .wrong])

        // Mathematica 13.2 leaves the transform of a whole equation unexpanded; the Engine works it out.
        guard let engine = WolframRunner.kernels.first(where: { $0.contains("Wolfram Engine") }) else { return }
        let kept = ["wolfram.kernel", "wolfram.kernel.working"].map { ($0, UserDefaults.standard.object(forKey: $0)) }
        defer { for (key, value) in kept { UserDefaults.standard.set(value, forKey: key) } }
        UserDefaults.standard.set(engine, forKey: WolframRunner.kernelKey)
        let transformed = [equation("a", "FourierTransform[r D[p[t], t] + p[t]/c == u[t], t, w]"),
                           equation("b", "h == FourierTransform[p[t], t, w]/(c FourierTransform[u[t], t, w])")]
        let third = try await verdicts(["a", "b"], transformed + domains, "1/(1 - I w r c)", "1/(1 + I w r c)")
        XCTAssertEqual(third, [.verified, .wrong])
    }

    func testTheFormulaUnderTestIsNeverGiven() {
        func item(_ id: String, _ symbol: String, _ code: String, _ parameters: [String]) -> ContextItem {
            ContextItem(id: id, kind: symbol.isEmpty ? .relation : .definition, latex: "", symbol: symbol, parameters: parameters, wolfram: code, grounding: .paper(page: 1))
        }
        func apart(_ equation: String) -> (PlannedStep, [ContextItem]) {
            var steps = [PlannedStep(id: 1, left: "", right: "")]
            steps[0].equations = ["e"]
            var context = [item("x", "x", "g[w] f", []), item("e", "", equation, []), item("g", "g", "1/(a - w)", ["w"])]
            Planner.setClaimsApart(&steps, &context, selected: ["g"])
            return (steps[0], context)
        }
        // Algebraic in it: it is what the step is to show, and is written without its argument wherever it was used.
        let (step, context) = apart("D[x, t] == 1")
        XCTAssertEqual([step.left, step.right], ["g", "1/(a - w)"])
        XCTAssertEqual(context.map(\.wolfram), ["g f", "D[x, t] == 1"])
        // Differentiated by the equations, it has to go into them, and is marked so that it isn't listed.
        let (kept, marked) = apart("D[g[w], w] == g[w]^2")
        XCTAssertEqual(kept.left, "")
        XCTAssertEqual(marked.filter(\.isClaim).map(\.symbol), ["g"])
    }

    func testAFormulaIsPutIntoTheEquationItSolves() async throws {
        try XCTSkipIf(WolframRunner.kernels.isEmpty, "No Wolfram kernel")
        var step = PlannedStep(id: 1, left: "", right: "")
        step.equations = ["e"]
        let equation = ContextItem(id: "e", kind: .relation, latex: "", wolfram: "a D[q[t], t] + q[t] == 0", grounding: .paper(page: 1))
        func verdict(_ formula: String) async throws -> Verdict {
            try await Checker.run(steps: [step], context: [equation, definition("q", formula, ["t"]), domain("a > 0")], missing: [], with: WolframRunner()).results[0].verdict
        }
        let right = try await verdict("Exp[-t/a]"), wrong = try await verdict("Exp[-a t]")
        XCTAssertEqual(right, .verified)
        XCTAssertEqual(wrong, .wrong)
    }

    func testDefinitionsArePutIn() async throws {
        let w = #"Subscript[\[Omega], 0]"#
        let context = [domain("m > 0"), domain("k > 0"), definition(w, "Sqrt[k/m]"), definition("f", #"\[Omega]^2 - \#(w)^2"#, [#"\[Omega]"#])]
        let found = try await verdicts([("m \(w)^2 x", "k x"), (w, "Sqrt[k/m]"), (#"f[2 \#(w)]"#, "3 k/m"), (#"D[\[Omega] \#(w), \[Omega]]"#, w)], context)
        XCTAssertEqual(found.map(\.verdict), [.verified, .byDefinition, .verified, .verified])
        XCTAssertTrue(found[0].readLeft.contains(#"\omega _0"#), found[0].readLeft)
    }

    func testAssumptionsThatClashPassNothing() async throws {
        let direct = try await verdicts([("x", "x+1")], [domain("x > 0"), domain("x < 0")])
        XCTAssertEqual(direct[0].verdict, .unchecked)
        let hidden = try await verdicts([("x", "x+1")], [domain("f[x] > g[x]"), domain("g[x] > h[x]"), domain("h[x] > f[x]")])
        XCTAssertEqual(hidden[0].verdict, .unchecked)
    }

    func testIntegralsAndSumsWolframLeavesAreCheckedWithNumbers() async throws {
        let area = "Integrate[Exp[-t^2 - t^5], {t, 0, x}]", same = "Integrate[2 u Exp[-u^4 - u^10], {u, 0, Sqrt[x]}]"
        let context = [domain("x > 0"), domain("Element[n, PositiveIntegers]")]
        async let integrals = verdicts([(area, same), (area, "(1 + 10^-6) \(same)"), (area, "0")], context)
        async let others = verdicts([
            ("Sum[Sin[k^2]/(k+x), {k, 1, n}]", "Sum[Sin[(j-1)^2]/(j-1+x), {j, 2, n+1}]"), ("Sum[Sin[k^2]/(k+x), {k, 1, n}]", "Sum[Sin[k^2]/(k+x), {k, 1, n+1}]"),
            ("NIntegrate[Exp[-t^2], {t, -Infinity, Infinity}] - Sqrt[Pi]", "0"), ("NIntegrate[Exp[-t^2], {t, -Infinity, Infinity}]", "1.0001 Sqrt[Pi]"),
        ], context)
        let (first, second) = try await (integrals, others)
        XCTAssertEqual(first.map(\.verdict), [.numeric, .wrong, .wrong])
        XCTAssertTrue(first[0].usedLeft.hasPrefix("Integrate["), first[0].usedLeft)
        XCTAssertEqual(second.map(\.verdict), [.numeric, .wrong, .verified, .wrong])
    }

    func testAProofFromAssumptionsThatMayClashIsOnlyConditional() async throws {
        let found = try await verdicts([("BesselJ[1, x]/Abs[BesselJ[1, x]]", "1"), ("(x+1)^2", "x^2+2 x+1")], [domain("BesselJ[1, x] > 2"), domain("Element[x, Reals]")])
        XCTAssertEqual(found.map(\.verdict), [.conditional, .verified])
    }

    func testWhatIsNotInThePaperMakesAResultConditional() async throws {
        let found = try await verdicts([("Sqrt[x^2]", "x"), ("x+x", "2 x")], [domain("x > 0", .notFound)])
        XCTAssertEqual(found.map(\.verdict), [.conditional, .verified])
    }

    func testCodeCannotReachTheMac() async throws {
        do {
            _ = try await verdicts([(#"Import["/etc/hosts"]"#, "1")])
            XCTFail("Import was allowed")
        } catch let refusal as WolframRefusal { XCTAssertTrue(refusal.message.contains("Import")) }
    }
}
