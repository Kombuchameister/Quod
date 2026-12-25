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
        plain, made = p.falsified(recorded["early"])
        assert [s["right_wl"] or s["claim_wl"] for s in made["answers"][0]["steps"]] == ["(3/2) (b)", "(3/2) (Sin[Pi])", "(3/2) (e)", "x <= 0", "x > 0 && y > 0"], made
        assert made["answers"][1]["steps"][0]["right_wl"] == "(3/2) (z)" and recorded["early"]["answers"][1]["steps"][0]["right_wl"] == "z"
        # Only a side that changed and was not called false is compared with what it was.
        compared, asked = p.side_by_side(plain, made, results["early"])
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

    /// The errors that papers.py puts into a step, on steps where the place of the error is easy to get wrong.
    func testEachKindOfErrorIsPutInTheRightPlace() async throws {
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/python3") else { throw XCTSkip("There is no system Python") }
        let scripts = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../../Scripts").standardizedFileURL.path
        let code = #"""
        import sys
        sys.dont_write_bytecode = True
        sys.path.insert(0, sys.argv[1])
        import papers as p
        def made(change, right, left="z"): return change(dict(left_wl=left, right_wl=right, claim_wl=""))
        def right(change, code):
            step = made(change, code)
            return step and step["right_wl"]
        signs = {"a - b + c": "a - b - c", "f[x - 1] g[y]": "f[x + 1] g[y]", "(a - b) + Subscript[c, k + 1]": "(a - b) - Subscript[c, k + 1]", "Exp[-x]": "Exp[x]", "a b": "-(a b)", "0": None,
                 "Subscript[c, -k]": "-(Subscript[c, -k])", "Sum[a[k], {k, 0, n - 1}]": "-(Sum[a[k], {k, 0, n - 1}])", "x /. x -> 2": "-(x /. x -> 2)", 'Subscript[r, "a-b"] c': '-(Subscript[r, "a-b"] c)',
                 "\\[Theta][x] - y": "\\[Theta][x] + y", "b - Sqrt[c]": "-(b - Sqrt[c])"}
        for code, wanted in signs.items(): assert right(p.wrong_sign, code) == wanted, (code, right(p.wrong_sign, code))
        limits = {"Sum[f[{1, 2}], {k, 0, n}]": "Sum[f[{1, 2}], {k, 1, n}]", "Product[k, {k, i + 1, 3}]": "Product[k, {k, (i + 1) + 1, 3}]", "Integrate[g[x], {x, 0, Pi}, {y, 0, 1}]": "Integrate[g[x], {x, 0, ((0) + (Pi))/2}, {y, 0, 1}]",
                  "Integrate[g[x], {x, 0, Infinity}]": "Integrate[g[x], {x, 1, Infinity}]", "Integrate[g[x], x]": None, "{a, b, c}": None}
        for code, wanted in limits.items(): assert right(p.wrong_limit, code) == wanted, (code, right(p.wrong_limit, code))
        assert made(p.wrong_limit, "2", "Sum[k, {k, 1, n}]")["left_wl"] == "Sum[k, {k, 2, n}]"
        assert right(p.wrong_root, "(b - Sqrt[c + Sqrt[d]])/2") == "(b - (-Sqrt[c + Sqrt[d]]))/2" and right(p.wrong_root, "b") is None
        # The other kinds keep only the steps that have such an error, and the true ones beside them.
        steps = [dict(left_wl="z", right_wl=r, claim_wl="") for r in ("b", "Sqrt[b]")]
        plain, false = p.falsified(dict(answers=[dict(steps=steps)]), "root")
        assert [len(a["answers"][0]["steps"]) for a in (plain, false)] == [1, 1] and plain["answers"][0]["steps"][0] == steps[1]
        book = [p.textbook("", side) for side in ("right", "false")]
        assert len(book[0]) == 36 and list(book[0]) == list(book[1])
        for name in book[0]:
            a, b = (part[name]["answers"][0]["steps"][0] for part in book)
            assert a["left_wl"] == b["left_wl"] and a["right_wl"] != b["right_wl"], name
        """#
        let done = try await Subprocess.run("/usr/bin/python3", ["-c", code, scripts], environment: Subprocess.environment(), directory: FileManager.default.temporaryDirectory, timeout: 60)
        XCTAssertEqual(done.status, 0, String(decoding: done.err, as: UTF8.self))
    }
}
