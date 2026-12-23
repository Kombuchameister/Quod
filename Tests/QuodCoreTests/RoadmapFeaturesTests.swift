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

    func testDetachForgetsAnAttachedPDFAndWindowNumbersAreNotWrittenDown() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "quod-detach-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let pdfURL = folder.appending(path: "paper.pdf")
        try Data("stand-in".utf8).write(to: pdfURL)
        let store = AttachedPDFStore(fileURL: folder.appending(path: "attached.json"))
        let finder = PaperFinder(attachedStore: store)
        let paper = Paper(title: "paper", pages: ["text"])
        await finder.attach(paper, for: "Preview|Notes", fileURL: pdfURL)
        await finder.attach(paper, for: "Preview|4211", fileURL: pdfURL)
        XCTAssertEqual(store.allRecords().map(\.sourceKey), ["Preview|Notes"])
        await finder.detach("Preview|Notes")
        let gone = await finder.attachedPaper(for: "Preview|Notes")
        XCTAssertNil(gone)
        XCTAssertEqual(store.allRecords().count, 0)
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

    func testShownCallLeavesOutTheCheckerAndLegacyStepResultDecodes() throws {
        let context = [ContextItem(id: "m", kind: .domain, latex: "m>0", wolfram: "m > 0", grounding: .paper(page: 1))]
        let step = PlannedStep(id: 1, left: "Sqrt[m^2]", right: "m")
        let script = try Checker.script(steps: [step], context: context)
        XCTAssertEqual(Checker.shownCall(script), Checker.call(steps: [step], context: context))
        XCTAssertTrue(script.hasSuffix(Checker.shownCall(script)))
        // A result saved before the script marked where the checker ends.
        XCTAssertEqual(Checker.shownCall("checker\n\n" + Checker.call(steps: [step], context: context)), Checker.call(steps: [step], context: context))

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
        let run = try await Checker.run(steps: [step], context: context, missing: [], with: WolframRunner())
        XCTAssertEqual(run.results.first?.verdict, .verified)
        // What is shown is the step as written, with the definitions bound and not put in.
        let result = try XCTUnwrap(run.results.first)
        let shown = Checker.laidOut(result.statement)
        XCTAssertTrue(result.asWritten && result.decided == "True", shown)
        for line in ["With[{", "k/m", "FullSimplify[Abs[", "m > 0 &&", "Element["] {
            XCTAssertTrue(shown.contains(line), "\(line) is missing from\n\(shown)")
        }
        XCTAssertFalse(shown.contains("HoldForm"), shown)
    }

    /// An assumption "name == value" has to reach a derivative of the name before the derivative is taken.
    func testAnEqualityAssumedIsInForceBeforeADerivative() async throws {
        try XCTSkipIf(WolframRunner.kernels.isEmpty, "No Wolfram kernel")
        func given(_ id: String, _ code: String) -> ContextItem { ContextItem(id: id, kind: .domain, latex: "", wolfram: code, grounding: .paper(page: 1)) }
        let context = [given("o", "om == Sqrt[h q]"), given("h", "h > 0"), given("q", "q > 0")]
        var solved = PlannedStep(id: 1, left: "x", right: "0")
        solved.equations = ["e"]
        let equation = ContextItem(id: "e", kind: .relation, latex: "", wolfram: "x == D[om, q]", grounding: .paper(page: 1))
        let first = try await Checker.run(steps: [solved], context: context + [equation], missing: [], with: WolframRunner())
        XCTAssertNotEqual(first.results.first?.verdict, .verified, first.results.first?.statement ?? "")
        let rest = try await Checker.run(steps: [PlannedStep(id: 1, left: "D[om, q]", right: "0"), PlannedStep(id: 2, left: "D[om, q]", right: "h/(2 om)")],
                                         context: context, missing: [], with: WolframRunner())
        XCTAssertEqual(rest.results.map(\.verdict), [.wrong, .verified])
        XCTAssertTrue(rest.results[1].statement.hasPrefix("With[{om = Sqrt[h*q]}, FullSimplify["), rest.results[1].statement)
        // Where it does not hold, there is an expression to run that shows the two sides differ.
        let run = try XCTUnwrap(rest.results[0].evidence?.first?.code)
        XCTAssertTrue(run.hasPrefix("With[{om = Sqrt[h*q]}, N[{D[om, q], 0} /. {"), run)
        XCTAssertNil(rest.results[1].evidence, "The statement as written settles it by itself")
    }

    /// Solving can give the formula letter for letter and it still fail where the equations don't fix the quantity.
    func testASolutionMatchingTheFormulaStillSaysWhereItFails() async throws {
        try XCTSkipIf(WolframRunner.kernels.isEmpty, "No Wolfram kernel")
        var step = PlannedStep(id: 1, left: "h", right: "z")
        step.equations = ["e"]
        let equation = ContextItem(id: "e", kind: .relation, latex: "", wolfram: "y h == z y", grounding: .paper(page: 1))
        let run = try await Checker.run(steps: [step], context: [equation], missing: [], with: WolframRunner())
        let result = try XCTUnwrap(run.results.first)
        XCTAssertEqual(result.verdict, .conditional, result.finding)
        XCTAssertTrue(result.finding.contains("y\\neq 0"), result.finding)
    }

    /// A failing or conditional verdict comes with calls that show why.
    func testVerdictsListTheCallsBehindThem() async throws {
        try XCTSkipIf(WolframRunner.kernels.isEmpty, "No Wolfram kernel")
        func given(_ code: String) -> ContextItem { ContextItem(id: code, kind: .domain, latex: "", wolfram: code, grounding: .paper(page: 1)) }
        let wrong = try await Checker.run(steps: [PlannedStep(id: 1, left: "Abs[x - 30]", right: "30 - x")], context: [given("x > 0")],
                                          missing: [], with: WolframRunner())
        XCTAssertEqual(wrong.results.first?.evidence?.map(\.code), ["With[{x = 37}, N[{Abs[x - 30], 30 - x}]]"])
        XCTAssertEqual(wrong.results.first?.evidence?.map(\.returned), ["{7., -7.}"])
        let conditional = try await Checker.run(steps: [PlannedStep(id: 1, left: "Sqrt[x^2]", right: "x")], context: [given("Element[x, Reals]")],
                                                missing: [], with: WolframRunner())
        let calls = conditional.results.first?.evidence?.map(\.code) ?? []
        XCTAssertTrue(calls.last?.contains("N[{Sqrt[x^2], x}]") == true, calls.joined(separator: "\n"))
    }
}

