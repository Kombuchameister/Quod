import AppKit
import XCTest
@testable import QuodCore

final class PaperLookupTests: XCTestCase {
    /// Only these are asked to describe their pages, since others may take it for a screen reader and change how they behave.
    func testBrowsersMadeFromFirefoxAreTold() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "quod-browser-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let program = folder.appending(path: "zen")
        XCTAssertFalse(Accessible.isMadeFromFirefox(program))
        try Data().write(to: folder.appending(path: "XUL"))
        XCTAssertTrue(Accessible.isMadeFromFirefox(program))
        XCTAssertFalse(Accessible.isMadeFromFirefox(nil))
    }

    /// The search as it reads: every stretch of the page, one by one.
    private func plainly(_ target: Set<String>, _ page: [String], _ length: Int) -> Bool {
        (0...max(0, page.count - length)).contains { start in
            Double(target.intersection(page[start..<min(start + length, page.count)]).count) >= 0.85 * Double(target.count)
        }
    }

    func testAStretchIsFoundWhereverTheSlowSearchFindsIt() {
        var random = SystemRandomNumberGenerator(), found = 0
        for _ in 0..<3000 {
            let words = (0..<Int.random(in: 6...14, using: &random)).map { "w\($0)" }
            let target = Set((0..<Int.random(in: 5...8, using: &random)).map { _ in words.randomElement()! })
            let page = (0..<Int.random(in: 5...60, using: &random)).map { _ in words.randomElement()! }
            let length = Int.random(in: 5...11, using: &random)
            let expected = plainly(target, page, length)
            found += expected ? 1 : 0
            XCTAssertEqual(Paper.stands(target, in: page, within: length), expected, "\(target) \(page) \(length)")
        }
        XCTAssertTrue((300...2700).contains(found), "Both answers should come up often: \(found)")
    }

    func testAskingAgainGivesTheSamePage() {
        let paper = Paper(title: "p", pages: ["The mass of the particle is positive and constant throughout this section.",
                                              "We assume the damping rate is small compared with the resonance frequency 41 here."])
        for _ in 0..<2 {
            XCTAssertEqual(paper.page(showing: "damping rate small", window: "resonance frequency 41"), 2)
            XCTAssertEqual(paper.page(quoting: "mass of the particle is positive", hint: 2), 1)
            XCTAssertEqual(paper.page(quoting: "assume the damping rate is smaII compared with the resonance frequency", hint: 1), 2)
            XCTAssertNil(paper.page(quoting: "nothing in either page says anything like this sentence", hint: nil))
        }
    }
}

final class KnownPythonTests: XCTestCase {
    func testWhatWasFoundHoldsUntilAFolderChanges() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "quod-known-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let known = SymPyRunner.KnownPythons()
        let status = SymPyRunner.EnvironmentStatus(pythonPath: "/usr/bin/true", sympyVersion: "1.13")
        XCTAssertNil(known.status(of: "/usr/bin/true"))
        known.remember(status, folders: [folder.path])
        XCTAssertEqual(known.status(of: "/usr/bin/true"), status)
        // A package is installed.
        try FileManager.default.createDirectory(at: folder.appending(path: "matplotlib"), withIntermediateDirectories: true)
        XCTAssertNil(known.status(of: "/usr/bin/true"))
        known.remember(status, folders: [folder.path])
        known.forget("/usr/bin/true")
        XCTAssertNil(known.status(of: "/usr/bin/true"))
        // So is one in which Quod's scripts do not load.
        known.remember(.init(pythonPath: "/usr/bin/true", sympyVersion: "1.13", loadsScripts: false), folders: [folder.path])
        XCTAssertNil(known.status(of: "/usr/bin/true"))
        // An environment without SymPy is looked at anew each time.
        known.remember(.init(pythonPath: "/usr/bin/true"), folders: [folder.path])
        XCTAssertNil(known.status(of: "/usr/bin/true"))
    }
}

