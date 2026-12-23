import AppKit
import PDFKit
import SwiftUI
import XCTest
@testable import Quod
@testable import QuodCore

final class RoadmapFeaturesTests: XCTestCase {
    func testPromptCachingKeepsDocumentSeparateFromSupplemental() throws {
        let question = Question(
            system: "sys",
            document: "STATIC PAPER TEXT",
            pictures: [("Page 1:", Data([0xFF, 0xD8]))],
            supplemental: "DYNAMIC GLOSSARY BLOCK",
            ask: "Check this.",
            schema: Planner.schema
        )

        let claude = ModelClient.claudeRequest(question, model: "claude-opus-5-6", effort: "low")
        let blocks = try XCTUnwrap(claude["messages"]?.arrayValue?.first?["content"]?.arrayValue)
        XCTAssertEqual(blocks.first?["text"]?.stringValue, "STATIC PAPER TEXT")
        XCTAssertNotNil(blocks.first?["cache_control"])
        let supplementalBlock = try XCTUnwrap(blocks.first { $0["text"]?.stringValue == "DYNAMIC GLOSSARY BLOCK" })
        XCTAssertNil(supplementalBlock["cache_control"])
        XCTAssertEqual(blocks.last?["text"]?.stringValue, "Check this.")

        let gemini = try ModelClient.geminiRequest(question, effort: "medium")
        let parts = try XCTUnwrap(gemini["contents"]?.arrayValue?.first?["parts"]?.arrayValue)
        XCTAssertEqual(parts.first?["text"]?.stringValue, "STATIC PAPER TEXT")
        XCTAssertTrue(parts.contains { $0["text"]?.stringValue == "DYNAMIC GLOSSARY BLOCK" })
        XCTAssertTrue(parts.last?["text"]?.stringValue?.hasPrefix("Check this.") == true)
    }

