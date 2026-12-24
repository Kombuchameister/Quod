import Foundation

extension Engine {
    /// Gets the maths engine going while the model reads the selection, so that the answer doesn't wait for a kernel to start or for
    /// its graphics to load. It is given a small job of the kind to come, whose result nobody sees. The engine stops when nothing
    /// follows, as it does after any job, and a failure here is left for the real job to meet.
    func prepareMathEngine(forPlot: Bool) {
        Task {
            let name = forPlot ? "plot" : "check"
            switch await resolveBackend(requirePlot: forPlot) {
            case .wolfram:
                guard let code = try? forPlot ? Plotter.rendering(Self.samplePlot) : Checker.script(steps: Self.sampleSteps, context: Self.sampleContext) else { return }
                await WolframRunner.prepare(name, code: code)
            case .sympy:
                await SymPyRunner.prepare(name, request: forPlot ? Plotter.sympyRequest(Self.samplePlot, mode: "plot") : Self.sampleRequest, requirePlot: forPlot)
            }
        }
    }

    /// One step that holds, one that doesn't and one with an integral, as each uses other parts of the engine.
    static let sampleSteps = [
        PlannedStep(id: 1, left: "Sin[x]^2 + Cos[x]^2", right: "1"),
        PlannedStep(id: 2, left: "x", right: "2 x"),
        PlannedStep(id: 3, left: "Integrate[Exp[-t], {t, 0, x}]", right: "1 - Exp[-x]"),
    ]
    static let sampleContext = [ContextItem(id: "x", kind: .domain, latex: "x>0", wolfram: "x > 0", grounding: .user)]
    static let sampleRequest: JSONValue = .object([
        "mode": .string("check"), "definitions": .array([]), "assumptions": .array(sampleContext.map { .string($0.code) }),
        "steps": .array(sampleSteps.map { .object(["left": .string($0.left), "right": .string($0.right)]) }),
    ])
    static let samplePlot = PlotPlan(latex: [], kind: .line, reason: "", curves: [PlotCurve(id: 1, wolfram: "Sin[a x]", label: "Sin[a x]")],
                                     variables: [PlotVariable(id: 1, name: "x", latex: "x", from: "0", to: "10")],
                                     parameters: [PlotParameter(id: 1, name: "a", latex: "a", value: "1", why: "", quote: "", grounding: .user)],
                                     context: [], model: "")
}
