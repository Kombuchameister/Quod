import AppKit
import PDFKit
import SwiftUI
import XCTest
@testable import Quod
@testable import QuodCore

/// The setup guide with its sample page, and use without a mouse or without sight.
@MainActor
final class FirstUseTests: XCTestCase {
    func testTheGuideGoesOnlyAsFarAsWhatIsDone() {
        func next(_ done: Bool...) -> WelcomeModel.Step? { WelcomeModel.next(permissions: done[0], model: done[1], engine: done[2], sample: done[3]) }
        XCTAssertEqual(next(false, true, true, false), .permissions)
        XCTAssertEqual(next(true, false, false, false), .model)
        XCTAssertEqual(next(true, true, false, false), .engine)
        XCTAssertEqual(next(true, true, true, false), .sample)
        XCTAssertNil(next(true, true, true, true))
        XCTAssertEqual(next(true, false, true, true), .model, "What is lost again is asked for again")
    }

    func testACheckCountsOnlyAtTheLastStep() {
        let model = WelcomeModel()
        (model.screen, model.accessibility, model.modelProblem, model.engine) = (true, true, "", nil)
        model.checkFinished()
        XCTAssertFalse(model.isSampleDone)
        model.engine = .sympy
        model.checkFinished()
        XCTAssertTrue(model.isSampleDone)
        XCTAssertNil(model.current)
    }

