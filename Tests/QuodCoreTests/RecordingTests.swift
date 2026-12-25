import XCTest
@testable import QuodCore

/// Checks of real papers are recorded once and repeated without a model, by Scripts/papers.py.
final class RecordingTests: XCTestCase {
    private final class Box: @unchecked Sendable { var recording = Recording() }
    private let question = Question(system: "s", document: "", pictures: [], ask: "a", schema: .null)

    func testWhatIsRecordedIsGivenBackInOrder() async throws {
        let kept = Box()
        var engine = Engine(provider: .gemini, backend: .wolfram)
        engine.client.standIn = { question in (.string("to \(question.ask)"), "some-model") }
        let recorder = engine.recording { kept.recording = $0 }
        for ask in ["one", "two"] {
            var next = question
            next.ask = ask
            _ = try await recorder.client.ask(next)
        }
        let recording = try JSONDecoder().decode(Recording.self, from: JSONEncoder().encode(kept.recording))
        XCTAssertEqual(recording.answers, [.string("to one"), .string("to two")])
        XCTAssertEqual(recording.model, "some-model")
        XCTAssertEqual(recording.prompt, Recording.fingerprint(question))

        // Port 9 answers nothing: a replay that asked a model would fail with another reason.
        var silent = Engine(provider: .gemini, backend: .wolfram)
        silent.client = ModelClient(.gemini, base: URL(string: "http://127.0.0.1:9"), key: "none")
        let player = silent.replaying(recording).client
        for expected in recording.answers {
            let given = try await player.ask(question).answer
            XCTAssertEqual(given, expected)
        }
        do { _ = try await player.ask(question); XCTFail("It answered a third time") } catch { XCTAssertTrue(error.localizedDescription.contains("asked again"), error.localizedDescription) }
    }

    func testOtherInstructionsMakeAnotherPrint() {
        var other = question
        other.system = "t"
        XCTAssertNotEqual(Recording.fingerprint(question), Recording.fingerprint(other))
        XCTAssertEqual(Recording.currentPrompt, Recording.currentPrompt)
    }

    func testTheNumberOfAnswersUsedIsTold() async throws {
        let used = Box()
        let player = Engine(provider: .gemini).replaying(Recording(answers: [.string("one"), .string("two")])) { used.recording.model = "\($0)" }.client
        _ = try await player.ask(question)
        XCTAssertEqual(used.recording.model, "1")
        _ = try await player.ask(question)
        XCTAssertEqual(used.recording.model, "2")
    }

    /// Every step that papers.py sets out to try is counted once, whatever becomes of it.
    func testNoTrialOfTheBenchmarkGoesMissing() async throws {
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/python3") else { throw XCTSkip("There is no system Python") }
        let scripts = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../../Scripts").standardizedFileURL.path
        let code = """
        import sys
        sys.dont_write_bytecode = True
        sys.path.insert(0, sys.argv[1])
        import papers as p
        def step(left, right, claim=""): return dict(left_wl=left, right_wl=right, claim_wl=claim, equations=[])
        def result(answers, **verdicts): return dict(answers=answers, report=dict(results=[dict(step=dict(id=int(k[1:])), verdict=v) for k, v in verdicts.items()]))
        five = [step("a", "b"), step("c", "Sin[Pi]"), step("d", "e"), step("", "", "x > 0"), step("", "", "x > 0 && y > 0")]
        recorded = {"early": dict(answers=[dict(steps=five), dict(steps=[step("z", "z")])]), "failed": dict(answers=[dict(steps=five[:2])]), "gone": dict(answers=[dict(steps=five[:1])])}
        # The first answer did, and the third step came back without a verdict. One check failed and one is not there at all.
        results = {"early": result(1, _1="wrong", _2="numeric", _4="unchecked", _5="verified"), "failed": dict(answers=1, report=None, error="stopped")}
        made = p.falsified(recorded["early"])
        assert [s["right_wl"] or s["claim_wl"] for s in made["answers"][0]["steps"]] == ["(3/2) (b)", "(3/2) (Sin[Pi])", "(3/2) (e)", "x <= 0", "x > 0 && y > 0"], made
        assert made["answers"][1]["steps"][0]["right_wl"] == "(3/2) (z)" and recorded["early"]["answers"][1]["steps"][0]["right_wl"] == "z"
        # Only a side that changed and was not called false is compared with what it was.
        compared, asked = p.side_by_side(recorded["early"], results["early"])
        assert asked == [2] and [(s["left_wl"], s["right_wl"]) for s in compared["answers"][0]["steps"]] == [("Sin[Pi]", "(3/2) (Sin[Pi])")], compared
        false = p.counted(p.tally(list(recorded), recorded, results, {"early": {2}}))
        assert false == {"wrong": 1, "unchanged": 1, "no verdict": 1, "unchecked": 1, "no false version": 1, "not run": 3}, false
        true = p.counted(p.tally(list(recorded), recorded, results, None))
        assert true == {"wrong": 1, "numeric": 1, "no verdict": 1, "unchecked": 1, "verified": 1, "not run": 3}, true
        # A verdict on a step that nobody asked for stops everything.
        try: p.tally(["gone"], recorded, {"gone": result(1, _1="wrong", _2="wrong")}); sys.exit("It was passed over")
        except SystemExit as said: assert "[2]" in str(said), said
        """
        let done = try await Subprocess.run("/usr/bin/python3", ["-c", code, scripts], environment: Subprocess.environment(), directory: FileManager.default.temporaryDirectory, timeout: 60)
        XCTAssertEqual(done.status, 0, String(decoding: done.err, as: UTF8.self))
    }
}
