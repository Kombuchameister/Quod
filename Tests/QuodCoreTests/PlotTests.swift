import AppKit
import SwiftUI
import XCTest
@testable import Quod
@testable import QuodCore

/// What a model might answer for the response function of a damped oscillator, without asking one.
private let response = #"""
{"latex": ["\\chi(\\omega)=\\frac{1}{m}\\frac{1}{\\omega_0^2-\\omega^2-i\\gamma\\omega},"], "kind": "line", "reason": "The response against frequency shows the resonance.",
 "curves": [{"wolfram": "1/m 1/(Subscript[\\[Omega], 0]^2 - \\[Omega]^2 - I \\[Gamma] \\[Omega])", "label_wl": "\\[Chi][\\[Omega]]"}],
 "variables": [{"name_wl": "\\[Omega]", "latex": "\\omega", "from_wl": "0", "to_wl": "3 Subscript[\\[Omega], 0]"}],
 "parameters": [{"name_wl": "m", "latex": "m", "value_wl": "1", "why": "Sets the unit of mass.", "quote": "", "page": null},
                {"name_wl": "Subscript[\\[Omega], 0]", "latex": "\\omega_0", "value_wl": "1", "why": "Sets the unit of frequency.", "quote": "", "page": null},
                {"name_wl": "\\[Gamma]", "latex": "\\gamma", "value_wl": "0.1", "why": "Weak damping.", "quote": "the damping rate is one tenth", "page": 1}],
 "context": [{"id": "c1", "kind": "domain", "latex": "\\gamma>0", "symbol_wl": "", "parameters": [], "wolfram": "\\[Gamma] > 0", "source": "inferred", "quote": "", "page": null}],
 "log_x": false, "log_y": false, "need_pages": [], "problem": ""}
