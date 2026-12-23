import AppKit
import Foundation
import XCTest
@testable import QuodCore

final class SymPyUnitTests: XCTestCase {
    func testMathBackendPreferenceDefaultsAndPersists() {
        let key = MathBackendPreference.preferenceKey
        let prev = UserDefaults.standard.object(forKey: key)
        defer { UserDefaults.standard.set(prev, forKey: key) }

        UserDefaults.standard.removeObject(forKey: key)
        XCTAssertEqual(MathBackendPreference.current, .automatic)

        MathBackendPreference.current = .sympy
        XCTAssertEqual(MathBackendPreference.current, .sympy)
        MathBackendPreference.current = .wolfram
        XCTAssertEqual(MathBackendPreference.current, .wolfram)
        MathBackendPreference.current = .automatic
        XCTAssertEqual(MathBackendPreference.current, .automatic)
    }

    func testActiveMathBackendProperties() {
        XCTAssertEqual(ActiveMathBackend.wolfram.displayName, "Wolfram")
        XCTAssertEqual(ActiveMathBackend.wolfram.scriptTitle, "Wolfram Script")
        XCTAssertEqual(ActiveMathBackend.wolfram.fileExtension, "wl")
        XCTAssertEqual(ActiveMathBackend.wolfram.openActionTitle, "Open in Mathematica")
        XCTAssertEqual(ActiveMathBackend.wolfram.workingTitle, "Wolfram's Working")

        XCTAssertEqual(ActiveMathBackend.sympy.displayName, "SymPy")
        XCTAssertEqual(ActiveMathBackend.sympy.scriptTitle, "SymPy Script")
        XCTAssertEqual(ActiveMathBackend.sympy.fileExtension, "py")
        XCTAssertEqual(ActiveMathBackend.sympy.openActionTitle, "Open .py Script")
        XCTAssertEqual(ActiveMathBackend.sympy.workingTitle, "SymPy's Working")
    }