final class ShownScriptKernelTests: XCTestCase {
    /// A definition has to go into a derivative or an integral before it is taken. A script that puts it in afterwards answers
    /// differently from the check, so the window shows the script that ran.
    func testScriptThatWasRunGivesTheSameVerdictAgain() async throws {
        _ = try XCTUnwrap(WolframRunner.kernels.first, "No Wolfram kernel")
        let paper = Grounding.paper(page: 1)
        let context = [
            ContextItem(id: "w", kind: .definition, latex: "", symbol: #"\[Omega]"#, wolfram: "Sqrt[g k]", grounding: paper),
            ContextItem(id: "u", kind: .definition, latex: "", symbol: "u", wolfram: "a x", grounding: paper),
            ContextItem(id: "g", kind: .domain, latex: "g>0", wolfram: "g > 0", grounding: paper),
            ContextItem(id: "k", kind: .domain, latex: "k>0", wolfram: "k > 0", grounding: .notFound),
        ]
        let steps = [
            PlannedStep(id: 1, left: #"D[\[Omega], k]"#, right: #"g/(2 \[Omega])"#),
            PlannedStep(id: 2, left: "Integrate[u, x]", right: "a x^2/2"),
        ]
        let run = try await Checker.run(steps: steps, context: context, missing: [], with: WolframRunner())
        XCTAssertEqual(run.results.map(\.verdict), [.verified, .verified])
        XCTAssertTrue(Checker.shownCall(run.script).contains("quodCheck["), run.script)
        let again = try await WolframRunner().run(run.script)
        XCTAssertEqual(again.text.components(separatedBy: "\"VERIFIED\"").count - 1, 4, again.text)
    }
}

final class FarPointTests: XCTestCase {
    private let steps = [
        PlannedStep(id: 1, left: "Abs[x - 30]", right: "30 - x"),
        PlannedStep(id: 2, left: "Abs[y - 1000]", right: "1000 - y"),
        // True ones, among them one where nearly all digits cancel far out.
        PlannedStep(id: 3, left: "Abs[x - 30]", right: "Abs[30 - x]"),
        PlannedStep(id: 4, left: "Sqrt[x^2 + 1] - x", right: "1/(Sqrt[x^2 + 1] + x)"),
        PlannedStep(id: 5, left: "Cosh[x]^2 - Sinh[x]^2", right: "1"),
        PlannedStep(id: 6, left: "Gamma[x + 1]", right: "x Gamma[x]"),
    ]
    private let context = [
        ContextItem(id: "x", kind: .domain, latex: "x>0", wolfram: "x > 0", grounding: .paper(page: 1)),
        ContextItem(id: "y", kind: .domain, latex: "y>0", wolfram: "y > 0", grounding: .paper(page: 1)),
    ]

    private func assert(_ results: [StepResult]) {
        XCTAssertEqual(results.count, steps.count)
        for result in results.prefix(2) { XCTAssertEqual(result.verdict, .wrong, result.finding) }
        for result in results.dropFirst(2) { XCTAssertNotEqual(result.verdict, .wrong, "\(result.step.left): \(result.finding)") }
    }

    func testWolframFindsAFailureFarFromZero() async throws {
        _ = try XCTUnwrap(WolframRunner.kernels.first, "No Wolfram kernel")
        assert(try await Checker.run(steps: steps, context: context, missing: [], with: WolframRunner()).results)
    }

    func testSymPyFindsAFailureFarFromZero() async throws {
        guard await SymPyRunner.resolvePython(requirePlot: false) != nil else { throw XCTSkip("SymPy environment not installed") }
        assert(try await Checker.run(steps: steps, context: context, missing: [], with: SymPyRunner()).results)
    }
}

final class LevelAndRefusalTests: XCTestCase {
    func testMenuLevelsFollowTheModel() throws {
        let name = "quod-levels-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        XCTAssertEqual(ModelCatalog.levels(of: "any", from: .codex, in: defaults), ModelProvider.standardLevels(for: .codex))
        ModelCatalog.remember([ModelChoice(id: "deep", name: "Deep", levels: ["minimal", "high"]),
                               ModelChoice(id: "plain", name: "Plain", levels: [])], for: .codex, in: defaults)
        XCTAssertEqual(ModelCatalog.levels(of: "deep", from: .codex, in: defaults), ["minimal", "high"])
        XCTAssertEqual(ModelCatalog.levels(of: "plain", from: .codex, in: defaults), [])
    }

    func testRefusalBySymPyDoesNotAskForSyntaxCorrection() {
        XCTAssertTrue(WolframRefusal(message: "x").correction.contains("Change only its syntax"))
        let sympy = WolframRefusal(message: "x", fromSymPy: true).correction
        XCTAssertTrue(sympy.contains("SymPy") && sympy.contains("never what it says"), sympy)
    }
}

final class BusyKernelTests: XCTestCase {
    func testAQuickJobDoesNotWaitForALongOne() async throws {
        _ = try XCTUnwrap(WolframRunner.kernels.first, "No Wolfram kernel")
        let runner = WolframRunner()
        _ = try await runner.run("\"warm\"")
        let slow = Task { () -> Date in
            _ = try await runner.run("Module[{start = AbsoluteTime[]}, While[AbsoluteTime[] - start < 20, Null]; \"slow\"]")
            return Date()
        }
        try await Task.sleep(for: .seconds(1))
        let quick = try await runner.run("\"quick\"")
        let quickDone = Date()
        XCTAssertEqual(quick.text, "quick")
        let slowDone = try await slow.value
        XCTAssertLessThan(quickDone, slowDone)
    }
}
