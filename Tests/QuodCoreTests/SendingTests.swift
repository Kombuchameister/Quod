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
            for (index, act) in [{ check.attachPDF(file) }, { check.detachPDF() }, { plot.attachPDF(file) }, { plot.detachPDF() }, { check.again() }, { plot.again() }].enumerated() {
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
