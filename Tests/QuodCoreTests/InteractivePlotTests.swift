import AppKit
import SwiftUI
import XCTest
@testable import Quod
@testable import QuodCore

final class InteractivePlotUnitTests: XCTestCase {
    private func samplePlan(kind: PlotKind = .line) -> PlotPlan {
        PlotPlan(
            latex: [#"y = \sin(x)"#],
            kind: kind,
            reason: "Test plot",
            curves: [PlotCurve(id: 1, wolfram: "Sin[x]", label: "y")],
            variables: [PlotVariable(id: 1, name: "x", latex: "x", from: "0", to: "2 Pi")],
            parameters: [],
            context: [],
            model: "test"
        )
    }

    private func samplePNG() -> Data {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )!
        return rep.representation(using: .png, properties: [:])!
    }

    func testPlotSeriesDataCodableAndLegacyPlotReportDecode() throws {
        let data = PlotSeriesData(
            xLabel: "ω",
            xLatex: #"\omega"#,
            logX: false,
            logY: false,
            xMin: 0,
            xMax: 3,
            yMin: -2,
            yMax: 2,
            series: [
                .init(id: 1, label: "Re(χ)", latex: #"\operatorname{Re}(\chi)"#, segments: [[.init(x: 0, y: 1), .init(x: 1, y: 0)]]),
                .init(id: 2, label: "Im(χ)", latex: #"\operatorname{Im}(\chi)"#, segments: [[.init(x: 0, y: 0), .init(x: 1, y: 1.5)]]),
            ]
        )
        let encoded = try JSONEncoder().encode(data)
        let decoded = try JSONDecoder().decode(PlotSeriesData.self, from: encoded)
        XCTAssertEqual(decoded, data)
        XCTAssertFalse(decoded.isParametric)
        XCTAssertTrue(decoded.hasDrawablePoints)

        // Legacy PlotReport JSON without seriesData decodes cleanly.
        let legacyJSON = #"""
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
        let legacy = try JSONDecoder().decode(PlotReport.self, from: Data(legacyJSON.utf8))
        XCTAssertNil(legacy.seriesData)

        // HistoryStore round-trips seriesData intact.
        let dir = FileManager.default.temporaryDirectory.appending(path: "quod-iplot-history-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = HistoryStore(directory: dir)
        let report = PlotReport(
            plan: samplePlan(), image: samplePNG(), tex: [#"\sin(x)"#], plotted: ["Sin[x]"],
            notes: [], script: "", paperTitle: "p.pdf", page: 1, limits: [], kernel: "Wolfram", seconds: 0.5,
            seriesData: data
        )
        let entry = store.save(plot: report, thumbnail: nil)
        let loaded = try XCTUnwrap(store.load(entry))
        if case .plot(let restored) = loaded.payload {
            XCTAssertEqual(restored.seriesData, data)
        } else {
            XCTFail("Expected plot payload")
        }
    }

    func testParseSeriesDataLineAndParametricAndSanitization() throws {
        let lineJSON = try JSONValue.parse(Data(#"""
        {
          "xLabel": "x",
          "xLatex": "",
          "yLabel": "",
          "yLatex": "",
          "parameterLabel": "",
          "parameterLatex": "",
          "logX": false,
          "logY": false,
          "xMin": 0,
          "xMax": 4,
          "yMin": -1,
          "yMax": 3,
          "series": [
            {
              "label": "C",
              "latex": "\\text{capC}(x)",
              "segments": [
                [[0, 0], [1, 2], [2, null]],
                [[3, 1], [4, 2]],
                [[5, 1]]
              ]
            }
          ]
        }
        """#.utf8))
        let parsedLine = try XCTUnwrap(Plotter.parseSeriesData(from: lineJSON, plan: samplePlan(kind: .line), tidyLatex: true))
        XCTAssertEqual(parsedLine.xLatex, "x")
        XCTAssertFalse(parsedLine.isParametric)
        XCTAssertEqual(parsedLine.series.count, 1)
        XCTAssertEqual(parsedLine.series[0].latex, "C(x)")
        // Segment 0 keeps [0,0],[1,2]; segment 1 keeps [3,1],[4,2]; single-point segment dropped.
        XCTAssertEqual(parsedLine.series[0].segments.count, 2)
        XCTAssertEqual(parsedLine.series[0].segments[0].count, 2)
        XCTAssertEqual(parsedLine.series[0].segments[1].count, 2)

        // Log scale filters non-positive points and falls back bounds cleanly.
        let logJSON = try JSONValue.parse(Data(#"""
        {
          "xLabel": "x",
          "xLatex": "x",
          "logX": true,
          "logY": true,
          "xMin": -1,
          "xMax": 10,
          "yMin": 0,
          "yMax": 100,
          "series": [
            {"label": "f", "latex": "x^2", "segments": [[[0, 0], [1, 1], [2, 4], [10, 100]]]}
          ]
        }
        """#.utf8))
        let parsedLog = try XCTUnwrap(Plotter.parseSeriesData(from: logJSON, plan: samplePlan(kind: .line), tidyLatex: false))
        XCTAssertEqual(parsedLog.series[0].segments[0].count, 3)
        XCTAssertGreaterThan(parsedLog.xMin, 0)
        XCTAssertGreaterThan(parsedLog.yMin, 0)

        // Parametric JSON keeps t values and falls back parameterLatex.
        let paramJSON = try JSONValue.parse(Data(#"""
        {
          "xLabel": "Cos[t]",
          "xLatex": "\\cos t",
          "yLabel": "Sin[t]",
          "yLatex": "\\sin t",
          "parameterLabel": "t",
          "parameterLatex": "",
          "logX": false,
          "logY": false,
          "xMin": -1.1,
          "xMax": 1.1,
          "yMin": -1.1,
          "yMax": 1.1,
          "series": [
            {"label": "path", "latex": "(\\cos t, \\sin t)", "segments": [[[1, 0, 0], [0, 1, 1.5708], [-1, 0, 3.1416]]]}
          ]
        }
        """#.utf8))
        let paramPlan = samplePlan(kind: .parametric)
        let parsedParam = try XCTUnwrap(Plotter.parseSeriesData(from: paramJSON, plan: paramPlan, tidyLatex: false))
        XCTAssertTrue(parsedParam.isParametric)
        XCTAssertEqual(parsedParam.parameterLatex, paramPlan.variables[0].latex)
        XCTAssertEqual(try XCTUnwrap(parsedParam.series[0].segments[0][1].t), 1.5708, accuracy: 1e-4)

        // Empty / invalid JSON returns nil.
        XCTAssertNil(Plotter.parseSeriesData(from: nil, plan: samplePlan(), tidyLatex: false))
        XCTAssertNil(Plotter.parseSeriesData(from: .object(["series": .array([])]), plan: samplePlan(), tidyLatex: false))
    }

    func testPlotChartMathHelpers() throws {
        let lineSeries = PlotSeriesData.Series(
            id: 1,
            label: "f",
            segments: [
                [.init(x: 0, y: 0), .init(x: 2, y: 4)],
                [.init(x: 4, y: 10), .init(x: 6, y: 20)],
            ]
        )
        XCTAssertEqual(try XCTUnwrap(PlotChartMath.interpolateLine(series: lineSeries, atX: 0, logX: false, logY: false)), 0, accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(PlotChartMath.interpolateLine(series: lineSeries, atX: 1, logX: false, logY: false)), 2, accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(PlotChartMath.interpolateLine(series: lineSeries, atX: 5, logX: false, logY: false)), 15, accuracy: 1e-12)
        // Inside discontinuity gap between segments returns nil.
        XCTAssertNil(PlotChartMath.interpolateLine(series: lineSeries, atX: 3, logX: false, logY: false))

        // Log-log interpolation for y = x^2 between (1, 1) and (100, 10000) gives y(10) = 100.
        let logSeries = PlotSeriesData.Series(id: 1, label: "x^2", segments: [[.init(x: 1, y: 1), .init(x: 100, y: 10000)]])
        XCTAssertEqual(try XCTUnwrap(PlotChartMath.interpolateLine(series: logSeries, atX: 10, logX: true, logY: true)), 100, accuracy: 1e-6)

        // Parametric snapping picks closest normalized point.
        let pSeries = PlotSeriesData.Series(
            id: 1,
            label: "path",
            segments: [[.init(x: 0, y: 0, t: 0), .init(x: 1, y: 10, t: 1), .init(x: 2, y: 0, t: 2)]]
        )
        let vp = PlotViewport(xMin: 0, xMax: 2, yMin: 0, yMax: 10)
        let snapped = try XCTUnwrap(PlotChartMath.nearestParametricPoint(in: pSeries, x: 1.05, y: 9.2, viewport: vp))
        XCTAssertEqual(snapped.t, 1)

        // Hiding a tall curve rescales Y bounds to the remaining visible curve.
        let multi = PlotSeriesData(
            xLabel: "x",
            xMin: 0,
            xMax: 10,
            yMin: -100,
            yMax: 100,
            series: [
                .init(id: 1, label: "tall", segments: [[.init(x: 0, y: -100), .init(x: 10, y: 100)]]),
                .init(id: 2, label: "small", segments: [[.init(x: 0, y: 1), .init(x: 10, y: 2)]]),
            ]
        )
        let rescaled = PlotChartMath.visibleBounds(for: multi, hiddenIDs: [1])
        XCTAssertGreaterThan(rescaled.yMin, 0)
        XCTAssertLessThan(rescaled.yMax, 3)
        // All hidden falls back cleanly to default bounds.
        let allHidden = PlotChartMath.visibleBounds(for: multi, hiddenIDs: [1, 2])
        XCTAssertEqual(allHidden.yMin, -100)
        XCTAssertEqual(allHidden.yMax, 100)

        // zoomViewport orders reversed drags and rejects degenerate / non-positive log ranges.
        let zoomed = try XCTUnwrap(PlotChartMath.zoomViewport(from: (x: 5, y: 10), to: (x: 2, y: 1), logX: false, logY: false))
        XCTAssertEqual(zoomed, PlotViewport(xMin: 2, xMax: 5, yMin: 1, yMax: 10))
        XCTAssertNil(PlotChartMath.zoomViewport(from: (x: 2, y: 1), to: (x: 2, y: 5), logX: false, logY: false))
        XCTAssertNil(PlotChartMath.zoomViewport(from: (x: -1, y: 1), to: (x: 2, y: 5), logX: true, logY: false))

        XCTAssertEqual(PlotChartMath.formatCoordinate(0), "0")
        XCTAssertEqual(PlotChartMath.formatCoordinate(-1e-15), "0")
        XCTAssertTrue(PlotChartMath.formatCoordinate(1.5e-5).contains("e"))
        XCTAssertTrue(PlotChartMath.formatTick(2.5).contains("2.5"))
    }

    @MainActor
    func testInteractivePlotViewAndPlotViewRender() throws {
        let lineData = PlotSeriesData(
            xLabel: "ω",
            xLatex: #"\omega"#,
            xMin: 0,
            xMax: 3,
            yMin: -6,
            yMax: 12,
            series: [
                .init(id: 1, label: "Re(χ)", latex: #"\operatorname{Re}(\chi)"#, segments: [[.init(x: 0, y: 1), .init(x: 0.9, y: 5), .init(x: 1.1, y: -5), .init(x: 3, y: -0.1)]]),
                .init(id: 2, label: "Im(χ)", latex: #"\operatorname{Im}(\chi)"#, segments: [[.init(x: 0, y: 0), .init(x: 1.0, y: 10), .init(x: 3, y: 0.05)]]),
            ]
        )
        let paramData = PlotSeriesData(
            xLabel: "cos t",
            xLatex: #"\cos t"#,
            yLabel: "sin 2t",
            yLatex: #"\sin 2t"#,
            parameterLabel: "t",
            parameterLatex: "t",
            xMin: -1.1,
            xMax: 1.1,
            yMin: -1.1,
            yMax: 1.1,
            series: [
                .init(id: 1, label: "cos t, sin 2t", latex: #"(\cos t, \sin 2t)"#, segments: [[.init(x: 1, y: 0, t: 0), .init(x: 0, y: 0, t: 1.57), .init(x: -1, y: 0, t: 3.14), .init(x: 0, y: 0, t: 4.71)]]),
            ]
        )

        for data in [lineData, paramData] {
            let hosting = NSHostingView(rootView: InteractivePlotView(data: data, state: .constant(PlotInteractiveState())))
            hosting.frame = CGRect(x: 0, y: 0, width: 480, height: 360)
            let win = NSWindow(contentRect: hosting.frame, styleMask: .borderless, backing: .buffered, defer: false)
            win.contentView = hosting
            hosting.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            XCTAssertNotNil(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        }

        let model = PlotModel(finder: PaperFinder())
        model.report = PlotReport(
            plan: samplePlan(kind: .line), image: samplePNG(), tex: [#"\sin(x)"#], plotted: ["Sin[x]"],
            notes: [], script: "quodPlot[]", paperTitle: "preview.pdf", page: 1, limits: [], kernel: "Wolfram", seconds: 0.4,
            seriesData: lineData
        )
        model.phase = .done
        let view = NSHostingView(rootView: PlotView(model: model, onPin: {}))
        view.frame = CGRect(x: 0, y: 0, width: 520, height: 760)
        let win = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
        win.contentView = view
        view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertNotNil(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    }

    @MainActor
    func testPlotInteractiveStateAndResetRange() throws {
        var state = PlotInteractiveState()
        XCTAssertFalse(state.isZoomed)
        XCTAssertFalse(state.isModified)

        let vp = PlotViewport(xMin: 0.5, xMax: 1.5, yMin: -2, yMax: 2)
        state.zoomHistory = [PlotViewport(xMin: 0, xMax: 3, yMin: -5, yMax: 5)]
        state.customViewport = vp
        state.hiddenSeriesIDs = [2, 99]
        XCTAssertTrue(state.isZoomed)
        XCTAssertTrue(state.isModified)

        state.resetZoom()
        XCTAssertFalse(state.isZoomed)
        XCTAssertTrue(state.zoomHistory.isEmpty)
        XCTAssertTrue(state.isModified) // hidden series still tracked

        let updatedData = PlotSeriesData(
            xLabel: "x",
            xMin: 0,
            xMax: 3,
            yMin: -5,
            yMax: 5,
            series: [
                .init(id: 1, label: "a", segments: [[.init(x: 0, y: 0), .init(x: 3, y: 1)]]),
                .init(id: 2, label: "b", segments: [[.init(x: 0, y: 1), .init(x: 3, y: 0)]]),
            ]
        )
        state.customViewport = vp
        state.zoomHistory = [PlotViewport(xMin: 0, xMax: 3, yMin: -5, yMax: 5)]
        state.sync(with: updatedData)
        XCTAssertFalse(state.isZoomed)
        XCTAssertTrue(state.zoomHistory.isEmpty)
        XCTAssertEqual(state.hiddenSeriesIDs, [2])

        state.resetAll()
        XCTAssertFalse(state.isModified)

        // PlotModel.canResetRange works even without parameters, and resetRange preserves edited parameters.
        var plan = samplePlan(kind: .line)
        plan.parameters = [PlotParameter(id: 1, name: "a", latex: "a", value: "1", why: "", quote: "", grounding: .notFound)]
        let model = PlotModel(finder: PaperFinder())
        let initialReport = PlotReport(
            plan: plan, image: samplePNG(), tex: [#"\sin(x)"#], plotted: ["Sin[x]"],
            notes: [], script: "quodPlot[]", paperTitle: nil, page: nil, limits: [], kernel: "Wolfram", seconds: 0.1
        )
        model.show(entryID: UUID(), report: initialReport, thumbnail: nil, selection: nil)
        XCTAssertFalse(model.canResetRange)

        model.edit {
            $0.variables[0].from = "1"
            $0.variables[0].to = "3"
            $0.parameters[0].value = "2"
        }
        XCTAssertTrue(model.canResetRange)
        model.resetRange()
        XCTAssertEqual(model.report?.plan.variables[0].from, "0")
        XCTAssertEqual(model.report?.plan.variables[0].to, "2 Pi")
        XCTAssertEqual(model.report?.plan.parameters[0].value, "2")
        model.cancel()

        // Also verify canResetRange detects range edits when parameters is empty.
        let noParamModel = PlotModel(finder: PaperFinder())
        let noParamReport = PlotReport(
            plan: samplePlan(kind: .line), image: samplePNG(), tex: [#"\sin(x)"#], plotted: ["Sin[x]"],
            notes: [], script: "quodPlot[]", paperTitle: nil, page: nil, limits: [], kernel: "Wolfram", seconds: 0.1
        )
        noParamModel.show(entryID: UUID(), report: noParamReport, thumbnail: nil, selection: nil)
        noParamModel.edit { $0.variables[0].from = "0.5" }
        XCTAssertTrue(noParamModel.canResetRange)
    }
}

final class InteractivePlotKernelTests: XCTestCase {
    private func oscillatorPlan() -> PlotPlan {
        PlotPlan(
            latex: [#"\chi(\omega)=\frac{1}{m}\frac{1}{\omega_0^2-\omega^2-i\gamma\omega}"#],
            kind: .line,
            reason: "Response against frequency.",
            curves: [PlotCurve(id: 1, wolfram: #"1/m 1/(Subscript[\[Omega], 0]^2 - \[Omega]^2 - I \[Gamma] \[Omega])"#, label: #"\[Chi][\[Omega]]"#)],
            variables: [PlotVariable(id: 1, name: #"\[Omega]"#, latex: #"\omega"#, from: "0", to: #"3 Subscript[\[Omega], 0]"#)],
            parameters: [
                PlotParameter(id: 1, name: "m", latex: "m", value: "1", why: "", quote: "", grounding: .notFound),
                PlotParameter(id: 2, name: #"Subscript[\[Omega], 0]"#, latex: #"\omega_0"#, value: "1", why: "", quote: "", grounding: .notFound),
                PlotParameter(id: 3, name: #"\[Gamma]"#, latex: #"\gamma"#, value: "0.1", why: "", quote: "", grounding: .paper(page: 1)),
            ],
            context: [],
            model: "none"
        )
    }

    private func simplePlan(kind: PlotKind, curves: [String], vars: [(String, String, String)], logX: Bool = false, logY: Bool = false) -> PlotPlan {
        PlotPlan(
            latex: ["f"],
            kind: kind,
            reason: "test",
            curves: curves.enumerated().map { PlotCurve(id: $0.offset + 1, wolfram: $0.element, label: "") },
            variables: vars.enumerated().map { PlotVariable(id: $0.offset + 1, name: $0.element.0, latex: $0.element.0, from: $0.element.1, to: $0.element.2) },
            parameters: [],
            context: [],
            logX: logX,
            logY: logY,
            model: "none"
        )
    }

    func testWolframSeriesDataForLinePoleLogParametricAndNon2D() async throws {
        try XCTSkipIf(WolframRunner.kernels.isEmpty, "No Wolfram kernel")
        let runner = WolframRunner()

        // Complex oscillator splits into 2 series.
        let osc = try await Plotter.run(oscillatorPlan(), with: runner)
        let oscData = try XCTUnwrap(osc.seriesData)
        XCTAssertEqual(oscData.series.count, 2, "\(oscData.series.map(\.label))")
        XCTAssertTrue(oscData.hasDrawablePoints)
        XCTAssertFalse(oscData.isParametric)
        XCTAssertLessThan(oscData.yMin, oscData.yMax)

        // Pole at x = 1 splits into >= 2 segments with finite clipped bounds.
        let pole = try await Plotter.run(simplePlan(kind: .line, curves: ["1/(x - 1)"], vars: [("x", "0", "2")]), with: runner)
        let poleData = try XCTUnwrap(pole.seriesData)
        XCTAssertGreaterThanOrEqual(poleData.series[0].segments.count, 2, "Pole should split into separate segments")
        XCTAssertTrue(poleData.yMin.isFinite && poleData.yMax.isFinite && (poleData.yMax - poleData.yMin) < 1e4)

        // Log-log line plot stays strictly positive.
        let logPlot = try await Plotter.run(simplePlan(kind: .line, curves: ["x^2"], vars: [("x", "1", "100")], logX: true, logY: true), with: runner)
        let logData = try XCTUnwrap(logPlot.seriesData)
        XCTAssertTrue(logData.logX && logData.logY)
        XCTAssertGreaterThan(logData.xMin, 0)
        XCTAssertGreaterThan(logData.yMin, 0)
        XCTAssertTrue(logData.series[0].segments.allSatisfy { seg in seg.allSatisfy { $0.x > 0 && $0.y > 0 } })

        // 2D parametric returns seriesData with parameter t values.
        let param2D = try await Plotter.run(simplePlan(kind: .parametric, curves: ["Cos[t]", "Sin[2 t]"], vars: [("t", "0", "2 Pi")]), with: runner)
        let paramData = try XCTUnwrap(param2D.seriesData)
        XCTAssertTrue(paramData.isParametric)
        XCTAssertNotNil(paramData.series[0].segments.first?.first?.t)

        // 3D parametric and surface return nil seriesData.
        let param3D = try await Plotter.run(simplePlan(kind: .parametric, curves: ["Cos[t]", "Sin[t]", "t/5"], vars: [("t", "0", "12")]), with: runner)
        XCTAssertNil(param3D.seriesData)
        let surface = try await Plotter.run(simplePlan(kind: .surface, curves: ["Sin[x] Cos[y]"], vars: [("x", "0", "3"), ("y", "0", "3")]), with: runner)
        XCTAssertNil(surface.seriesData)
    }

    func testSymPySeriesDataForLinePoleParametricNon2DAndReplot() async throws {
        guard await SymPyRunner.resolvePython(requirePlot: true) != nil else {
            throw XCTSkip("SymPy plotting environment not installed")
        }
        let runner = SymPyRunner()

        // Complex oscillator splits into 2 series.
        let osc = try await Plotter.run(oscillatorPlan(), with: runner)
        let oscData = try XCTUnwrap(osc.seriesData)
        XCTAssertEqual(oscData.series.count, 2, "\(oscData.series.map(\.label))")
        XCTAssertTrue(oscData.hasDrawablePoints)
        XCTAssertFalse(oscData.isParametric)

        // Pole at x = 1 splits into >= 2 segments with finite clipped bounds.
        let pole = try await Plotter.run(simplePlan(kind: .line, curves: ["1/(x - 1)"], vars: [("x", "0", "2")]), with: runner)
        let poleData = try XCTUnwrap(pole.seriesData)
        XCTAssertGreaterThanOrEqual(poleData.series[0].segments.count, 2, "Pole should split into separate segments")
        XCTAssertTrue(poleData.yMin.isFinite && poleData.yMax.isFinite && (poleData.yMax - poleData.yMin) < 1e4)

        // 2D parametric returns seriesData with t values.
        let param2D = try await Plotter.run(simplePlan(kind: .parametric, curves: ["Cos[t]", "Sin[2 t]"], vars: [("t", "0", "2 Pi")]), with: runner)
        let paramData = try XCTUnwrap(param2D.seriesData)
        XCTAssertTrue(paramData.isParametric)
        XCTAssertNotNil(paramData.series[0].segments.first?.first?.t)

        // 3D parametric and surface return nil seriesData.
        let param3D = try await Plotter.run(simplePlan(kind: .parametric, curves: ["Cos[t]", "Sin[t]", "t/5"], vars: [("t", "0", "12")]), with: runner)
        XCTAssertNil(param3D.seriesData)
        let surface = try await Plotter.run(simplePlan(kind: .surface, curves: ["Sin[x] Cos[y]"], vars: [("x", "0", "3"), ("y", "0", "3")]), with: runner)
        XCTAssertNil(surface.seriesData)

        // Engine.replot populates seriesData.
        let initial = PlotReport(plan: oscillatorPlan(), image: Data(), tex: [], plotted: [], notes: [], script: "", paperTitle: nil, page: nil, limits: [], kernel: "", seconds: 0)
        let replotted = try await Engine(backend: .sympy).replot(initial)
        XCTAssertEqual(replotted.seriesData?.series.count, 2)
    }
}