/// Quod may get the Python that comes with Apple's command line tools, which is 3.9.
final class OldPythonTests: XCTestCase {
    private let system = "/usr/bin/python3"

    func testEveryScriptIsReadByTheSystemPython() async throws {
        guard FileManager.default.isExecutableFile(atPath: system) else { throw XCTSkip("There is no system Python") }
        for name in ["sympy_worker.py", "sympy_check.py", "sympy_examples.py", "sympy_plot.py", "wl_to_sympy.py"] {
            let file = try SymPyRunner.resource(name)
            let done = try await Subprocess.run(system, ["-I", "-c", "import sys; compile(open(sys.argv[1], encoding='utf-8').read(), sys.argv[1], 'exec')", file.path],
                                                environment: Subprocess.environment(), directory: FileManager.default.temporaryDirectory, timeout: 60)
            XCTAssertEqual(done.status, 0, "\(name): \(String(decoding: done.err, as: UTF8.self))")
        }
    }

    func testAPythonThatCanNotLoadTheScriptsIsNotReady() async throws {
        guard let python = await SymPyRunner.resolvePython()?.path else { throw XCTSkip("SymPy environment not installed") }
        let good = await SymPyRunner.test(python)
        XCTAssertTrue(good.isReadyForCheck, good.problem)
        let folder = FileManager.default.temporaryDirectory.appending(path: "quod-scripts-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("def broken(:".utf8).write(to: folder.appending(path: "sympy_worker.py"))
        let bad = await SymPyRunner.test(python, scripts: folder)
        XCTAssertFalse(bad.isReadyForCheck)
        XCTAssertFalse(bad.isReadyForPlot)
        XCTAssertFalse(bad.sympyVersion.isEmpty)
        XCTAssertTrue(bad.problem.contains("does not load") && bad.problem.contains("SyntaxError"), bad.problem)
    }
}

/// A worker that says nothing more is given up when its time is over, and the next job gets a new one.
private func giveUp(_ start: Date, _ job: () async throws -> Void) async {
    do { try await job(); XCTFail("A stopped worker answered") } catch { XCTAssertTrue(error.localizedDescription.contains("was stopped"), error.localizedDescription) }
    let seconds = Date().timeIntervalSince(start)
    XCTAssertGreaterThan(seconds, 1.9)
    XCTAssertLessThan(seconds, 4, "The worker, not the clock, ended the wait")
}

final class PreparationSymPyTests: XCTestCase {
    func testASilentWorkerIsGivenUpWhenItsTimeIsOver() async throws {
        guard let python = await SymPyRunner.resolvePython(requirePlot: false)?.path else { throw XCTSkip("SymPy environment not installed") }
        let pool = WarmSymPyPool(idleTimeout: 30, grace: 1)
        for _ in 0..<2 {
            let answer = try await pool.run(request: Engine.sampleRequest, on: python, timeLimit: 30)
            XCTAssertTrue(answer.text.contains("VERIFIED"), answer.text)
            let id = await pool.processID
            let worker = try XCTUnwrap(id)
            XCTAssertEqual(kill(worker, SIGSTOP), 0)
            await giveUp(Date()) { _ = try await pool.run(request: Engine.sampleRequest, on: python, timeLimit: 1) }
            try await Task.sleep(for: .seconds(2))
            XCTAssertNotEqual(kill(worker, 0), 0, "The stopped worker is still there")
        }
        await pool.shutdown()
    }

    func testAPreparedWorkerIsWaitedForAndStopsWhenNothingComes() async throws {
        guard let python = await SymPyRunner.resolvePython(requirePlot: true)?.path else { throw XCTSkip("SymPy environment not installed") }
        let pool = WarmSymPyPool(idleTimeout: 1)
        let preparing = Task { await pool.prepare("plot", request: Plotter.sympyRequest(Engine.samplePlot, mode: "plot"), on: python) }
        try await Task.sleep(for: .milliseconds(100))
        // The next job waits for the worker that is starting. A second one would wait for that job, so it is told to go elsewhere.
        let before = await pool.isWorking
        XCTAssertFalse(before)
        let answer = try await pool.run(request: Engine.sampleRequest, on: python, timeLimit: 30)
        XCTAssertTrue(answer.text.contains("VERIFIED"), answer.text)
        await preparing.value
        let running = await pool.isRunning
        XCTAssertTrue(running)
        await pool.prepare("check", request: Engine.sampleRequest, on: python)
        try await Task.sleep(for: .seconds(2))
        let after = await pool.isRunning
        XCTAssertFalse(after, "Nothing came, so the worker should have stopped")
    }
}

final class PreparationKernelTests: XCTestCase {
    func testASilentKernelIsGivenUpWhenItsTimeIsOver() async throws {
        let kernel = try wolframKernel()
        let pool = WarmWolframPool(idleTimeout: 30, grace: 1)
        for _ in 0..<2 {
            let answer = try await pool.run(code: "1 + 1", on: kernel, timeLimit: 30)
            XCTAssertEqual(answer.text, "2")
            let id = await pool.processID
            let worker = try XCTUnwrap(id)
            XCTAssertEqual(kill(worker, SIGSTOP), 0)
            await giveUp(Date()) { _ = try await pool.run(code: "1 + 1", on: kernel, timeLimit: 1) }
            try await Task.sleep(for: .seconds(2))
            XCTAssertNotEqual(kill(worker, 0), 0, "The stopped kernel is still there")
        }
        await pool.shutdown()
    }

    /// Wolfram's kernel now and then locks up with the program that draws for it. Here it is stopped instead.
    func testAKernelThatLocksUpWhileItDrawsIsReplaced() async throws {
        let kernel = try wolframKernel()
        let pool = WarmWolframPool(idleTimeout: 30, stallTime: 3)
        let code = #"StringLength[ExportString[Plot[Sin[x], {x, 0, 1}], "PNG"]] > 1000"#
        let first = try await pool.run(code: code, on: kernel, timeLimit: 60)
        XCTAssertEqual(first.text, "True")
        let id = await pool.processID
        let worker = try XCTUnwrap(id)
        let drawing = Subprocess.Stall.children(of: worker)
        XCTAssertFalse(drawing.isEmpty, "The kernel draws through a program of its own")
        XCTAssertEqual(kill(worker, SIGSTOP), 0)
        let start = Date()
        let second = try await pool.run(code: code, on: kernel, timeLimit: 60)
        XCTAssertEqual(second.text, "True")
        XCTAssertLessThan(Date().timeIntervalSince(start), 30, "The time limit, not the lock-up, ended the wait")
        // A kernel that only computes is let be, though it waits for the next job with the other program at its side.
        let long = try await pool.run(code: "t = AbsoluteTime[]; n = 0; While[AbsoluteTime[] - t < 5, n++]; n > 0", on: kernel, timeLimit: 60)
        XCTAssertEqual(long.text, "True")
        XCTAssertNotEqual(kill(worker, 0), 0, "The locked kernel is still there")
        for one in drawing { XCTAssertNotEqual(kill(one, 0), 0, "What drew for it is still there") }
        await pool.shutdown()
    }

    func testAJobThatLocksUpTwiceSaysSo() async throws {
        var tries = 0
        do {
            try await WolframRunner.despiteStalls { tries += 1; throw WolframRunner.Stalled() }
            XCTFail("It locked up")
        } catch { XCTAssertTrue(error.localizedDescription.contains("stopped responding"), error.localizedDescription) }
        XCTAssertEqual(tries, 2)
    }

    func testAPreparedKernelIsWaitedForAndStopsWhenNothingComes() async throws {
        let kernel = try wolframKernel()
        let pool = WarmWolframPool(idleTimeout: 1.5)
        let code = try Plotter.rendering(Engine.samplePlot)
        let preparing = Task { await pool.prepare("plot", code: code, on: kernel) }
        try await Task.sleep(for: .milliseconds(200))
        let before = await pool.isWorking
        XCTAssertFalse(before)
        let answer = try await pool.run(code: code, on: kernel, timeLimit: 30)
        XCTAssertTrue(answer.text.contains("\"png\""), String(answer.text.prefix(200)))
        await preparing.value
        await pool.prepare("plot", code: code, on: kernel)
        let running = await pool.isRunning
        XCTAssertTrue(running)
        try await Task.sleep(for: .seconds(2.5))
        let after = await pool.isRunning
        XCTAssertFalse(after, "Nothing came, so the kernel should have stopped")
    }

    func testTheSampleCheckRunsAndAnIntegralIsWorkedOutOnlyUnderItsConditions() async throws {
        try XCTSkipIf(WolframRunner.kernels.isEmpty, "No Wolfram kernel")
        let sample = try await Checker.run(steps: Engine.sampleSteps, context: Engine.sampleContext, missing: [], with: WolframRunner())
        XCTAssertEqual(sample.results.map(\.verdict), [.verified, .wrong, .verified])
        // Without its condition this one takes Wolfram several seconds. Building the statement used to work it out that way.
        let step = PlannedStep(id: 1, left: "Integrate[Exp[-a t^2], {t, -Infinity, Infinity}]", right: "Sqrt[Pi/a]")
        let context = [ContextItem(id: "a", kind: .domain, latex: "a>0", wolfram: "a > 0", grounding: .paper(page: 1))]
        let checked = try await Checker.run(steps: [step], context: context, missing: [], with: WolframRunner())
        XCTAssertEqual(checked.results.first?.verdict, .verified)
        XCTAssertLessThan(try XCTUnwrap(checked.answer).seconds, 4)
    }
}

final class ScreenTextTests: XCTestCase {
    /// Without a paper, the model is asked at once, and what it quotes is still looked up in the text on screen.
    func testQuotesAreFoundOnScreenWithoutAPaper() async throws {
        let image = NSImage(size: NSSize(width: 900, height: 120), flipped: false) { rect in
            NSColor.white.setFill(); rect.fill()
            ("the damping rate gamma is always positive" as NSString).draw(at: NSPoint(x: 20, y: 40), withAttributes: [.font: NSFont.systemFont(ofSize: 36), .foregroundColor: NSColor.black])
            return true
        }
        let picture = try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        var engine = Engine(provider: .codex)
        engine.client.standIn = { _ in (.object(["steps": .array([])]), "none") }
        let reading = try await engine.read(Selection(image: picture), system: "", schema: .null, task: "", progress: { _ in })
        XCTAssertEqual(Planner.grounding(of: "damping rate gamma is always positive", hint: nil, paper: nil, screen: reading.screen), .screen, reading.screen)
        XCTAssertEqual(reading.limits, [])
    }

    /// The answer is there, so a reading of the screen that never ends does not hold it back.
    func testACheckGoesOnWhereTheScreenIsNeverRead() async throws {
        let picture = try XCTUnwrap(CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage())
        var engine = Engine(provider: .codex)
        engine.client.standIn = { _ in (.object(["steps": .array([])]), "none") }
        engine.textPatience = 0.3
        let start = Date()
        for selection in [Selection(image: picture), Selection(image: picture, window: picture)] {
            engine.readsText = { _, _ in await withCheckedContinuation { done in DispatchQueue.global().asyncAfter(deadline: .now() + 20) { done.resume(returning: "late") } } }
            let reading = try await engine.read(selection, system: "", schema: .null, task: "", progress: { _ in })
            XCTAssertEqual(reading.screen, "")
            XCTAssertEqual(reading.limits, ["macOS did not read the text on screen in time, so quotes may be missing from it."])
        }
        // With a paper, reading the screen only finds the page.
        let paper = Paper(title: "notes.tex", pages: ["Let a = b."], key: "notes")
        let reading = try await engine.read(Selection(image: picture, window: picture, paper: paper), system: "", schema: .null, task: "", progress: { _ in })
        XCTAssertNil(reading.page)
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
    }
}