    func testLegacyReportAndPlotReportDecodeWithoutBackendField() throws {
        let legacyReportJSON = #"""
        {
          "plan": {"latex": ["x=1"], "context": [], "steps": [], "missing": [], "model": "m", "defines": "x"},
          "results": [],
          "script": "",
          "effort": "",
          "limits": [],
          "kernel": "Wolfram",
          "seconds": 1.0,
          "shown": {}
        }
        """#
        let report = try JSONDecoder().decode(Report.self, from: Data(legacyReportJSON.utf8))
        XCTAssertNil(report.backend)

        let legacyPlotJSON = #"""
        {
          "plan": {"latex": ["y=x"], "kind": "line", "reason": "r", "curves": [], "variables": [], "parameters": [], "context": [], "logX": false, "logY": false, "model": "m"},
          "image": "",
          "tex": [],
          "plotted": [],
          "notes": [],
          "script": "",
          "limits": [],
          "effort": "",
          "kernel": "Wolfram",
          "seconds": 1.0
        }
        """#
        let plot = try JSONDecoder().decode(PlotReport.self, from: Data(legacyPlotJSON.utf8))
        XCTAssertNil(plot.backend)
    }

    func testStandaloneSymPyScriptsAreGeneratedCleanly() {
        let step = PlannedStep(id: 1, left: "(a+b)^2", right: "a^2+2 a b+b^2")
        let dom = ContextItem(id: "d1", kind: .domain, latex: "a>0", wolfram: "a > 0", grounding: .paper(page: 1))
        let checkScript = SymPyRunner.standaloneCheckScript(steps: [step], context: [dom])
        XCTAssertTrue(checkScript.contains("from sympy import"))
        XCTAssertTrue(checkScript.contains("simplify(Eq("))
        XCTAssertFalse(checkScript.contains("sympy_check"))
        XCTAssertFalse(checkScript.contains("wl_to_sympy"))

        let plan = PlotPlan(
            latex: ["\\sin(x)"],
            kind: .line,
            reason: "Wave",
            curves: [PlotCurve(id: 1, wolfram: "Sin[k x]", label: "y")],
            variables: [PlotVariable(id: 1, name: "x", latex: "x", from: "0", to: "2 Pi")],
            parameters: [PlotParameter(id: 1, name: "k", latex: "k", value: "1", why: "", quote: "", grounding: .notFound)],
            context: [dom],
            logX: false,
            logY: false,
            model: "m"
        )
        let plotScript = SymPyRunner.standalonePlotScript(plan)
        XCTAssertTrue(plotScript.contains("matplotlib.pyplot"))
        XCTAssertTrue(plotScript.contains("sin(k x)") || plotScript.contains("expr_1"))
        XCTAssertFalse(plotScript.contains("sympy_plot"))
    }
}

/// Live sandboxed SymPy kernel tests. Skipped cleanly when SymPy is not installed locally.
final class SymPyKernelTests: XCTestCase {
    private func requireSymPy(plot: Bool = false) async throws -> String {
        guard let resolved = await SymPyRunner.resolvePython(requirePlot: plot) else {
            throw XCTSkip("SymPy environment not installed")
        }
        return resolved.path
    }

    private func verdicts(_ steps: [(String, String)], _ context: [ContextItem] = []) async throws -> [StepResult] {
        _ = try await requireSymPy(plot: false)
        let planned = steps.enumerated().map { PlannedStep(id: $0.offset + 1, left: $0.element.0, right: $0.element.1) }
        return try await Checker.run(steps: planned, context: context, missing: [], with: SymPyRunner()).results
    }

    private func domain(_ code: String, _ grounding: Grounding = .paper(page: 1)) -> ContextItem {
        ContextItem(id: code, kind: .domain, latex: code, wolfram: code, grounding: grounding)
    }

    private func definition(_ symbol: String, _ value: String, _ parameters: [String] = []) -> ContextItem {
        ContextItem(id: symbol, kind: .definition, latex: symbol, symbol: symbol, parameters: parameters, wolfram: value, grounding: .paper(page: 1))
    }

    private func samplePlotPlan() -> PlotPlan {
        PlotPlan(
            latex: [#"\chi(\omega)=\frac{1}{m}\frac{1}{\omega_0^2-\omega^2-i\gamma\omega}"#],
            kind: .line,
            reason: "The response against frequency shows the resonance.",
            curves: [PlotCurve(id: 1, wolfram: #"1/m 1/(Subscript[\[Omega], 0]^2 - \[Omega]^2 - I \[Gamma] \[Omega])"#, label: #"\[Chi][\[Omega]]"#)],
            variables: [PlotVariable(id: 1, name: #"\[Omega]"#, latex: #"\omega"#, from: "0", to: #"3 Subscript[\[Omega], 0]"#)],
            parameters: [
                PlotParameter(id: 1, name: "m", latex: "m", value: "1", why: "", quote: "", grounding: .notFound),
                PlotParameter(id: 2, name: #"Subscript[\[Omega], 0]"#, latex: #"\omega_0"#, value: "1", why: "", quote: "", grounding: .notFound),
                PlotParameter(id: 3, name: #"\[Gamma]"#, latex: #"\gamma"#, value: "0.1", why: "", quote: "", grounding: .paper(page: 1)),
            ],
            context: [domain(#"\[Gamma] > 0"#, .notFound)],
            logX: false,
            logY: false,
            model: "none"
        )
    }

    func testSymPyRightAndWrongSteps() async throws {
        let found = try await verdicts([
            ("(a+b)^2", "a^2+2 a b+b^2"),
            ("Sqrt[x^2]", "x"),
            ("D[x Exp[-m x], x]", "(1+m x) Exp[-m x]"),
            ("x+1", "x+1"),
            ("6.6*^-34 BesselJ[1/3, m]", "3.3*^-34 BesselJ[1/3, m]"),
            ("Integrate[Exp[-m x^2], {x, -Infinity, Infinity}]", "Sqrt[Pi/m]"),
        ], [domain("m > 0")])
        XCTAssertEqual(found.map(\.verdict), [.verified, .conditional, .wrong, .unchecked, .wrong, .verified])
        XCTAssertTrue(found[1].finding.contains(#"x \geq 0"#) || found[1].finding.contains(#"x\geq 0"#), found[1].finding)
    }

    func testSymPyCounterexampleDiagnostics() async throws {
        let found = try await verdicts([
            ("a - b", "b - a"),
            ("2 x^2", "x^2"),
            ("x + 5", "x"),
        ])
        XCTAssertEqual(found.map(\.verdict), [.wrong, .wrong, .wrong])
        XCTAssertTrue(found[0].finding.contains("opposite signs"), found[0].finding)
        XCTAssertTrue(found[1].finding.contains("constant factor") && found[1].finding.contains("2"), found[1].finding)
        XCTAssertTrue(found[2].finding.contains("constant offset") && found[2].finding.contains("5"), found[2].finding)
    }

    func testSymPyDefinitionsAndSubscripts() async throws {
        let w = #"Subscript[\[Omega], 0]"#
        let context = [domain("m > 0"), domain("k > 0"), definition(w, "Sqrt[k/m]"), definition("f", #"\[Omega]^2 - \#(w)^2"#, [#"\[Omega]"#])]
        let found = try await verdicts([
            ("m \(w)^2 x", "k x"),
            (w, "Sqrt[k/m]"),
            (#"f[2 \#(w)]"#, "3 k/m"),
            (#"D[\[Omega] \#(w), \[Omega]]"#, w),
        ], context)
        XCTAssertEqual(found.map(\.verdict), [.verified, .byDefinition, .verified, .verified])
        XCTAssertTrue(found[0].readLeft.contains(#"\omega_{0}"#) || found[0].readLeft.contains(#"\omega _0"#), found[0].readLeft)
    }

    func testSymPySolvesListedEquationsAndNonVanishingCondition() async throws {
        _ = try await requireSymPy(plot: false)
        func step(_ id: Int, _ formula: String, _ eqs: [String]) -> PlannedStep {
            var s = PlannedStep(id: id, left: "h", right: formula)
            s.equations = eqs
            return s
        }
        let motion = ContextItem(id: "e", kind: .relation, latex: "", wolfram: "m (D[x[t], {t, 2}] + g D[x[t], t] + v^2 x[t]) == f Exp[-I w t]", grounding: .notFound)
        let ansatz = ContextItem(id: "x", kind: .definition, latex: "", symbol: "x", parameters: ["t"], wolfram: "h f Exp[-I w t]", grounding: .notFound)
        let ctx = [motion, ansatz] + ["m > 0", "g > 0", "v > 0", "Element[w, Reals]", "f != 0"].map { domain($0) }
        let run = try await Checker.run(
            steps: [step(1, "1/(m (v^2 - w^2 - I g w))", ["e"]), step(2, "1/(m (v^2 - w^2 + I g w))", ["e"])],
            context: ctx,
            missing: [],
            with: SymPyRunner()
        )
        XCTAssertEqual(run.results.map(\.verdict), [.conditional, .needsContext])
        XCTAssertEqual(run.results.map(\.decided), ["True", "False"])
        XCTAssertTrue(run.results[0].solved.isEmpty && !run.results[1].solved.isEmpty)

        // Multi-equation algebraic system + missing non-vanishing condition
        let domains = ["r > 0", "c > 0", "w > 0", "v != 0"].map { domain($0) }
        let algebraic = [
            ContextItem(id: "a", kind: .relation, latex: "", wolfram: "v == r j + q/c", grounding: .paper(page: 1)),
            ContextItem(id: "b", kind: .relation, latex: "", wolfram: "j == -I w q", grounding: .paper(page: 1)),
            ContextItem(id: "d", kind: .relation, latex: "", wolfram: "q == h c v", grounding: .paper(page: 1)),
        ]
        let algRes = try await Checker.run(
            steps: [step(1, "1/(1 - I w r c)", ["a", "b", "d"]), step(2, "1/(1 + I w r c)", ["a", "b", "d"])],
            context: algebraic + domains,
            missing: [],
            with: SymPyRunner()
        ).results
        XCTAssertEqual(algRes.map(\.verdict), [.verified, .wrong])

        let loose = try await Checker.run(
            steps: [step(1, "1/(1 - I w r c)", ["a", "b", "d"])],
            context: algebraic + Array(domains.dropLast()),
            missing: [],
            with: SymPyRunner()
        ).results[0]
        XCTAssertEqual(loose.verdict, .conditional, loose.finding)
        XCTAssertTrue(loose.finding.contains("v") && loose.finding.contains(#"\neq 0"#), loose.finding)

        // ODE substitution check (empty left/right)
        var odeStep = PlannedStep(id: 1, left: "", right: "")
        odeStep.equations = ["ode"]
        let ode = ContextItem(id: "ode", kind: .relation, latex: "", wolfram: "a D[q[t], t] + q[t] == 0", grounding: .paper(page: 1))
        let odeRight = try await Checker.run(steps: [odeStep], context: [ode, definition("q", "Exp[-t/a]", ["t"]), domain("a > 0")], missing: [], with: SymPyRunner()).results[0]
        let odeWrong = try await Checker.run(steps: [odeStep], context: [ode, definition("q", "Exp[-a t]", ["t"]), domain("a > 0")], missing: [], with: SymPyRunner()).results[0]
        XCTAssertEqual(odeRight.verdict, .verified)
        XCTAssertEqual(odeWrong.verdict, .wrong)
    }

    func testSymPyFourierTransformSystem() async throws {
        _ = try await requireSymPy(plot: false)
        let domains = ["r > 0", "c > 0", "w > 0", "v != 0"].map { domain($0) }
        let transformed = [
            ContextItem(id: "a", kind: .relation, latex: "", wolfram: "FourierTransform[r D[p[t], t] + p[t]/c == u[t], t, w]", grounding: .paper(page: 1)),
            ContextItem(id: "b", kind: .relation, latex: "", wolfram: "h == FourierTransform[p[t], t, w]/(c FourierTransform[u[t], t, w])", grounding: .paper(page: 1)),
        ]
        var right = PlannedStep(id: 1, left: "h", right: "1/(1 - I w r c)")
        right.equations = ["a", "b"]
        var wrong = PlannedStep(id: 2, left: "h", right: "1/(1 + I w r c)")
        wrong.equations = ["a", "b"]
        let res = try await Checker.run(steps: [right, wrong], context: transformed + domains, missing: [], with: SymPyRunner()).results
        XCTAssertEqual(res.map(\.verdict), [.verified, .wrong])
    }

    func testSymPyAssumptionsConsistencyAndUngroundedDowngrade() async throws {
        let direct = try await verdicts([("x", "x+1")], [domain("x > 0"), domain("x < 0")])
        XCTAssertEqual(direct[0].verdict, .unchecked)

        let cyclic = try await verdicts([("x", "x+1")], [domain("f[x] > g[x]"), domain("g[x] > h[x]"), domain("h[x] > f[x]")])
        XCTAssertEqual(cyclic[0].verdict, .unchecked)

        let suspect = try await verdicts([
            ("BesselJ[1, x]/Abs[BesselJ[1, x]]", "1"),
            ("(x+1)^2", "x^2+2 x+1"),
        ], [domain("BesselJ[1, x] > 2"), domain("Element[x, Reals]")])
        XCTAssertEqual(suspect.map(\.verdict), [.conditional, .verified])

        let ungrounded = try await verdicts([("Sqrt[x^2]", "x"), ("x+x", "2 x")], [domain("x > 0", .notFound)])
        XCTAssertEqual(ungrounded.map(\.verdict), [.conditional, .verified])
    }

    func testSymPyInertIntegralsAndSums() async throws {
        let area = "Integrate[Exp[-t^2 - t^5], {t, 0, x}]"
        let same = "Integrate[2 u Exp[-u^4 - u^10], {u, 0, Sqrt[x]}]"
        let ctx = [domain("x > 0"), domain("Element[n, PositiveIntegers]")]
        let res = try await verdicts([
            (area, same),
            (area, "0"),
            ("Sum[Sin[k^2]/(k+x), {k, 1, n}]", "Sum[Sin[(j-1)^2]/(j-1+x), {j, 2, n+1}]"),
            ("Sum[Sin[k^2]/(k+x), {k, 1, n}]", "Sum[Sin[k^2]/(k+x), {k, 1, n+1}]"),
            ("NIntegrate[Exp[-t^2], {t, -Infinity, Infinity}] - Sqrt[Pi]", "0"),
        ], ctx)
        XCTAssertEqual(res.map(\.verdict), [.numeric, .wrong, .numeric, .wrong, .verified])
    }

    func testSymPySandboxBlocksForbiddenSymbols() async throws {
        _ = try await requireSymPy(plot: false)
        for bad in [#"Import["/etc/hosts"]"#, #"Run["true"]"#] {
            do {
                _ = try await verdicts([(bad, "1")])
                XCTFail("Forbidden expression was allowed: \(bad)")
            } catch let refusal as WolframRefusal {
                XCTAssertTrue(refusal.message.contains("Not allowed"), refusal.message)
            }
        }
    }

    func testWarmSymPyPoolReusesAndShutsDownOnIdle() async throws {
        let py = try await requireSymPy(plot: false)
        let pool = WarmSymPyPool(idleTimeout: 1.0)
        defer { Task { await pool.shutdown() } }

        let req: JSONValue = .object(["mode": .string("ping")])
        let first = try await pool.run(request: req, on: py, timeLimit: 20)
        XCTAssertFalse(first.version.isEmpty)
        let runningAfterFirst = await pool.isRunning
        XCTAssertTrue(runningAfterFirst)

        let second = try await pool.run(request: req, on: py, timeLimit: 20)
        XCTAssertEqual(second.version, first.version)

        try await Task.sleep(for: .milliseconds(1500))
        let runningAfterIdle = await pool.isRunning
        XCTAssertFalse(runningAfterIdle)
    }

    func testSymPyPlottingAllKindsAndPDFExport() async throws {
        _ = try await requireSymPy(plot: true)
        // Complex response split
        let complexDrawn = try await Plotter.run(samplePlotPlan(), with: SymPyRunner())
        XCTAssertEqual(complexDrawn.plotted.count, 2)
        XCTAssertTrue(complexDrawn.plotted[0].hasPrefix("Re[") && complexDrawn.plotted[1].hasPrefix("Im["), "\(complexDrawn.plotted)")
        XCTAssertNotNil(NSImage(data: complexDrawn.image))
        XCTAssertTrue(complexDrawn.notes.contains { $0.contains("real and imaginary") }, "\(complexDrawn.notes)")

        // All 7 plot kinds
        let cases: [(PlotKind, [String], [(String, String, String)], Bool, Bool)] = [
            (.line, ["Exp[x]"], [("x", "1", "100")], true, true),
            (.parametric, ["Cos[t]", "Sin[2 t]"], [("t", "0", "2 Pi")], false, false),
            (.parametric, ["Cos[t]", "Sin[t]", "t/5"], [("t", "0", "12")], false, false),
            (.surface, ["Sin[x] Cos[y]"], [("x", "0", "3"), ("y", "0", "3")], false, false),
            (.contour, ["x^2 - Subscript[y, 1]^2"], [("x", "-1", "1"), ("Subscript[y, 1]", "-1", "1")], false, false),
            (.density, ["Exp[-x^2 - y^2]"], [("x", "-2", "2"), ("y", "-2", "2")], false, false),
            (.vector, ["-y", "x"], [("x", "-1", "1"), ("y", "-1", "1")], false, false),
            (.implicit, ["x^2 + y^2 == 1"], [("x", "-2", "2"), ("y", "-2", "2")], false, false),
        ]
        for (kind, curves, vars, lx, ly) in cases {
            var p = samplePlotPlan()
            p.kind = kind
            p.parameters = []
            p.context = []
            p.logX = lx
            p.logY = ly
            p.curves = curves.enumerated().map { PlotCurve(id: $0.offset + 1, wolfram: $0.element, label: "") }
            p.variables = vars.enumerated().map { PlotVariable(id: $0.offset + 1, name: $0.element.0, latex: "", from: $0.element.1, to: $0.element.2) }
            let drawn = try await Plotter.run(p, with: SymPyRunner())
            XCTAssertNotNil(NSImage(data: drawn.image), kind.rawValue)
        }

        // Missing parameter named
        var missing = samplePlotPlan()
        missing.parameters.removeAll { $0.name == "m" }
        do {
            _ = try await Plotter.run(missing, with: SymPyRunner())
            XCTFail("Expected missing parameter error")
        } catch let refusal as WolframRefusal {
            XCTAssertTrue(refusal.message.contains("m."), refusal.message)
        }

        // capC restoration
        var cap = samplePlotPlan()
        cap.kind = .line
        cap.curves = [PlotCurve(id: 1, wolfram: "capC / (1 + x^2)", label: "capC")]
        cap.variables = [PlotVariable(id: 1, name: "x", latex: "x", from: "-2", to: "2")]
        cap.parameters = [PlotParameter(id: 1, name: "capC", latex: "C", value: "1", why: "", quote: "", grounding: .notFound)]
        cap.context = []
        let capDrawn = try await Plotter.run(cap, with: SymPyRunner())
        XCTAssertTrue(capDrawn.tex[0].contains("C") && !capDrawn.tex[0].contains("capC"), capDrawn.tex[0])

        // Vector PDF export
        let pdf = try await Plotter.exportPDF(samplePlotPlan(), with: SymPyRunner())
        XCTAssertTrue(pdf.count > 200)
        XCTAssertEqual(String(decoding: pdf.prefix(5), as: UTF8.self), "%PDF-")
    }

    func testEngineRecheckReplotAndPDFWithSymPyBackend() async throws {
        _ = try await requireSymPy(plot: true)
        let engine = Engine(backend: .sympy)
        let step = PlannedStep(id: 1, left: "(x+1)^2", right: "x^2+2 x+1")
        let plan = Plan(latex: ["(x+1)^2 = x^2+2x+1"], context: [], steps: [step], missing: [], model: "test")
        let report = Report(plan: plan, results: [], script: "", paperTitle: nil, page: nil, limits: [], kernel: "", seconds: 0)
        let checked = try await engine.recheck(report)
        XCTAssertEqual(checked.backend, .sympy)
        XCTAssertEqual(checked.overall, .verified)
        XCTAssertTrue(checked.kernel.hasPrefix("SymPy"), checked.kernel)
        XCTAssertTrue(checked.script.contains("from sympy import"), checked.script)
        XCTAssertTrue(checked.script.contains("simplify(Eq("), checked.script)
        XCTAssertFalse(checked.script.contains("sympy_check"), checked.script)

        let plotReport = PlotReport(plan: samplePlotPlan(), image: Data(), tex: [], plotted: [], notes: [], script: "", paperTitle: nil, page: nil, limits: [], kernel: "", seconds: 0)
        let replotted = try await engine.replot(plotReport)
        XCTAssertEqual(replotted.backend, .sympy)
        XCTAssertNotNil(NSImage(data: replotted.image))
        XCTAssertTrue(replotted.script.contains("matplotlib.pyplot"), replotted.script)
        XCTAssertFalse(replotted.script.contains("sympy_plot"), replotted.script)

        let pdf = try await engine.exportPlotPDF(replotted)
        XCTAssertEqual(String(decoding: pdf.prefix(5), as: UTF8.self), "%PDF-")
    }

    func testSymPyStandaloneScriptDeclaresIntegrationVariables() async throws {
        let py = try await requireSymPy(plot: false)
        let steps = [
            PlannedStep(id: 1, left: "Integrate[Exp[-a x^2], {x, -Infinity, Infinity}]", right: "Sqrt[Pi/a]"),
            PlannedStep(id: 2, left: "Sum[j, {j, 1, n}]", right: "n (n + 1)/2"),
        ]
        let context = [domain("a > 0"), domain("Element[n, Integers]"), domain("n > 0")]
        let run = try await Checker.run(steps: steps, context: context, missing: [], with: SymPyRunner())
        let url = FileManager.default.temporaryDirectory.appending(path: "quod-iterators-\(UUID().uuidString).py")
        try run.standaloneScript.write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: py)
        process.arguments = ["-B", url.path]
        let out = Pipe()
        process.standardOutput = out
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, run.standaloneScript)
        XCTAssertEqual(String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self), "True\nTrue\n", run.standaloneScript)
    }

    func testSymPyExactExpressionAndStandaloneScriptExecuteDirectly() async throws {
        let py = try await requireSymPy(plot: false)
        let w0 = #"Subscript[\[Omega], 0]"#
        let step = PlannedStep(
            id: 1,
            left: #"Abs[\[Chi][\[Omega]]]^2"#,
            right: #"1/m^2 1/((\#(w0)^2 - \[Omega]^2)^2 + \[Gamma]^2 \[Omega]^2)"#
        )
        let context: [ContextItem] = [
            definition(#"\[Chi]"#, #"1/(m (\#(w0)^2 - \[Omega]^2 - I \[Gamma] \[Omega]))"#, [#"\[Omega]"#]),
            definition(w0, "Sqrt[k/m]"),
            domain("m > 0"),
            domain("k > 0"),
            domain(#"\[Gamma] > 0"#),
            domain(#"Element[\[Omega], Reals]"#),
        ]
        let engine = Engine(backend: .sympy)
        let plan = Plan(latex: [#"|\chi(\omega)|^2"#], context: context, steps: [step], missing: [], model: "test")
        let report = Report(plan: plan, results: [], script: "", paperTitle: nil, page: nil, limits: [], kernel: "", seconds: 0)
        let checked = try await engine.recheck(report)
        let res = try XCTUnwrap(checked.results.first)

        XCTAssertEqual(res.verdict, .verified, res.finding)
        XCTAssertTrue(res.readLeft.contains(#"\chi"#), res.readLeft)
        XCTAssertFalse(res.readLeft.contains("WL_"), res.readLeft)

        let evaluated = try XCTUnwrap(res.evaluated)
        XCTAssertTrue(evaluated.contains("symbols("), evaluated)
        XCTAssertTrue(evaluated.contains("omega_0 ="), evaluated)
        XCTAssertTrue(evaluated.contains("chi = lambda"), evaluated)
        XCTAssertTrue(evaluated.contains("simplify(Eq(Abs(chi(omega))**2"), evaluated)
        XCTAssertEqual(res.evaluatedResult, "True")

        // Verify the standalone script runs cleanly in vanilla Python with NO Quod modules on PYTHONPATH
        XCTAssertFalse(checked.script.contains("sympy_check"), checked.script)
        XCTAssertFalse(checked.script.contains("wl_to_sympy"), checked.script)
        let tmpDir = FileManager.default.temporaryDirectory.appending(path: "quod-standalone-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let scriptURL = tmpDir.appending(path: "check.py")
        try checked.script.write(to: scriptURL, atomically: true, encoding: .utf8)

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: py)
        proc.arguments = ["-B", scriptURL.path]
        proc.currentDirectoryURL = tmpDir
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        try proc.run()
        proc.waitUntilExit()
        let stdout = String(decoding: outPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        let stderr = String(decoding: errPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(proc.terminationStatus, 0, "stderr: \(stderr)\nscript:\n\(checked.script)")
        XCTAssertEqual(stdout, "True", "script:\n\(checked.script)")
    }
}