"""#

final class PlotTests: XCTestCase {
    private func plan(paper: Paper? = nil) throws -> PlotPlan {
        try PlotPlanner.plan(from: JSONValue.parse(Data(response.utf8)), model: "none", paper: paper, page: 1, screen: "")
    }

    func testAnAnswerBecomesAPlanAndOnlyQuotedValuesCountAsThePapers() throws {
        let plan = try plan(paper: Paper(title: "p", pages: ["Here the damping rate is one tenth of the frequency."]))
        XCTAssertEqual(plan.kind, .line)
        XCTAssertEqual(plan.parameters.map(\.grounding), [.notFound, .notFound, .paper(page: 1)])
        XCTAssertEqual(plan.context.map(\.grounding), [.notFound])
        XCTAssertThrowsError(try PlotPlanner.plan(from: .object(["problem": .string("No maths.")]), model: "", paper: nil, page: nil, screen: "")) {
            XCTAssertEqual($0.localizedDescription, "No maths.")
        }
        XCTAssertNotNil(PlotPlanner.schema["properties"]?["curves"])
    }

    func testAComplexResponseIsDrawnAsItsTwoParts() async throws {
        try XCTSkipIf(WolframRunner.kernels.isEmpty, "No Wolfram kernel")
        let drawn = try await Plotter.run(plan(), with: WolframRunner())
        XCTAssertEqual(drawn.plotted.count, 2)
        XCTAssertTrue(drawn.plotted[0].hasPrefix("Re[") && drawn.plotted[1].hasPrefix("Im["), "\(drawn.plotted)")
        XCTAssertNotNil(NSImage(data: drawn.image))
        XCTAssertTrue(drawn.notes.contains { $0.contains("real and imaginary") }, "\(drawn.notes)")
        XCTAssertEqual(drawn.tex.count, 1)
    }

    func testEveryKindOfPlotIsDrawn() async throws {
        try XCTSkipIf(WolframRunner.kernels.isEmpty, "No Wolfram kernel")
        let cases: [(PlotKind, [String], [(String, String, String)])] = [
            (.parametric, ["Cos[t]", "Sin[2 t]"], [("t", "0", "2 Pi")]),
            (.parametric, ["Cos[t]", "Sin[t]", "t/5"], [("t", "0", "12")]),
            (.surface, ["Sin[x] Cos[y]"], [("x", "0", "3"), ("y", "0", "3")]),
            (.contour, ["x^2 - Subscript[y, 1]^2"], [("x", "-1", "1"), ("Subscript[y, 1]", "-1", "1")]),
            (.density, ["Exp[-x^2 - y^2]"], [("x", "-2", "2"), ("y", "-2", "2")]),
            (.vector, ["-y", "x"], [("x", "-1", "1"), ("y", "-1", "1")]),
            (.implicit, ["x^2 + y^2 == 1"], [("x", "-2", "2"), ("y", "-2", "2")]),
        ]
        for (kind, curves, variables) in cases {
            var plan = try plan()
            (plan.kind, plan.parameters, plan.context) = (kind, [], [])
            plan.curves = curves.enumerated().map { PlotCurve(id: $0.offset + 1, wolfram: $0.element, label: "") }
            plan.variables = variables.enumerated().map { PlotVariable(id: $0.offset + 1, name: $0.element.0, latex: "", from: $0.element.1, to: $0.element.2) }
            let drawn = try await Plotter.run(plan, with: WolframRunner())
            XCTAssertNotNil(NSImage(data: drawn.image), kind.rawValue)
        }
    }

    func testAMissingValueIsNamedAndTheScriptCannotReachTheMac() async throws {
        try XCTSkipIf(WolframRunner.kernels.isEmpty, "No Wolfram kernel")
        var plan = try plan()
        plan.parameters.removeAll { $0.name == "m" }
        do { _ = try await Plotter.run(plan, with: WolframRunner()); XCTFail("drawn without a mass") }
        catch let refusal as WolframRefusal { XCTAssertTrue(refusal.message.contains("m."), refusal.message) }
        plan = try self.plan()
        plan.curves[0].wolfram = "Run[\"true\"]"
        do { _ = try await Plotter.run(plan, with: WolframRunner()); XCTFail("ran a command") }
        catch let refusal as WolframRefusal { XCTAssertTrue(refusal.message.contains("Not allowed"), refusal.message) }
    }

    /// The window as it looks for the response function; QUOD_SNAPSHOT=<file.png> keeps the picture.
    @MainActor
    func testPlotWindowDraws() async throws {
        try XCTSkipIf(WolframRunner.kernels.isEmpty, "No Wolfram kernel")
        let planned = try plan()
        let drawn = try await Plotter.run(planned, with: WolframRunner())
        let model = PlotModel(finder: PaperFinder())
        model.report = PlotReport(plan: planned, image: drawn.image, tex: drawn.tex, plotted: drawn.plotted, notes: drawn.notes,
                                  script: try Plotter.script(planned), paperTitle: "A paper", page: 1, limits: [], kernel: "Wolfram", seconds: 9)
        model.phase = .done
        let view = NSHostingView(rootView: PlotView(model: model).background(Color(nsColor: .windowBackgroundColor)))
        view.frame = CGRect(x: 0, y: 0, width: 520, height: 900)
        let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
        let picture = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: picture)
        if let path = ProcessInfo.processInfo.environment["QUOD_SNAPSHOT"] {
            try picture.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        }
    }

    func testPlotLabelsRestoreSubscriptsAndCapSymbols() async throws {
        try XCTSkipIf(WolframRunner.kernels.isEmpty, "No Wolfram kernel")
        var surface = try plan()
        surface.kind = .surface
        surface.curves = [PlotCurve(id: 1, wolfram: "-2 J (Cos[a Subscript[k, x]] + Cos[a Subscript[k, y]])", label: "capE[Subscript[k, x], Subscript[k, y]]")]
        surface.variables = [
            PlotVariable(id: 1, name: "Subscript[k, x]", latex: "k_x", from: "-Pi/a", to: "Pi/a"),
            PlotVariable(id: 2, name: "Subscript[k, y]", latex: "k_y", from: "-Pi/a", to: "Pi/a"),
        ]
        surface.parameters = [
            PlotParameter(id: 1, name: "J", latex: "J", value: "1", why: "", quote: "", grounding: .paper(page: 1)),
            PlotParameter(id: 2, name: "a", latex: "a", value: "1", why: "", quote: "", grounding: .paper(page: 1)),
        ]
        surface.context = []
        let drawn = try await Plotter.run(surface, with: WolframRunner())
        XCTAssertNotNil(NSImage(data: drawn.image))
        if let path = ProcessInfo.processInfo.environment["QUOD_SURFACE_SNAPSHOT"] {
            try drawn.image.write(to: URL(fileURLWithPath: path))
        }

        var capCurve = try plan()
        capCurve.kind = .line
        capCurve.curves = [PlotCurve(id: 1, wolfram: "capC / (1 + x^2)", label: "capC")]
        capCurve.variables = [PlotVariable(id: 1, name: "x", latex: "x", from: "-2", to: "2")]
        capCurve.parameters = [PlotParameter(id: 1, name: "capC", latex: "C", value: "1", why: "", quote: "", grounding: .notFound)]
        capCurve.context = []
        let drawnCap = try await Plotter.run(capCurve, with: WolframRunner())
        XCTAssertNotNil(NSImage(data: drawnCap.image))
        XCTAssertEqual(drawnCap.tex.count, 1)
        XCTAssertTrue(drawnCap.tex[0].contains("C"), drawnCap.tex[0])
        XCTAssertFalse(drawnCap.tex[0].contains("capC"), drawnCap.tex[0])
    }

    func testSpaceMovesTheSelectionWithoutResizingItAndStopsAtTheEdges() {
        let bounds = CGRect(x: 0, y: 0, width: 400, height: 300)
        var drag = DragSelection(at: CGPoint(x: 50, y: 50))
        drag.drag(to: CGPoint(x: 150, y: 100), moving: false, within: bounds)
        drag.drag(to: CGPoint(x: 170, y: 130), moving: true, within: bounds)
        XCTAssertEqual(drag.rect, CGRect(x: 70, y: 80, width: 100, height: 50))
        drag.drag(to: CGPoint(x: 180, y: 140), moving: false, within: bounds)
        XCTAssertEqual(drag.rect, CGRect(x: 70, y: 80, width: 110, height: 60))
        drag.drag(to: CGPoint(x: 0, y: 0), moving: true, within: bounds)
        XCTAssertEqual(drag.rect, CGRect(x: 0, y: 0, width: 110, height: 60))
        drag.drag(to: CGPoint(x: 900, y: 900), moving: true, within: bounds)
        XCTAssertEqual(drag.rect, CGRect(x: 290, y: 240, width: 110, height: 60))
    }
}