    func testTheSamplePageCanBeReadAndSaysWhatItsEquationsNeed() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "quod-sample-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        try SamplePage.write(to: url, shortcut: "⌃⌥Q")
        let paper = try XCTUnwrap(Paper(file: url))
        XCTAssertEqual(paper.pages.count, 1)
        let text = paper.pages[0].split(whereSeparator: \.isWhitespace).joined(separator: " ")
        for words in ["Quod Sample Page", "Press ⌃⌥Q", "where λ > 0 is a real number", "(1)", "(2)"] { XCTAssertTrue(text.contains(words), "\(words) in: \(text)") }
        if let folder = ProcessInfo.processInfo.environment["QUOD_SNAPSHOTS"], let page = PDFDocument(url: url)?.page(at: 0) {
            try Data(contentsOf: url).write(to: URL(fileURLWithPath: folder + "/Quod Sample Page.pdf"))
            let picture = page.thumbnail(of: CGSize(width: 1190, height: 1684), for: .mediaBox)
            try NSBitmapImageRep(data: try XCTUnwrap(picture.tiffRepresentation))?.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder + "/sample.png"))
        }
    }

    /// The page promises that the first equation holds and the second does not.
    private func checkSample(sympy: Bool) async throws {
        let steps = [("Integrate[t \\[Lambda] Exp[-\\[Lambda] t], {t, 0, Infinity}]", "1/\\[Lambda]"), ("Integrate[t^2 \\[Lambda] Exp[-\\[Lambda] t], {t, 0, Infinity}]", "1/\\[Lambda]^2")]
            .enumerated().map { PlannedStep(id: $0.offset + 1, left: $0.element.0, right: $0.element.1) }
        let given = [ContextItem(id: "rate", kind: .domain, latex: "\\lambda>0", wolfram: "\\[Lambda] > 0", quote: "where λ > 0", grounding: .paper(page: 1))]
        let results = sympy ? try await Checker.run(steps: steps, context: given, missing: [], with: SymPyRunner()).results
            : try await Checker.run(steps: steps, context: given, missing: [], with: WolframRunner()).results
        XCTAssertEqual(results.map(\.verdict), [.verified, .wrong], results.map(\.finding).joined(separator: " / "))
    }

    func testTheSampleComesOutAsPromisedOnSymPy() async throws {
        guard await SymPyRunner.resolvePython() != nil else { throw XCTSkip("SymPy environment not installed") }
        try await checkSample(sympy: true)
    }

    func testTheSampleComesOutAsPromisedOnWolfram() async throws {
        _ = try wolframKernel()
        try await checkSample(sympy: false)
    }

    func testNothingRunsWithoutTheSandbox() {
        XCTAssertNil(Subprocess.sandboxProblem())
        XCTAssertNotNil(Subprocess.sandboxProblem("/usr/bin/not-there"))
    }

    // MARK: Without a mouse

    func testTheArrowKeysPlaceMoveAndSizeARectangle() {
        let bounds = CGRect(x: 0, y: 0, width: 1000, height: 600), right = CGVector(dx: 20, dy: 0), down = CGVector(dx: 0, dy: -20)
        XCTAssertEqual(KeyboardSelection.step(for: 124, fine: false), right)
        XCTAssertEqual(KeyboardSelection.step(for: 125, fine: true), CGVector(dx: 0, dy: -1))
        XCTAssertNil(KeyboardSelection.step(for: 0, fine: false))
        func next(_ rect: CGRect?, _ step: CGVector, sizing: Bool = false, near point: CGPoint? = nil) -> CGRect {
            KeyboardSelection.next(after: rect, step: step, sizing: sizing, near: point, within: bounds)
        }
        let first = next(nil, right)
        XCTAssertEqual(first, CGRect(x: 340, y: 260, width: 320, height: 80))
        XCTAssertEqual(next(nil, right, near: CGPoint(x: 5, y: 595)), CGRect(x: 0, y: 520, width: 320, height: 80), "It stays on the screen")
        XCTAssertEqual(next(first, down), CGRect(x: 340, y: 240, width: 320, height: 80))
        XCTAssertEqual(next(first, down, sizing: true), CGRect(x: 340, y: 240, width: 320, height: 100), "The top left corner stays")
        XCTAssertEqual(next(first, right, sizing: true), CGRect(x: 340, y: 260, width: 340, height: 80))
        XCTAssertEqual(next(CGRect(x: 0, y: 0, width: 20, height: 20), CGVector(dx: -20, dy: 0), sizing: true).width, 20)
    }

    func testReturnTakesTheRectangle() throws {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 800, height: 600), styleMask: .borderless, backing: .buffered, defer: true)
        let view = SelectionView(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        window.contentView = view
        var results: [CGRect?] = []
        view.done = { results.append($0) }
        func press(_ key: UInt16, _ held: NSEvent.ModifierFlags = []) throws {
            view.keyDown(with: try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: held, timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                              characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: key)))
        }
        try press(36)
        XCTAssertTrue(results.isEmpty, "There is nothing to take yet")
        try press(124)
        try press(124)
        try press(125, .shift)
        try press(36)
        XCTAssertEqual(results, [CGRect(x: 260, y: 240, width: 320, height: 100)])
        XCTAssertTrue(view.usedKeys)
    }

    // MARK: Without sight

    /// What VoiceOver would meet. SwiftUI's elements answer the questions of the protocol without declaring it.
    private struct Element { var role: String, words: [String] }

    private func elements(under root: Any) -> [Element] {
        guard let object = root as? NSObject else { return [] }
        func ask(_ name: String) -> Any? {
            let question = NSSelectorFromString(name)
            return object.responds(to: question) ? object.perform(question)?.takeUnretainedValue() : nil
        }
        func words(_ name: String) -> String { (ask(name) as? String) ?? (ask(name) as? NSAttributedString)?.string ?? "" }
        let element = Element(role: words("accessibilityRole"), words: ["accessibilityLabel", "accessibilityTitle", "accessibilityHelp", "accessibilityValue"].map(words))
        return [element] + ((ask("accessibilityChildren") as? [Any]) ?? []).flatMap { elements(under: $0) }
    }

    private func show(_ view: some View, height: CGFloat) -> (NSWindow, [Element]) {
        let host = NSHostingView(rootView: view.frame(width: 520, height: height))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 520, height: height), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        // SwiftUI builds its elements only once something like VoiceOver asks for them, and this is how that shows.
        NSApplication.shared.accessibilitySetValue(true, forAttribute: NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface"))
        window.orderFrontRegardless()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        return (window, elements(under: host))
    }

    private func said(_ element: Element) -> String { element.words.first { !$0.isEmpty } ?? "" }

    private func expectNames(_ found: [Element], _ place: String) {
        let controls: [NSAccessibility.Role] = [.button, .checkBox, .popUpButton, .menuButton, .slider, .textField, .textArea, .disclosureTriangle, .radioButton]
        for element in found where controls.contains(where: { $0.rawValue == element.role }) {
            // What is typed in a field is not its name.
            XCTAssertFalse(element.words.prefix(3).allSatisfy(\.isEmpty), "\(place): a \(element.role) has no name, \(element.words)")
        }
    }

    func testEveryControlOfAResultHasAName() throws {
        let model = CheckModel()
        let steps = [PlannedStep(id: 1, left: "a^2", right: "b"), PlannedStep(id: 2, left: "a", right: "c")]
        let context = [ContextItem(id: "a", kind: .domain, latex: "a>0", wolfram: "a > 0", quote: "with a > 0", grounding: .paper(page: 1)),
                       ContextItem(id: "w", kind: .domain, latex: #"\omega>0"#, wolfram: "w > 0", grounding: .notFound)]
        let results = [StepResult(step: steps[0], verdict: .conditional, finding: "It relies on $\\omega>0$.", readLeft: "a^2", readRight: "b"),
                       StepResult(step: steps[1], verdict: .wrong, finding: "The two sides differ.", readLeft: "a", readRight: "c")]
        let report = Report(plan: Plan(latex: ["a^2=b"], context: context, steps: steps, missing: [], model: "test"), results: results, script: "1", paperTitle: "paper.pdf", page: 3, limits: [], kernel: "", seconds: 1)
        (model.report, model.phase) = (report, .done)
        let (window, found) = show(ResultView(model: model), height: 1000)
        defer { window.close() }
        let names = found.map(said)
        XCTAssertGreaterThan(found.count, 20, "SwiftUI built no elements, so nothing was tested")
        expectNames(found, "Result")
        for name in ["Step 1: Conditional", "Step 2: Does Not Hold"] { XCTAssertTrue(names.contains(name), "\(name) in \(names)") }
        for action in ["Use ", "Edit ", "Confirm "] { XCTAssertTrue(names.contains { $0.hasPrefix(action) && $0.count > action.count }, "\(action) in \(names)") }
        XCTAssertEqual(Speech.summary(of: report), "Does Not Hold. Step 1: Conditional. Step 2: Does Not Hold.")
    }

    /// What pairs the old results with an edited plan is switched off until it has been checked or drawn again.
    func testAnEditedPlanIsNotExportedWithOldResults() throws {
        let set = UserDefaults.standard.object(forKey: "showsPlotScript")
        UserDefaults.standard.set(true, forKey: "showsPlotScript")
        defer { UserDefaults.standard.set(set, forKey: "showsPlotScript") }
        let picture = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 40, pixelsHigh: 30, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                     colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)?.representation(using: .png, properties: [:]))
        let plan = PlotPlan(latex: ["x"], kind: .line, reason: "", curves: [], variables: [], parameters: [], context: [], model: "test")
        let plot = PlotModel(finder: PaperFinder())
        plot.report = PlotReport(plan: plan, image: picture, tex: ["x"], plotted: ["x"], notes: [], script: "1", limits: [], kernel: "", seconds: 1)
        plot.phase = .done
        let exports = ["Copy Image", "Save…", "Copy Script"]
        func enabled() -> [String: Bool] {
            let (window, _) = show(PlotView(model: plot), height: 1000)
            defer { window.close() }
            var found: [String: Bool] = [:]
            func look(_ root: Any) {
                guard let object = root as? NSObject else { return }
                let name = elements(under: object).first.map(said) ?? ""
                if exports.contains(name), object.responds(to: NSSelectorFromString("isAccessibilityEnabled")) { found[name] = object.value(forKey: "accessibilityEnabled") as? Bool }
                if object.responds(to: NSSelectorFromString("accessibilityChildren")) { (object.value(forKey: "accessibilityChildren") as? [Any] ?? []).forEach(look) }
            }
            look(window.contentView as Any)
            return found
        }
        XCTAssertTrue(plot.canExport)
        XCTAssertEqual(enabled(), Dictionary(uniqueKeysWithValues: exports.map { ($0, true) }))
        plot.edit { $0.logX = true }
        XCTAssertFalse(plot.canExport)
        XCTAssertEqual(enabled(), Dictionary(uniqueKeysWithValues: exports.map { ($0, false) }))
        plot.isEdited = false
        XCTAssertTrue(plot.canExport)

        let check = CheckModel()
        XCTAssertFalse(check.canExport)
        check.report = Report(plan: Plan(latex: [], context: [], steps: [], missing: [], model: "test"), results: [], script: "", limits: [], kernel: "", seconds: 1)
        XCTAssertTrue(check.canExport)
        check.edit { $0.latex = ["y"] }
        XCTAssertFalse(check.canExport)
    }

    func testEveryControlOfTheGuideHasAName() throws {
        for step in WelcomeModel.Step.allCases {
            let model = WelcomeModel()
            let (window, _) = show(WelcomeView(model: model), height: 560)
            defer { window.close() }
            // Set after the guide has looked at this Mac, so that each step is seen whatever is installed here.
            (model.screen, model.accessibility) = (step.rawValue > 1, step.rawValue > 1)
            (model.modelProblem, model.engine, model.isSampleDone) = (step.rawValue > 2 ? "" : "Codex is not signed in. Run codex login in Terminal, then try again.", step.rawValue > 3 ? .sympy : nil, false)
            model.isLookingForEngine = false
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
            XCTAssertEqual(model.current, step)
            let found = elements(under: try XCTUnwrap(window.contentView))
            XCTAssertGreaterThan(found.count, 8)
            expectNames(found, "Guide, step \(step.rawValue)")
            if let folder = ProcessInfo.processInfo.environment["QUOD_SNAPSHOTS"], let view = window.contentView {
                let image = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: image)
                try image.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(folder)/guide-\(step.rawValue).png"))
            }
        }
    }
}