    func testCounterexampleDiagnosticFormatting() {
        let step = PlannedStep(id: 1, left: "2 a", right: "b")
        let signFlip = Checker.judge(
            step,
            .object(["tag": .string("COUNTEREXAMPLE"), "at": .string("x -> 2"), "leftValue": .string("2"), "rightValue": .string("-2"),
                     "relation": .string("ratio"), "factor": .string("-1"), "factorTeX": .string("-1")]),
            without: nil, context: [], missing: []
        )
        XCTAssertEqual(signFlip.verdict, .wrong)
        XCTAssertTrue(signFlip.finding.contains("opposite signs"), signFlip.finding)

        let factor = Checker.judge(
            step,
            .object(["tag": .string("COUNTEREXAMPLE"), "at": .string("x -> 1"), "leftValue": .string("6.28318"), "rightValue": .string("1"),
                     "relation": .string("ratio"), "factor": .string("2*Pi"), "factorTeX": .string("2 \\pi")]),
            without: nil, context: [], missing: []
        )
        XCTAssertTrue(factor.finding.contains(#"constant factor of $2 \pi$"#), factor.finding)

        let offset = Checker.judge(
            step,
            .object(["tag": .string("COUNTEREXAMPLE"), "at": .string("x -> 1"), "leftValue": .string("6"), "rightValue": .string("1"),
                     "relation": .string("offset"), "offset": .string("5"), "offsetTeX": .string("5")]),
            without: nil, context: [], missing: []
        )
        XCTAssertTrue(offset.finding.contains("constant offset of $5$"), offset.finding)
    }

    func testReportMarkdownSummary() {
        let step = PlannedStep(id: 1, operation: "expand", left: "(a+b)^2", right: "a^2 + 2 a b + b^2")
        let ctx = ContextItem(id: "c1", kind: .domain, latex: "a>0", wolfram: "a > 0", quote: "for all a > 0", grounding: .paper(page: 2))
        let plan = Plan(latex: ["(a+b)^2 = a^2 + 2ab + b^2"], context: [ctx], steps: [step], missing: [], model: "gpt-6.1-terra")
        let result = StepResult(step: step, verdict: .verified, finding: "Proved symbolically.", readLeft: "(a+b)^2", readRight: "a^2+2ab+b^2")
        let report = Report(plan: plan, results: [result], script: "script", paperTitle: "paper.pdf", effort: "high", page: 2, limits: [], kernel: "Wolfram Engine 14", seconds: 1.4)
        let md = report.markdownSummary()
        XCTAssertTrue(md.contains("## Quod Check: Verified"))
        XCTAssertTrue(md.contains("**Source:** paper.pdf, page 2"))
        XCTAssertTrue(md.contains("```latex"))
        XCTAssertTrue(md.contains("Step 1: Verified"))
        XCTAssertTrue(md.contains("[Page 2]"))
        XCTAssertTrue(md.contains("for all a > 0"))
    }

    func testExpandedAcademicPDFURLResolution() {
        let cases: [(String, String?)] = [
            ("https://arxiv.org/abs/2401.12345", "https://arxiv.org/pdf/2401.12345"),
            ("https://export.arxiv.org/html/2401.12345v2", "https://arxiv.org/pdf/2401.12345v2"),
            ("https://ar5iv.labs.arxiv.org/html/2305.01234", "https://arxiv.org/pdf/2305.01234"),
            ("https://alphaxiv.org/overview/2402.09876", "https://arxiv.org/pdf/2402.09876"),
            ("https://huggingface.co/papers/2403.00001", "https://arxiv.org/pdf/2403.00001"),
            ("https://huggingface.co/papers/not-an-arxiv-id", nil),
            ("https://openreview.net/forum?id=AbCdEf123", "https://openreview.net/pdf?id=AbCdEf123"),
            ("https://www.biorxiv.org/content/10.1101/2024.01.01.123456v1", "https://www.biorxiv.org/content/10.1101/2024.01.01.123456v1.full.pdf"),
            ("https://www.medrxiv.org/content/10.1101/2024.01.01.123456v1.abstract", "https://www.medrxiv.org/content/10.1101/2024.01.01.123456v1.full.pdf"),
            ("https://aclanthology.org/2024.acl-long.12/", "https://aclanthology.org/2024.acl-long.12.pdf"),
            ("https://aclanthology.org/venues", nil),
            ("https://proceedings.mlr.press/v202/smith23a.html", "https://proceedings.mlr.press/v202/smith23a/smith23a.pdf"),
            ("https://proceedings.neurips.cc/paper_files/paper/2023/hash/abc123-Abstract-Conference.html", "https://proceedings.neurips.cc/paper_files/paper/2023/file/abc123-Paper-Conference.pdf"),
            ("https://example.org/paper.html", nil),
        ]
        for (input, expected) in cases {
            let url = URL(string: input)!
            XCTAssertEqual(PaperFinder.academicPDFURL(from: url)?.absoluteString, expected, input)
        }
    }

    func testPlotEffortDefaultsAndPersistence() {
        let provider = ModelProvider.codex
        let key = provider.plotEffortKey
        let saved = UserDefaults.standard.object(forKey: key)
        defer {
            if let saved {
                UserDefaults.standard.set(saved, forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
        UserDefaults.standard.removeObject(forKey: key)
        XCTAssertEqual(provider.plotEffort, "medium")
        XCTAssertEqual(ModelProvider.claudeCode.defaultPlotEffort, "low")
        XCTAssertEqual(ModelProvider.gemini.defaultPlotEffort, "low")
        var mutable = provider
        mutable.plotEffort = "high"
        XCTAssertEqual(provider.plotEffort, "high")
        XCTAssertEqual(provider.plotLabel, ModelProvider.label(provider.model, "high"))
    }

    func testAttachedPDFStorePersistsReloadsAndPrunesStale() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "quod-attached-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let storeURL = dir.appending(path: "attached-pdfs.json")
        let pdfURL = dir.appending(path: "sample.pdf")
        let doc = PDFDocument()
        let page = PDFPage()
        doc.insert(page, at: 0)
        XCTAssertTrue(doc.write(to: pdfURL))

        let store = AttachedPDFStore(fileURL: storeURL)
        let paper = try XCTUnwrap(Paper(file: pdfURL))
        let finder1 = PaperFinder(attachedStore: store)
        await finder1.attach(paper, for: "https://paywalled.example/paper", fileURL: pdfURL)

        // Fresh PaperFinder should recover the attached PDF from disk.
        let finder2 = PaperFinder(attachedStore: store)
        let reloaded = await finder2.attachedPaper(for: "https://paywalled.example/paper")
        XCTAssertNotNil(reloaded)
        XCTAssertEqual(reloaded?.title, "sample.pdf")

        // Deleting the backing PDF prunes the stale record cleanly.
        try FileManager.default.removeItem(at: pdfURL)
        let finder3 = PaperFinder(attachedStore: store)
        let missing = await finder3.attachedPaper(for: "https://paywalled.example/paper")
        XCTAssertNil(missing)
        XCTAssertTrue(store.allRecords().isEmpty)
    }

    func testPlotMathValueParsingFormattingAndZoom() throws {
        XCTAssertEqual(PlotMathValue.parse("0.5"), 0.5)
        XCTAssertEqual(PlotMathValue.parse("1/2"), 0.5)
        XCTAssertEqual(try XCTUnwrap(PlotMathValue.parse("-3/4")), -0.75, accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(PlotMathValue.parse("10^-3")), 1e-3, accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(PlotMathValue.parse("2.5*10^-4")), 2.5e-4, accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(PlotMathValue.parse("2.5*^-4")), 2.5e-4, accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(PlotMathValue.parse("Pi")), .pi, accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(PlotMathValue.parse("Pi/2")), .pi / 2, accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(PlotMathValue.parse("-2 Pi")), -2 * .pi, accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(PlotMathValue.parse("3 \\[Pi]/4")), 0.75 * .pi, accuracy: 1e-12)
        XCTAssertNil(PlotMathValue.parse("3 Subscript[\\[Omega], 0]"))
        XCTAssertNil(PlotMathValue.parse("1/0"))

        XCTAssertEqual(PlotMathValue.format(0), "0")
        XCTAssertEqual(PlotMathValue.format(0.5), "0.5")
        XCTAssertTrue(PlotMathValue.format(1e-6).contains("*10^-6"), PlotMathValue.format(1e-6))

        let zoomedIn = try XCTUnwrap(PlotMathValue.zoomRange(from: "0", to: "10", factor: 0.5, positiveOnly: false))
        XCTAssertEqual(zoomedIn.from, "2.5")
        XCTAssertEqual(zoomedIn.to, "7.5")

        let zoomedOutPos = try XCTUnwrap(PlotMathValue.zoomRange(from: "1", to: "10", factor: 2.0, positiveOnly: true))
        XCTAssertGreaterThan(try XCTUnwrap(PlotMathValue.parse(zoomedOutPos.from)), 0)
        XCTAssertGreaterThan(try XCTUnwrap(PlotMathValue.parse(zoomedOutPos.to)), 10)
        XCTAssertNil(PlotMathValue.zoomRange(from: "0", to: "3 Subscript[w, 0]", factor: 2.0, positiveOnly: false))
    }

    func testSelectionClipboardTextInitializer() {
        let sel = Selection(clipboardText: "E = mc^2")
        XCTAssertNil(sel.image)
        XCTAssertEqual(sel.clipboardText, "E = mc^2")
    }

    func testPaperPictureCacheReturnsCachedData() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "quod-cache-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let pdfURL = dir.appending(path: "one.pdf")
        let doc = PDFDocument()
        doc.insert(PDFPage(), at: 0)
        XCTAssertTrue(doc.write(to: pdfURL))

        let paper = try XCTUnwrap(Paper(file: pdfURL))
        let first = try XCTUnwrap(paper.picture(ofPage: 1, dpi: 72))
        let second = try XCTUnwrap(paper.picture(ofPage: 1, dpi: 72))
        XCTAssertEqual(first, second)
        XCTAssertNotNil(paper.previewImage(ofPage: 1, highlighting: nil, dpi: 72))
    }

    @MainActor
    func testSelectionViewTabTogglesMode() throws {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 300), styleMask: .borderless, backing: .buffered, defer: true)
        let view = SelectionView(frame: CGRect(x: 0, y: 0, width: 400, height: 300))
        view.mode = .check
        window.contentView = view
        let tab = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\t", charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48))
        view.keyDown(with: tab)
        XCTAssertEqual(view.mode, .plot)
        view.keyDown(with: tab)
        XCTAssertEqual(view.mode, .check)
    }

    @MainActor
    func testUpdatedViewsRenderWithNewControls() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "quod-ui-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let pdfURL = dir.appending(path: "preview.pdf")
        let doc = PDFDocument()
        doc.insert(PDFPage(), at: 0)
        XCTAssertTrue(doc.write(to: pdfURL))
        let paper = try XCTUnwrap(Paper(file: pdfURL))

        let popover = NSHostingView(rootView: PagePreviewPopover(paper: paper, page: 1, quote: "test quote"))
        popover.frame = CGRect(x: 0, y: 0, width: 380, height: 480)
        popover.layoutSubtreeIfNeeded()
        XCTAssertNotNil(popover.bitmapImageRepForCachingDisplay(in: popover.bounds))

        let checkModel = CheckModel()
        let step = PlannedStep(id: 1, left: "x", right: "-x")
        checkModel.report = Report(
            plan: Plan(latex: ["x = -x"], context: [ContextItem(id: "d1", kind: .domain, latex: "x>0", wolfram: "x > 0", quote: "x > 0", grounding: .paper(page: 1))], steps: [step], missing: [], model: "gpt-6.1-terra"),
            results: [StepResult(step: step, verdict: .wrong, finding: "The two sides have opposite signs (differ by a factor of $-1$).")],
            script: "quodCheck[]", paperTitle: "preview.pdf", page: 1, limits: [], kernel: "Wolfram", seconds: 0.5, paperKey: pdfURL.path
        )
        checkModel.phase = .done
        let resultView = NSHostingView(rootView: ResultView(model: checkModel, onPin: {}))
        resultView.frame = CGRect(x: 0, y: 0, width: 460, height: 640)
        resultView.layoutSubtreeIfNeeded()
        XCTAssertNotNil(resultView.bitmapImageRepForCachingDisplay(in: resultView.bounds))

        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let png = rep.representation(using: .png, properties: [:])!
        let plotModel = PlotModel(finder: PaperFinder())
        let plotPlan = PlotPlan(
            latex: ["y = \\sin(a x)"], kind: .line, reason: "test",
            curves: [PlotCurve(id: 1, wolfram: "Sin[a x]", label: "y")],
            variables: [PlotVariable(id: 1, name: "x", latex: "x", from: "0", to: "2 Pi")],
            parameters: [PlotParameter(id: 1, name: "a", latex: "a", value: "1/2", why: "test", quote: "", grounding: .notFound)],
            context: [], model: "gpt-6.1-terra"
        )
        plotModel.report = PlotReport(
            plan: plotPlan, image: png, tex: ["\\sin(a x)"], plotted: ["Sin[x/2]"], notes: [], script: "quodPlot[]",
            paperTitle: "preview.pdf", page: 1, limits: [], kernel: "Wolfram", seconds: 0.5, paperKey: pdfURL.path
        )
        plotModel.phase = .done
        let plotView = NSHostingView(rootView: PlotView(model: plotModel, onPin: {}))
        plotView.frame = CGRect(x: 0, y: 0, width: 520, height: 740)
        plotView.layoutSubtreeIfNeeded()
        XCTAssertNotNil(plotView.bitmapImageRepForCachingDisplay(in: plotView.bounds))
    }

