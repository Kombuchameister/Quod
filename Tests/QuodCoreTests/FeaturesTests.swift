import AppKit
import SwiftUI
import XCTest
@testable import Quod
@testable import QuodCore

final class FeaturesTests: XCTestCase {
    private func tempFileURL() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: "quod-glossary-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appending(path: "glossary.json")
    }

    func testGlossaryPersistsGroundedAndUserItemsWithoutDowngrading() throws {
        let file = try tempFileURL()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let store = GlossaryStore(fileURL: file)

        var claim = ContextItem(id: "claim", kind: .definition, latex: "H", symbol: "H", wolfram: "p^2/2", grounding: .paper(page: 1))
        claim.isClaim = true
        let disabled = ContextItem(id: "off", kind: .domain, latex: "k>0", wolfram: "k > 0", grounding: .paper(page: 1), isEnabled: false)
        let inferred = ContextItem(id: "inf", kind: .domain, latex: "g>0", wolfram: "g > 0", grounding: .notFound)
        let screen = ContextItem(id: "scr", kind: .domain, latex: "a>0", wolfram: "a > 0", grounding: .screen)
        let paperDef = ContextItem(id: "w0", kind: .definition, latex: #"\omega_0=\sqrt{k/m}"#, symbol: #"Subscript[\[Omega], 0]"#, wolfram: "Sqrt[k/m]", quote: "natural frequency is", grounding: .paper(page: 1))
        let userDomain = ContextItem(id: "m", kind: .domain, latex: "m>0", wolfram: "m > 0", grounding: .user)

        store.record(items: [claim, disabled, inferred, screen, paperDef, userDomain], for: "/papers/osc.pdf", paperTitle: "osc.pdf")
        let saved = store.entries(for: "/papers/osc.pdf")
        XCTAssertEqual(saved.count, 2)
        XCTAssertTrue(saved.contains { $0.symbol == #"Subscript[\[Omega], 0]"# && $0.grounding == .paper(page: 1) })
        XCTAssertTrue(saved.contains { $0.wolfram == "m > 0" && $0.grounding == .user })

        // Recording a paper-grounded version of a user-confirmed item must not downgrade it.
        let downgraded = ContextItem(id: "m2", kind: .domain, latex: "m>0", wolfram: "m > 0", quote: "mass m > 0", grounding: .paper(page: 2))
        store.record(items: [downgraded], for: "/papers/osc.pdf", paperTitle: "osc.pdf")
        XCTAssertEqual(store.entries(for: "/papers/osc.pdf").first { $0.wolfram == "m > 0" }?.grounding, .user)

        // Updating a definition by symbol replaces the older definition for that symbol.
        let updatedDef = ContextItem(id: "w0-new", kind: .definition, latex: #"\omega_0=\sqrt{2k/m}"#, symbol: #"Subscript[\[Omega], 0]"#, wolfram: "Sqrt[2 k/m]", quote: "redefined as", grounding: .paper(page: 3))
        store.record(items: [updatedDef], for: "/papers/osc.pdf", paperTitle: "osc.pdf")
        let afterUpdate = store.entries(for: "/papers/osc.pdf")
        XCTAssertEqual(afterUpdate.count, 2)
        XCTAssertEqual(afterUpdate.first { $0.symbol == #"Subscript[\[Omega], 0]"# }?.wolfram, "Sqrt[2 k/m]")

        let block = try XCTUnwrap(GlossaryStore.promptBlock(of: store.entries(for: "/papers/osc.pdf")))
        XCTAssertTrue(block.contains("Reference context from earlier selections"))
        XCTAssertTrue(block.contains("Only a Definition"))
        XCTAssertTrue(block.contains("Sqrt[2 k/m]"))
        XCTAssertTrue(block.contains("(page 3)"))
        XCTAssertTrue(block.contains("(user confirmed)"))

        // Per-entry deletion leaves other entries intact; deleting the last removes the paper.
        store.deleteEntry(id: "domain|m > 0", paperKey: "/papers/osc.pdf")
        XCTAssertEqual(store.entries(for: "/papers/osc.pdf").count, 1)
        XCTAssertEqual(store.entries(for: "/papers/osc.pdf").first?.symbol, #"Subscript[\[Omega], 0]"#)
        store.deleteEntry(id: #"definition|Subscript[\[Omega], 0]"#, paperKey: "/papers/osc.pdf")
        XCTAssertTrue(store.allGlossaries().isEmpty)
        XCTAssertNil(GlossaryStore.promptBlock(of: store.entries(for: "/papers/osc.pdf")))
    }

    func testGlossaryPromptExcludesMatchingDefinitionWithoutDroppingDomains() throws {
        let file = try tempFileURL()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let store = GlossaryStore(fileURL: file)

        let chiDef = ContextItem(
            id: "chi", kind: .definition,
            latex: #"\chi(\omega)=\frac{1}{m}\frac{1}{\omega_0^2-\omega^2-i\gamma\omega}"#,
            symbol: #"\[Chi]"#, parameters: [#"\[Omega]"#],
            wolfram: #"1/(m (Subscript[\[Omega], 0]^2 - \[Omega]^2 - I \[Gamma] \[Omega]))"#,
            quote: "The linear response function of the damped oscillator is",
            grounding: .paper(page: 1)
        )
        let w0Def = ContextItem(
            id: "w0", kind: .definition,
            latex: #"\omega_0=\sqrt{k/m}"#,
            symbol: #"Subscript[\[Omega], 0]"#,
            wolfram: "Sqrt[k/m]",
            quote: "the natural frequency is",
            grounding: .paper(page: 1)
        )
        let mDomain = ContextItem(id: "m", kind: .domain, latex: "m>0", wolfram: "m > 0", quote: "mass m > 0", grounding: .paper(page: 1))
        store.record(items: [chiDef, w0Def, mDomain], for: "/papers/osc.pdf", paperTitle: "osc.pdf")

        // When selecting chi(omega) itself, chiDef is excluded while w0Def and mDomain remain.
        let checkBlock = try XCTUnwrap(GlossaryStore.promptBlock(of: store.entries(for: "/papers/osc.pdf"), forCheck: true, excludingSelection: "chi(omega) = 1/m * 1/(omega0^2 - omega^2 - i gamma omega)"))
        XCTAssertTrue(checkBlock.contains("Only a Definition"))
        XCTAssertFalse(checkBlock.contains(#"symbol=\[Chi]"#))
        XCTAssertTrue(checkBlock.contains("Sqrt[k/m]"))
        XCTAssertTrue(checkBlock.contains("m > 0"))

        // Plot prompt omits the check-specific "Only a Definition" warning.
        let plotBlock = try XCTUnwrap(GlossaryStore.promptBlock(of: store.entries(for: "/papers/osc.pdf"), forCheck: false))
        XCTAssertFalse(plotBlock.contains("Only a Definition"))
        XCTAssertTrue(plotBlock.contains(#"symbol=\[Chi]"#))
    }

    func testArxivPDFURLConversion() {
        XCTAssertEqual(
            PaperFinder.arxivPDFURL(from: URL(string: "https://arxiv.org/html/2401.12345v1")!)?.absoluteString,
            "https://arxiv.org/pdf/2401.12345v1"
        )
        XCTAssertEqual(
            PaperFinder.arxivPDFURL(from: URL(string: "https://arxiv.org/html/2401.12345v2/")!)?.absoluteString,
            "https://arxiv.org/pdf/2401.12345v2"
        )
        XCTAssertEqual(
            PaperFinder.arxivPDFURL(from: URL(string: "https://arxiv.org/abs/2401.12345")!)?.absoluteString,
            "https://arxiv.org/pdf/2401.12345"
        )
        XCTAssertEqual(
            PaperFinder.arxivPDFURL(from: URL(string: "https://www.arxiv.org/abs/hep-th/9901001")!)?.absoluteString,
            "https://arxiv.org/pdf/hep-th/9901001"
        )
        XCTAssertNil(PaperFinder.arxivPDFURL(from: URL(string: "https://example.org/html/2401.12345")!))
        XCTAssertNil(PaperFinder.arxivPDFURL(from: URL(string: "https://arxiv.org/search/?query=foo")!))
    }

    func testMatchOpenPDFPrefersTitleAndExcludesSystemPaths() {
        let home = NSHomeDirectory()
        let sysPaths = [
            "/System/Library/Fonts/sample.pdf",
            "/Applications/Preview.app/Contents/Resources/help.pdf",
            "/usr/share/doc/manual.pdf",
            "/private/var/tmp/cache.pdf",
            "/Library/Documentation/guide.pdf",
            home + "/Library/Caches/viewer/temp.pdf",
        ]
        let untitled: (URL) -> String? = { _ in nil }
        XCTAssertNil(PaperFinder.matchOpenPDF(paths: sysPaths, windowTitle: "sample.pdf", fileExists: { _ in true }, documentTitle: untitled))

        let userPaths = [
            home + "/Papers/band-structure.pdf",
            home + "/Papers/oscillator.pdf",
            home + "/Library/Mobile Documents/com~apple~CloudDocs/quantum-hall.pdf",
        ]
        func match(_ paths: [String], _ window: String?, _ written: @escaping (URL) -> String? = { _ in nil }) -> String? {
            PaperFinder.matchOpenPDF(paths: paths, windowTitle: window, fileExists: { _ in true }, documentTitle: written)?.lastPathComponent
        }
        XCTAssertEqual(match(userPaths, "quantum-hall.pdf — Skim"), "quantum-hall.pdf")
        XCTAssertEqual(match(userPaths, "Reading oscillator notes"), "oscillator.pdf")
        // The only PDF a program has open may be one it does not show.
        XCTAssertNil(match([userPaths[0]], "Untitled"))
        XCTAssertNil(match([userPaths[0]], nil))
        XCTAssertNil(match([home + "/Papers/main.pdf"], "Domain walls"))
        XCTAssertEqual(match(userPaths, "Anomalous transport in kagome metals - Reader",
                             { $0.lastPathComponent == "band-structure.pdf" ? "Anomalous Transport in Kagome Metals" : nil }), "band-structure.pdf")
    }

    func testTwoOpenPDFsThatFitEquallyWellAreBothLeftAlone() throws {
        let box = FileManager.default.temporaryDirectory.appending(path: "quod-ties-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: box) }
        try FileManager.default.createDirectory(at: box.appending(path: "one"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: box.appending(path: "link"), withDestinationURL: box.appending(path: "one"))
        let paths = ["one/main.pdf", "two/main.pdf", "link/main.pdf", "main-long.pdf"].map { box.appending(path: $0).path }
        try Data().write(to: URL(fileURLWithPath: paths[0]))
        func match(_ paths: [String], _ window: String, _ written: @escaping (URL) -> String? = { _ in nil }) -> String? {
            PaperFinder.matchOpenPDF(paths: paths, windowTitle: window, fileExists: { _ in true }, documentTitle: written)?.path
        }
        for order in [[paths[0], paths[1]], [paths[1], paths[0]]] {
            XCTAssertNil(match(order, "main.pdf"))
            XCTAssertNil(match(order, "main.pdf — Reader", { $0.path.contains("one") ? "Main.pdf — Reader" : nil }), "The name decides, not the order")
            XCTAssertNil(match(order, "Kagome metals at low temperature", { _ in "Kagome metals at low temperature" }))
        }
        XCTAssertEqual(match([paths[1]], "main.pdf"), paths[1])
        XCTAssertNotNil(match([paths[0], paths[2]], "main.pdf"), "The same file under two paths")
        XCTAssertEqual(match(paths, "main-long.pdf"), paths[3], "The longer name fits better")
    }

    func testPaperMemoryKeyKeepsDocumentsApart() {
        let one = PaperFinder.memoryKey(address: URL(string: "https://example.org/papers/one#sec2"), app: "Safari", windowTitle: "One")
        XCTAssertEqual(one, "https://example.org/papers/one")
        XCTAssertNotEqual(one, PaperFinder.memoryKey(address: URL(string: "https://example.org/papers/two"), app: "Safari", windowTitle: "Two"))
        // What follows the # may be a place in the document or the document itself.
        func key(_ end: String) -> String { PaperFinder.memoryKey(address: URL(string: "https://example.org/" + end), app: "Safari", windowTitle: "") }
        for end in ["#page=4", "#S3.E1", "#:~:text=mass"] { XCTAssertEqual(key(end), key(""), end) }
        XCTAssertEqual(Set(["", "#/document/A", "#/document/B", "#!/A", "#id=A", "?id=A", "?id=B"].map(key)).count, 7)
        XCTAssertEqual(PaperFinder.memoryKey(address: nil, app: "Reader", windowTitle: "Kagome notes"), "Reader|Kagome notes")
        for title in [nil, "", "Reader", "Untitled 2"] {
            XCTAssertEqual(PaperFinder.memoryKey(address: nil, app: "Reader", windowTitle: title), "", title ?? "no title")
        }
    }

    func testContextStatusCodableAndBackwardsCompatibleReportDecoding() throws {
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        for status: ContextStatus in [
            .fullPDF,
            .textFile,
            .textOnly(reason: "Text only"),
            .selectionOnly(reason: "Selection only"),
            .attachedPDF,
        ] {
            let data = try encoder.encode(status)
            XCTAssertEqual(try decoder.decode(ContextStatus.self, from: data), status)
        }
        XCTAssertTrue(ContextStatus.textOnly(reason: "x").isDegradedOrMissing)
        XCTAssertTrue(ContextStatus.selectionOnly(reason: "x").isDegradedOrMissing)
        XCTAssertFalse(ContextStatus.fullPDF.isDegradedOrMissing)
        XCTAssertFalse(ContextStatus.attachedPDF.isDegradedOrMissing)

        // Legacy Report JSON without paperKey or contextStatus must still decode cleanly.
        let legacyReportJSON = #"""
        {"plan":{"latex":["x=x"],"context":[],"steps":[],"missing":[],"model":"gpt-6.1-terra","defines":"x"},
         "results":[],"script":"","paperTitle":"old.pdf","effort":"high","page":1,"limits":[],"kernel":"","seconds":1.0,"shown":{}}
        """#
        let decodedReport = try decoder.decode(Report.self, from: Data(legacyReportJSON.utf8))
        XCTAssertNil(decodedReport.paperKey)
        XCTAssertNil(decodedReport.contextStatus)

        let legacyPlotJSON = #"""
        {"plan":{"latex":["y=x"],"kind":"line","reason":"test","curves":[],"variables":[],"parameters":[],"context":[],"logX":false,"logY":false,"model":"gpt-6.1-terra"},
         "image":"","tex":[],"plotted":[],"notes":[],"script":"","paperTitle":"old.pdf","page":1,"limits":[],"effort":"high","kernel":"Wolfram","seconds":1.0}
        """#
        let decodedPlot = try decoder.decode(PlotReport.self, from: Data(legacyPlotJSON.utf8))
        XCTAssertNil(decodedPlot.paperKey)
        XCTAssertNil(decodedPlot.contextStatus)
    }

    @MainActor
    func testDegradedContextBannerAndDirectPlotControlsRender() throws {
        let checkModel = CheckModel()
        let ungroundedItem = ContextItem(id: "g", kind: .domain, latex: #"\gamma>0"#, wolfram: #"\[Gamma] > 0"#, grounding: .notFound)
        let plan = Plan(latex: ["a = b"], context: [ungroundedItem], steps: [], missing: [], model: "gpt-6.1-terra", defines: "a.")
        checkModel.report = Report(
            plan: plan, results: [], script: "", paperTitle: nil, effort: "high", page: nil, limits: [], kernel: "", seconds: 1.0,
            paperKey: nil, contextStatus: .selectionOnly(reason: "App does not expose which document it shows, so only the selection was read.")
        )
        checkModel.phase = .done
        let checkView = NSHostingView(rootView: ResultView(model: checkModel).background(Color(nsColor: .windowBackgroundColor)))
        checkView.frame = CGRect(x: 0, y: 0, width: 460, height: 600)
        let checkWindow = NSWindow(contentRect: checkView.frame, styleMask: .borderless, backing: .buffered, defer: false)
        checkWindow.contentView = checkView
        checkView.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        XCTAssertNotNil(checkView.bitmapImageRepForCachingDisplay(in: checkView.bounds))

        let glossaryFile = try tempFileURL()
        defer { try? FileManager.default.removeItem(at: glossaryFile.deletingLastPathComponent()) }
        let glossaryStore = GlossaryStore(fileURL: glossaryFile)
        glossaryStore.record(items: [
            ContextItem(id: "m", kind: .domain, latex: "m>0", wolfram: "m > 0", quote: "particle of mass m > 0", grounding: .paper(page: 1)),
            ContextItem(id: "w0", kind: .definition, latex: #"\omega_0=\sqrt{k/m}"#, symbol: #"Subscript[\[Omega], 0]"#, wolfram: "Sqrt[k/m]", grounding: .user),
        ], for: "/papers/osc.pdf", paperTitle: "osc.pdf")
        let glossaryModel = GlossaryModel(store: glossaryStore)
        let glossaryView = NSHostingView(rootView: GlossaryView(glossary: glossaryModel) {}.background(Color(nsColor: .windowBackgroundColor)))
        glossaryView.frame = CGRect(x: 0, y: 0, width: 580, height: 500)
        let glossaryWindow = NSWindow(contentRect: glossaryView.frame, styleMask: .borderless, backing: .buffered, defer: false)
        glossaryWindow.contentView = glossaryView
        glossaryView.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        XCTAssertNotNil(glossaryView.bitmapImageRepForCachingDisplay(in: glossaryView.bounds))

        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let png = rep.representation(using: .png, properties: [:])!

        let plotModel = PlotModel(finder: PaperFinder())
        let plotPlan = PlotPlan(
            latex: ["E(x,y) = -2J(\\cos x + \\cos y)"],
            kind: .surface,
            reason: "Shows band.",
            curves: [PlotCurve(id: 1, wolfram: "-2 J (Cos[x] + Cos[y])", label: "capE[x,y]")],
            variables: [
                PlotVariable(id: 1, name: "x", latex: "x", from: "-Pi", to: "Pi"),
                PlotVariable(id: 2, name: "y", latex: "y", from: "-Pi", to: "Pi"),
            ],
            parameters: [PlotParameter(id: 1, name: "J", latex: "J", value: "1", why: "unit", quote: "", grounding: .notFound)],
            context: [ContextItem(id: "c1", kind: .domain, latex: "J>0", wolfram: "J > 0", grounding: .notFound)],
            model: "gpt-6.1-terra"
        )
        plotModel.report = PlotReport(
            plan: plotPlan, image: png, tex: ["-2J(\\cos x + \\cos y)"], plotted: ["-2 (Cos[x] + Cos[y])"], notes: [], script: "",
            paperTitle: nil, page: nil, limits: [], effort: "high", kernel: "Wolfram", seconds: 1.0,
            paperKey: nil, contextStatus: .textOnly(reason: "Only scraped text was read, without page images.")
        )
        plotModel.phase = .done
        let plotView = NSHostingView(rootView: PlotView(model: plotModel).background(Color(nsColor: .windowBackgroundColor)))
        plotView.frame = CGRect(x: 0, y: 0, width: 520, height: 800)
        let plotWindow = NSWindow(contentRect: plotView.frame, styleMask: .borderless, backing: .buffered, defer: false)
        plotWindow.contentView = plotView
        plotView.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        XCTAssertNotNil(plotView.bitmapImageRepForCachingDisplay(in: plotView.bounds))
    }

    @MainActor
    func testConfirmContextImmediatelyUpdatesGlossaryModel() throws {
        let file = try tempFileURL()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let store = GlossaryStore(fileURL: file)
        let glossaryModel = GlossaryModel(store: store)
        XCTAssertEqual(glossaryModel.factCount, 0)

        let checkModel = CheckModel(glossary: glossaryModel)
        let checkItem = ContextItem(id: "g", kind: .domain, latex: #"\gamma>0"#, wolfram: #"\[Gamma] > 0"#, grounding: .notFound)
        let plan = Plan(latex: ["a = b"], context: [checkItem], steps: [], missing: [], model: "gpt-6.1-terra", defines: "a.")
        checkModel.report = Report(
            plan: plan, results: [], script: "", paperTitle: "osc.pdf", effort: "high", page: 1, limits: [], kernel: "", seconds: 1.0,
            paperKey: "/papers/osc.pdf", contextStatus: .fullPDF
        )
        checkModel.phase = .done

        checkModel.confirmContext("g")
        XCTAssertEqual(checkModel.report?.plan.context.first?.grounding, .user)
        XCTAssertTrue(checkModel.isEdited)
        XCTAssertEqual(glossaryModel.factCount, 1)
        XCTAssertEqual(store.entries(for: "/papers/osc.pdf").first?.grounding, .user)

        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let png = rep.representation(using: .png, properties: [:])!
        let plotModel = PlotModel(finder: PaperFinder(), glossary: glossaryModel)
        let plotItem = ContextItem(id: "c1", kind: .domain, latex: "J>0", wolfram: "J > 0", grounding: .notFound)
        let plotPlan = PlotPlan(
            latex: ["E = -2J"], kind: .line, reason: "test", curves: [], variables: [], parameters: [], context: [plotItem], model: "gpt-6.1-terra"
        )
        plotModel.report = PlotReport(
            plan: plotPlan, image: png, tex: [], plotted: [], notes: [], script: "",
            paperTitle: "osc.pdf", page: 1, limits: [], effort: "high", kernel: "Wolfram", seconds: 1.0,
            paperKey: "/papers/osc.pdf", contextStatus: .fullPDF
        )
        plotModel.phase = .done

        plotModel.confirmContext("c1")
        XCTAssertEqual(plotModel.report?.plan.context.first?.grounding, .user)
        XCTAssertTrue(plotModel.isEdited)
        XCTAssertEqual(glossaryModel.factCount, 2)
        XCTAssertEqual(store.entries(for: "/papers/osc.pdf").count, 2)
        XCTAssertTrue(store.entries(for: "/papers/osc.pdf").allSatisfy { $0.grounding == .user })
    }
}
