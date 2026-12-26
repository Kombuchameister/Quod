import AppKit
import XCTest
@testable import Quod
@testable import QuodCore

/// What is sent goes to the provider that the user agreed to, and a check that was stopped sends nothing. No model is asked here.
@MainActor
final class SendingTests: XCTestCase {
    private final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [String] = []
        func add(_ line: String) { lock.withLock { lines.append(line) } }
        var all: [String] { lock.withLock { lines } }
    }

    /// Opened by the test, whether or not the task that waits for it was cancelled, as a slow lookup would go on.
    private actor Gate {
        private var isOpen = false
        private var waiting: [CheckedContinuation<Void, Never>] = []
        func open() { isOpen = true; waiting.forEach { $0.resume() }; waiting = [] }
        func wait() async { if !isOpen { await withCheckedContinuation { waiting.append($0) } } }
    }

    private let picture: CGImage = {
        let context = CGContext(data: nil, width: 40, height: 20, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        return context.makeImage()!
    }()

    private func outside(_ log: Log, agreed: @escaping @MainActor @Sendable () -> ModelProvider? = { .gemini }, status: ContextStatus = .selectionOnly(reason: "")) -> Outside {
        let picture = picture
        return Outside(agreed: agreed, images: { _, _ in (picture, nil) }, paper: { _, _ in .init(status: status, sourceKey: "key") }, engine: { provider, effort, _ in
            var engine = Engine(provider: provider, effort: effort)
            engine.requireMathEngine = { _, _ in }
            engine.client.standIn = { question in
                log.add("\(provider.rawValue): \(question.supplemental)")
                throw QuodError("No model is asked in tests.")
            }
            return engine
        })
    }

    private func board(_ text: String) -> NSPasteboard {
        let board = NSPasteboard.withUniqueName()
        board.clearContents()
        board.setString(text, forType: .string)
        return board
    }

    private func until(_ what: String, _ holds: () -> Bool) async throws {
        for _ in 0..<500 { if holds() { return }; try await Task.sleep(for: .milliseconds(10)) }
        XCTFail("Waited in vain: \(what)")
    }

    private func paperFile() throws -> URL {
        let file = FileManager.default.temporaryDirectory.appending(path: "quod-sending-\(UUID().uuidString).pdf")
        var box = CGRect(x: 0, y: 0, width: 100, height: 100)
        let context = try XCTUnwrap(CGContext(file as CFURL, mediaBox: &box, nil))
        context.beginPDFPage(nil); context.endPDFPage(); context.closePDF()
        addTeardownBlock { try? FileManager.default.removeItem(at: file) }
        return file
    }

    private func report() -> Report {
        Report(plan: Plan(latex: [], context: [], steps: [], missing: [], model: ""), results: [], script: "", limits: [], kernel: "", seconds: 0, contextStatus: .attachedPDF)
    }
    private func plotReport() -> PlotReport {
        let plan = PlotPlan(latex: [], kind: .line, reason: "", curves: [], variables: [], parameters: [], context: [], model: "")
        return PlotReport(plan: plan, image: Data(), tex: [], plotted: [], notes: [], script: "", limits: [], kernel: "", seconds: 0, contextStatus: .attachedPDF)
    }

    func testAttachingAndRemovingAPDFAsksFirst() async throws {
        let log = Log(), file = try paperFile()
        let finder = PaperFinder(attachedStore: AttachedPDFStore(fileURL: FileManager.default.temporaryDirectory.appending(path: "quod-sending-\(UUID().uuidString).json")))
        for answer in [nil, ModelProvider.codex] {
            var asked = 0
            let outside = outside(log, agreed: { asked += 1; return answer }, status: .attachedPDF)
            let check = CheckModel(finder: finder, outside: outside), plot = PlotModel(finder: finder, outside: outside)
            check.checkClipboard(with: .gemini, from: board("a = b"))
            plot.plotClipboard(with: .gemini, from: board("a = b"))
            try await until("the first requests") { !check.isWorking && !plot.isWorking }
            XCTAssertEqual(asked, 0, "The user agreed before the selection was made")
            (check.report, plot.report) = (report(), plotReport())
            XCTAssertTrue(check.canDetachPDF && plot.canDetachPDF)
            // Xcode 26 can not work out the type of this list by itself.
            let actions: [@MainActor () -> Void] = [{ check.attachPDF(file) }, { check.detachPDF() }, { plot.attachPDF(file) }, { plot.detachPDF() }, { check.again() }, { plot.again() }]
            for (index, act) in actions.enumerated() {
                (check.report, plot.report) = (report(), plotReport())
                let before = log.all.count
                act()
                XCTAssertEqual(asked, index + 1, "\(index)")
                try await until("request \(index)") { !check.isWorking && !plot.isWorking }
                XCTAssertEqual(log.all.dropFirst(before).map { $0.prefix(6) }, answer == nil ? [] : ["codex:"], "\(index)")
            }
            // Check Again and Redraw ask no model, so they ask the user nothing.
            check.recheck()
            plot.redraw()
            XCTAssertEqual(asked, 6)
            check.cancel()
            plot.cancel()
        }
    }

    func testTheProviderAgreedToIsTheOneAsked() async throws {
        let set = UserDefaults.standard.string(forKey: ModelProvider.providerKey)
        defer { UserDefaults.standard.set(set, forKey: ModelProvider.providerKey) }
        let log = Log(), gate = Gate()
        var outside = outside(log, agreed: { ModelProvider.current })
        outside.paper = { _, _ in await gate.wait(); return .init(status: .selectionOnly(reason: "")) }
        let check = CheckModel(outside: outside), plot = PlotModel(finder: PaperFinder(), outside: outside)
        ModelProvider.current = .gemini
        let agreed = try XCTUnwrap(outside.agreed())
        check.check(.zero, with: agreed)
        plot.plot(.zero, with: agreed)
        ModelProvider.current = .claude
        await gate.open()
        try await until("both requests") { !check.isWorking && !plot.isWorking }
        XCTAssertEqual(log.all.map { $0.prefix(7) }, ["gemini:", "gemini:"])
        // The notice is for the provider that is then used.
        let name = "quod-sending-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        XCTAssertEqual(SendingNotice.agreed(in: defaults) { _ in ModelProvider.current = .codex; return true }, .claude)
        XCTAssertNil(SendingNotice.agreed(in: defaults) { _ in false })
    }

    /// An older check that is still looking for its paper when a newer one starts.
    func testAReplacedCheckSendsNothingAndChangesNothing() async throws {
        for fromScreen in [true, false] {
            let log = Log(), gate = Gate(), started = Log()
            var outside = outside(log)
            outside.paper = { _, _ in
                started.add("lookup")
                guard started.all.count <= 2 else { return .init(status: .selectionOnly(reason: ""), sourceKey: "new") }
                await gate.wait()
                return .init(status: .selectionOnly(reason: ""), sourceKey: "old")
            }
            let check = CheckModel(outside: outside), plot = PlotModel(finder: PaperFinder(), outside: outside)
            if fromScreen { check.check(.zero, with: .gemini); plot.plot(.zero, with: .gemini) } else {
                check.checkClipboard(with: .gemini, from: board("old")); plot.plotClipboard(with: .gemini, from: board("old"))
            }
            try await until("the old lookups") { started.all.count == 2 }
            check.checkClipboard(with: .gemini, from: board("new"))
            plot.plotClipboard(with: .gemini, from: board("new"))
            try await until("the new requests") { !check.isWorking && !plot.isWorking }
            await gate.open()
            try await Task.sleep(for: .milliseconds(200))
            XCTAssertEqual(log.all.count, 2, "\(log.all)")
            XCTAssertTrue(log.all.allSatisfy { $0.hasSuffix("new") }, "\(log.all)")
            XCTAssertEqual([check.selection?.clipboardText, plot.selection?.clipboardText], ["new", "new"])
            XCTAssertNil(check.thumbnail)
        }
    }

    /// The panel says what the model got, which depends on whether there was a picture of the window.
    func testWhatWasSentIsSaid() async throws {
        let log = Log(), picture = picture
        var engine = Engine(provider: .gemini)
        engine.requireMathEngine = { _, _ in }
        engine.client.standIn = { question in
            log.add(question.pictures.map(\.label).joined(separator: ", "))
            return (.object(["defines": .string("It names a quantity."), "steps": .array([])]), "none")
        }
        let status = ContextStatus.selectionOnly(reason: "Preview does not expose which document it shows.")
        let window = " The selection and a picture of its window were sent instead.", alone = " Only the selection was sent."
        for (selection, pictures, said) in [
            (Selection(image: picture, window: picture, contextStatus: status), "The window:, The selection:", window),
            (Selection(image: picture, contextStatus: status), "The selection:", alone),
            (Selection(clipboardText: "a = b", contextStatus: status), "", alone),
        ] {
            let report = try await engine.check(selection)
            XCTAssertEqual(log.all.last, pictures)
            XCTAssertEqual(report.contextStatus, .selectionOnly(reason: "Preview does not expose which document it shows." + said))
        }
        // With a paper the window stays on this Mac, and nothing is said of it.
        let paper = Paper(title: "notes.tex", pages: ["Let a = b."], key: "notes")
        let report = try await engine.check(Selection(image: picture, window: picture, paper: paper, contextStatus: .textFile))
        XCTAssertFalse(log.all.last?.contains("window") ?? true)
        XCTAssertEqual(report.contextStatus, .textFile)
        // No text claims more than that by itself.
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../../Sources")
        for case let file as URL in FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)!.allObjects where file.pathExtension == "swift" {
            XCTAssertFalse(try String(contentsOf: file, encoding: .utf8).contains("only the selection was read"), file.lastPathComponent)
        }
    }

    // MARK: The clipboard

    private let copied = "Throughout we assume that the coupling is positive, J > 0"

    /// Stands in for the frontmost window's document, the user's answer about it and the model. A model that `fails` answers nothing.
    private func outside(_ log: Log, paper: Paper, sends: Bool, fails: @escaping @Sendable () -> Bool = { false }) -> Outside {
        var outside = Outside(agreed: { .gemini }, paper: { _, _ in .init(paper: paper, status: .textFile, sourceKey: "key") }, engine: { provider, effort, _ in
            var engine = Engine(provider: provider, effort: effort)
            engine.requireMathEngine = { _, _ in }
            engine.client.standIn = { question in
                log.add(question.document + question.supplemental + question.pictures.map(\.label).joined())
                if fails() { throw QuodError("No answer.") }
                return (.object(["defines": .string("It names a quantity."), "steps": .array([])]), "none")
            }
            return engine
        })
        outside.sendsPaper = { log.add("asked about \($0.title)"); return sends }
        return outside
    }

    /// What is on the clipboard may come from another document than the one in front.
    func testAnUnrelatedPaperIsNotSentWithTheClipboard() async throws {
        let secret = "An unpublished remark about something else."
        let unrelated = Paper(title: "other.pdf", pages: [secret, "Here J > 0 as well."], key: "other")
        for text in ["J > 0", copied, "\\frac{\\partial^2 u}{\\partial t^2} = c^2 \\nabla^2 u"] {
            for sends in [false, true] {
                let log = Log(), outside = outside(log, paper: unrelated, sends: sends)
                let check = CheckModel(outside: outside), plot = PlotModel(finder: PaperFinder(), outside: outside)
                check.checkClipboard(with: .gemini, from: board(text))
                try await until("the check") { !check.isWorking }
                // The plot fails after its request, since the stand-in answers with no plot.
                plot.plotClipboard(with: .gemini, from: board(text))
                try await until("the plot") { !plot.isWorking }
                let requests = log.all.filter { !$0.hasPrefix("asked") }
                XCTAssertEqual(log.all.filter { $0.hasPrefix("asked") }, ["asked about other.pdf", "asked about other.pdf"], text)
                XCTAssertEqual(requests.count, 2, text)
                XCTAssertTrue(requests.allSatisfy { $0.contains(text) && $0.contains(secret) == sends && $0.contains("other.pdf") == sends }, "\(requests)")
                XCTAssertEqual([check.selection?.paper?.title, plot.selection?.paper?.title], sends ? ["other.pdf", "other.pdf"] : [nil, nil])
                XCTAssertEqual(check.report?.paperTitle, sends ? "other.pdf" : nil)
                if !sends {
                    XCTAssertEqual(check.report?.contextStatus, .selectionOnly(reason: "You left out other.pdf, which is open in the frontmost window. Attach or drop a PDF for paper context. Only the selection was sent."))
                }
            }
        }
    }

    func testThePaperThatWasCopiedFromIsSentWithoutAsking() async throws {
        let paper = Paper(title: "mine.pdf", pages: ["Introduction.", "2 Model. Throughout we assume that the\ncoupling is positive, J > 0. Then"], key: "mine")
        let log = Log(), outside = outside(log, paper: paper, sends: false)
        let check = CheckModel(outside: outside)
        check.checkClipboard(with: .gemini, from: board(copied))
        try await until("the check") { !check.isWorking }
        XCTAssertEqual(log.all.count, 1)
        XCTAssertTrue(log.all[0].contains("mine.pdf"))
        XCTAssertEqual(check.report?.contextStatus, .textFile)
        // The same words with another sign come from elsewhere, and a picture can not be looked up.
        check.checkClipboard(with: .gemini, from: board(copied.replacingOccurrences(of: ">", with: "<")))
        try await until("the second check") { !check.isWorking }
        let image = NSPasteboard.withUniqueName()
        image.clearContents()
        image.setData(try XCTUnwrap(Pictures.png(picture)), forType: .png)
        check.checkClipboard(with: .gemini, from: image)
        try await until("the third check") { !check.isWorking }
        XCTAssertEqual(log.all.filter { $0.hasPrefix("asked") }.count, 2)
        XCTAssertNil(check.selection?.paper)
    }

    /// The window in front of which something was copied need not be the one it came from, so a PDF attached to it stays with it alone.
    func testAPDFAttachedToAClipboardResultIsNotRememberedForTheWindow() async throws {
        let log = Log(), picture = picture, first = try paperFile(), second = try paperFile()
        let store = AttachedPDFStore(fileURL: FileManager.default.temporaryDirectory.appending(path: "quod-sending-\(UUID().uuidString).json"))
        let finder = PaperFinder(attachedStore: store)
        let mine = Paper(title: "mine.pdf", pages: [copied], key: "mine")
        // Without a paper in front, with one that was left out, and with one that was used.
        for (paper, sends) in [(nil, false), (Paper(title: "other.pdf", pages: ["x"], key: "other"), false), (mine, true)] as [(Paper?, Bool)] {
            var outside = outside(log, paper: mine, sends: sends)
            outside.paper = { _, _ in .init(paper: paper, status: paper == nil ? .selectionOnly(reason: "") : .textFile, sourceKey: "key") }
            let check = CheckModel(finder: finder, outside: outside), plot = PlotModel(finder: finder, outside: outside)
            check.checkClipboard(with: .gemini, from: board(copied))
            plot.plotClipboard(with: .gemini, from: board(copied))
            try await until("the check") { !check.isWorking && !plot.isWorking }
            let before = [check.report?.paperTitle, check.report?.contextStatus.map { "\($0)" }]
            XCTAssertFalse(check.canDetachPDF)
            for file in [first, second] {
                check.attachPDF(file)
                plot.attachPDF(file)
                try await until("the attached PDF") { !check.isWorking && !plot.isWorking }
                XCTAssertEqual(check.report?.paperTitle, file.lastPathComponent)
                XCTAssertTrue(check.canDetachPDF && check.makePinnedCopy().canDetachPDF)
                let remembered = await finder.attachedPaper(for: "key")
                XCTAssertNil(remembered)
            }
            // Both PDFs are gone then, and it is as it was.
            check.detachPDF()
            try await until("the check without it") { !check.isWorking }
            XCTAssertEqual([check.report?.paperTitle, check.report?.contextStatus.map { "\($0)" }], before)
            XCTAssertFalse(check.canDetachPDF)
        }
        XCTAssertTrue(store.allRecords().isEmpty)

        // For a selection on the screen the window is the right one, and it is remembered until it is removed there.
        var outside = outside(log, paper: mine, sends: false)
        outside.images = { _, _ in (picture, nil) }
        let mark = Paper(title: "attached", pages: [])
        outside.paper = { finder, _ in
            if let paper = await finder.attachedPaper(for: "key") { return .init(paper: paper, status: .attachedPDF, sourceKey: "key") }
            return .init(paper: mark, status: .textFile, sourceKey: "key")
        }
        let check = CheckModel(finder: finder, outside: outside)
        check.check(.zero, with: .gemini)
        try await until("the check") { !check.isWorking }
        check.attachPDF(first)
        try await until("the attached PDF") { !check.isWorking }
        var remembered = await finder.attachedPaper(for: "key")
        XCTAssertNotNil(remembered)
        // Something copied in front of that window may use its PDF if the user says so. Removed there, the window's own document is
        // not taken without asking either.
        let asked = log.all.filter { $0.hasPrefix("asked") }.count
        outside.sendsPaper = { log.add("asked about \($0.title)"); return $0.title != "attached" }
        let clipboard = CheckModel(finder: finder, outside: outside)
        clipboard.checkClipboard(with: .gemini, from: board("J > 0"))
        try await until("the clipboard") { !clipboard.isWorking }
        XCTAssertTrue(clipboard.canDetachPDF)
        clipboard.detachPDF()
        try await until("the clipboard without it") { !clipboard.isWorking }
        remembered = await finder.attachedPaper(for: "key")
        XCTAssertNil(remembered)
        XCTAssertEqual(log.all.filter { $0.hasPrefix("asked") }.count, asked + 2)
        XCTAssertNil(clipboard.selection?.paper)
    }

    func testTheQuestionAboutADocumentNamesItAndLeavesItOutOnReturn() {
        let alert = PaperNotice.alert(for: Paper(title: "other.pdf", pages: []))
        XCTAssertTrue(alert.messageText.contains("other.pdf"))
        XCTAssertEqual(alert.buttons.map(\.title), ["Leave Out", "Send Document"])
        XCTAssertEqual(alert.buttons.map(\.keyEquivalent), ["\r", ""])
    }

    // MARK: History

    /// A result and the paper it was made with stay together, also in history, whether a second reading comes back or fails.
    func testAResultKeepsItsOwnPaper() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "quod-sending-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let log = Log(), failures = Log(), file = try paperFile(), other = try paperFile()
        let paper = Paper(title: "mine.pdf", pages: [copied], key: "mine")
        var outside = outside(log, paper: paper, sends: true, fails: { !failures.all.isEmpty })
        let history = HistoryModel(store: HistoryStore(directory: folder.appending(path: "history")))
        let finder = PaperFinder(attachedStore: AttachedPDFStore(fileURL: folder.appending(path: "attached.json")))
        let check = CheckModel(history: history, finder: finder, outside: outside)
        func saved() throws -> (report: String?, selection: String?) {
            let loaded = try XCTUnwrap(history.load(try XCTUnwrap(history.entries.first)))
            guard case .check(let report) = loaded.payload else { XCTFail("No check"); return (nil, nil) }
            return (report.paperTitle, loaded.selection?.paper?.title)
        }
        check.checkClipboard(with: .gemini, from: board(copied))
        try await until("the check") { !check.isWorking }
        XCTAssertTrue(try saved() == ("mine.pdf", "mine.pdf"))

        check.attachPDF(file)
        try await until("the attached PDF") { !check.isWorking }
        XCTAssertEqual(check.refineProblem, "")
        XCTAssertTrue(try saved() == (file.lastPathComponent, file.lastPathComponent))

        failures.add("from now on")
        for act in [{ check.attachPDF(other) }, { check.detachPDF() }] {
            act()
            try await until("the failure") { !check.isWorking }
            XCTAssertEqual(check.refineProblem, "No answer.")
            XCTAssertEqual([check.report?.paperTitle, check.selection?.paper?.title], [file.lastPathComponent, file.lastPathComponent])
            XCTAssertTrue(try saved() == (file.lastPathComponent, file.lastPathComponent))
        }

        // Opened again, it is the attached PDF that is sent, and no other.
        outside = self.outside(log, paper: paper, sends: true)
        let reopened = CheckModel(history: history, finder: finder, outside: outside)
        let entry = try XCTUnwrap(history.entries.first), loaded = try XCTUnwrap(history.load(entry))
        guard case .check(let report) = loaded.payload else { return XCTFail("No check") }
        reopened.show(entryID: entry.id, report: report, thumbnail: nil, selection: loaded.selection)
        reopened.again()
        try await until("the second reading") { !reopened.isWorking }
        XCTAssertTrue(try XCTUnwrap(log.all.last).contains(file.lastPathComponent))
        XCTAssertFalse(try XCTUnwrap(log.all.last).contains("mine.pdf"))
        XCTAssertEqual(history.entries.count, 1)
    }

    func testAPlotKeepsItsOwnPaper() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "quod-sending-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let log = Log(), history = HistoryModel(store: HistoryStore(directory: folder.appending(path: "history")))
        let selections = ["first", "second"].map { Selection(clipboardText: "x", paper: Paper(title: $0, pages: [])) }
        let id = history.record(plotReport(), thumbnail: nil, selection: selections[0])
        history.update(id, plot: plotReport(), selection: selections[1])
        XCTAssertEqual(history.load(history.entries[0])?.selection?.paper?.title, "second")
        history.update(id, plot: plotReport(), selection: nil)
        XCTAssertNil(history.load(history.entries[0])?.selection)
        // A reading that fails leaves the plot its paper.
        let paper = Paper(title: "mine.pdf", pages: [copied], key: "mine")
        let finder = PaperFinder(attachedStore: AttachedPDFStore(fileURL: folder.appending(path: "attached.json")))
        let plot = PlotModel(finder: finder, outside: outside(log, paper: paper, sends: true, fails: { true }))
        plot.show(entryID: id, report: plotReport(), thumbnail: nil, selection: selections[1])
        plot.attachPDF(try paperFile())
        try await until("the failure") { !plot.isWorking }
        XCTAssertEqual(plot.redrawProblem, "No answer.")
        XCTAssertEqual(plot.selection?.paper?.title, "second")
    }

    // MARK: Programs

    private func run(_ script: String) async throws -> Subprocess.Output {
        try await Subprocess.run("/bin/sh", ["-c", script], environment: Subprocess.environment(), directory: FileManager.default.temporaryDirectory, timeout: 20)
    }

    func testAStoppedTaskStartsNoProgram() async throws {
        let mark = FileManager.default.temporaryDirectory.appending(path: "quod-mark-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: mark) }
        let task = Task { () -> Void in
            while !Task.isCancelled { await Task.yield() }
            _ = try await run("touch '\(mark.path)'")
        }
        task.cancel()
        do { try await task.value; XCTFail("It ran") } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        XCTAssertFalse(FileManager.default.fileExists(atPath: mark.path))
        // Stopped at the last moment, after the check for it.
        let process = Process()
        (process.executableURL, process.arguments) = (URL(fileURLWithPath: "/usr/bin/touch"), [mark.path])
        let launch = Subprocess.Launch(process)
        launch.stop()
        XCTAssertThrowsError(try launch.start()) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertFalse(process.isRunning)
        XCTAssertFalse(FileManager.default.fileExists(atPath: mark.path))
    }

    func testStoppingAtAnyMomentEndsTheProgram() async throws {
        for wait in 0..<30 {
            let start = Date()
            let task = Task { try await run("exec sleep 15") }
            try await Task.sleep(for: .microseconds(wait * 400))
            task.cancel()
            do { _ = try await task.value; XCTFail("It ran to its end") } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
            XCTAssertLessThan(Date().timeIntervalSince(start), 5)
        }
        let done = try await run("echo fine")
        XCTAssertEqual(String(decoding: done.out, as: UTF8.self), "fine\n")
    }
}