    func testStandaloneScriptOmitsQuodCheckAndDecodesLegacyStepResult() throws {
        let context = [
            ContextItem(id: "chi", kind: .definition, latex: "", symbol: #"\[Chi]"#, parameters: [#"\[Omega]"#],
                        wolfram: #"1/(m (Subscript[\[Omega], 0]^2 - \[Omega]^2 - I \[Gamma] \[Omega]))"#, grounding: .paper(page: 1)),
            ContextItem(id: "w0", kind: .definition, latex: "", symbol: #"Subscript[\[Omega], 0]"#, wolfram: "Sqrt[k/m]", grounding: .paper(page: 1)),
            ContextItem(id: "m", kind: .domain, latex: "m>0", wolfram: "m > 0", grounding: .paper(page: 1)),
        ]
        let step = PlannedStep(id: 1, left: #"Abs[\[Chi][\[Omega]]]^2"#, right: #"1/(m^2 ((Subscript[\[Omega], 0]^2 - \[Omega]^2)^2 + \[Gamma]^2 \[Omega]^2))"#, uses: ["chi", "w0", "m"])
        let script = Checker.standaloneScript(steps: [step], context: context)
        XCTAssertFalse(script.contains("quodCheck"), script)
        XCTAssertTrue(script.contains("defs = {"), script)
        XCTAssertTrue(script.contains("assumptions ="), script)
        XCTAssertTrue(script.contains("FullSimplify[lhs == rhs, assumptions]"), script)

        let legacyJSON = #"""
        {"step":{"id":1,"operation":"","left":"x","right":"x","uses":[],"isApproximation":false,"note":"","equations":[]},
         "verdict":"verified","finding":"ok","readLeft":"","readRight":"","usedLeft":"","usedRight":"",
         "worked":"","solved":"","statement":"","decided":"","asWritten":false}
        """#
        let decoded = try JSONDecoder().decode(StepResult.self, from: Data(legacyJSON.utf8))
        XCTAssertNil(decoded.evaluated)
        XCTAssertNil(decoded.evaluatedResult)
    }
}

final class RoadmapKernelTests: XCTestCase {
    func testWarmWorkerReusesProcessIsolatesContextAndBlocksImport() async throws {
        let kernel = try XCTUnwrap(WolframRunner.kernels.first, "No Wolfram kernel")
        let pool = WarmWolframPool(idleTimeout: 10)
        defer { Task { await pool.shutdown() } }

        let first = try await pool.run(code: "x = 42; ToString[x]", on: kernel, timeLimit: 30)
        XCTAssertEqual(first.text, "42")
        let running = await pool.isRunning
        XCTAssertTrue(running)

        // Second evaluation must not see `x = 42` from the first isolated context.
        let second = try await pool.run(code: "ToString[ValueQ[x]]", on: kernel, timeLimit: 30)
        XCTAssertEqual(second.text, "False")

        // Blocked symbol must throw WolframRefusal while leaving the worker healthy.
        do {
            _ = try await pool.run(code: #"Import["/etc/hosts"]"#, on: kernel, timeLimit: 30)
            XCTFail("Import should be blocked")
        } catch let refusal as WolframRefusal {
            XCTAssertTrue(refusal.message.contains("Import"))
        }

        let third = try await pool.run(code: "ToString[2 + 3]", on: kernel, timeLimit: 30)
        XCTAssertEqual(third.text, "5")
    }

    func testWarmWorkerShutsDownAfterIdleTimeout() async throws {
        let kernel = try XCTUnwrap(WolframRunner.kernels.first, "No Wolfram kernel")
        let pool = WarmWolframPool(idleTimeout: 1.5)
        let answer = try await pool.run(code: "\"hi\"", on: kernel, timeLimit: 30)
        XCTAssertEqual(answer.text, "hi")
        let runningBefore = await pool.isRunning
        XCTAssertTrue(runningBefore)
        try await Task.sleep(for: .seconds(2.5))
        let runningAfter = await pool.isRunning
        XCTAssertFalse(runningAfter)
    }

    func testCounterexampleDiagnosticsInLiveWolfram() async throws {
        try XCTSkipIf(WolframRunner.kernels.isEmpty, "No Wolfram kernel")
        let steps = [
            PlannedStep(id: 1, left: "Sin[x]", right: "-Sin[x]"),
            PlannedStep(id: 2, left: "2 Pi x", right: "x"),
            PlannedStep(id: 3, left: "x + 5", right: "x"),
        ]
        let results = try await Checker.run(steps: steps, context: [], missing: [], with: WolframRunner()).results
        XCTAssertEqual(results.map(\.verdict), [.wrong, .wrong, .wrong])
        XCTAssertTrue(results[0].finding.contains("opposite signs"), results[0].finding)
        XCTAssertTrue(results[1].finding.contains(#"2 \pi"#), results[1].finding)
        XCTAssertTrue(results[2].finding.contains("constant offset of $5$"), results[2].finding)
    }

    func testPlotVectorPDFExport() async throws {
        try XCTSkipIf(WolframRunner.kernels.isEmpty, "No Wolfram kernel")
        let plan = PlotPlan(
            latex: ["\\sin(x)"], kind: .line, reason: "test",
            curves: [PlotCurve(id: 1, wolfram: "Sin[x]", label: "Sin[x]")],
            variables: [PlotVariable(id: 1, name: "x", latex: "x", from: "0", to: "2 Pi")],
            parameters: [], context: [], model: "none"
        )
        let pdf = try await Plotter.exportPDF(plan, with: WolframRunner())
        XCTAssertEqual(pdf.prefix(4), Data("%PDF".utf8))
    }

    func testEvaluatedExpressionAndStandaloneScriptVerifyInWolfram() async throws {
        try XCTSkipIf(WolframRunner.kernels.isEmpty, "No Wolfram kernel")
        let context = [
            ContextItem(id: "chi", kind: .definition, latex: "", symbol: #"\[Chi]"#, parameters: [#"\[Omega]"#],
                        wolfram: #"1/(m (Subscript[\[Omega], 0]^2 - \[Omega]^2 - I \[Gamma] \[Omega]))"#, grounding: .paper(page: 1)),
            ContextItem(id: "w0", kind: .definition, latex: "", symbol: #"Subscript[\[Omega], 0]"#, wolfram: "Sqrt[k/m]", grounding: .paper(page: 1)),
            ContextItem(id: "m", kind: .domain, latex: "m>0", wolfram: "m > 0", grounding: .paper(page: 1)),
            ContextItem(id: "k", kind: .domain, latex: "k>0", wolfram: "k > 0", grounding: .paper(page: 1)),
            ContextItem(id: "g", kind: .domain, latex: #"\gamma>0"#, wolfram: #"\[Gamma] > 0"#, grounding: .paper(page: 1)),
            ContextItem(id: "w", kind: .domain, latex: #"\omega\in\mathbb{R}"#, wolfram: #"Element[\[Omega], Reals]"#, grounding: .paper(page: 1)),
        ]
        let step = PlannedStep(id: 1, left: #"Abs[\[Chi][\[Omega]]]^2"#, right: #"1/(m^2 ((Subscript[\[Omega], 0]^2 - \[Omega]^2)^2 + \[Gamma]^2 \[Omega]^2))"#, uses: ["chi", "w0", "m", "k", "g", "w"])
        let results = try await Checker.run(steps: [step], context: context, missing: [], with: WolframRunner()).results
        XCTAssertEqual(results.first?.verdict, .verified)
        let evaluated = try XCTUnwrap(results.first?.evaluated)
        XCTAssertTrue(evaluated.contains("FullSimplify["), evaluated)
        XCTAssertEqual(results.first?.evaluatedResult, "True")

        let standalone = Checker.standaloneScript(steps: [step], context: context, results: results)
        XCTAssertFalse(standalone.contains("quodCheck"), standalone)
        let answer = try await WolframRunner().run("ToString[\(standalone)]")
        XCTAssertEqual(answer.text, "True", standalone)
    }
}
