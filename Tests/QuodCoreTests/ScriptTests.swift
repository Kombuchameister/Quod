import XCTest
@testable import QuodCore

/// The SymPy script, run as whoever opens it would run it, says what Quod said, or only lists the step.
final class ScriptTests: XCTestCase {
    private func python() async throws -> String {
        guard let found = await SymPyRunner.resolvePython(requirePlot: false) else { throw XCTSkip("SymPy environment not installed") }
        return found.path
    }

    /// The last word on each line that the script prints.
    private func prints(_ script: String) async throws -> [String] {
        let file = FileManager.default.temporaryDirectory.appending(path: "quod-script-\(UUID().uuidString).py")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data(script.utf8).write(to: file)
        let done = try await Subprocess.run(try await python(), ["-I", "-B", file.path], environment: Subprocess.environment(), directory: FileManager.default.temporaryDirectory, timeout: 60)
        XCTAssertEqual(done.status, 0, "\(String(decoding: done.err, as: UTF8.self))\n\(script)")
        return String(decoding: done.out, as: UTF8.self).split(separator: "\n").map { String($0.split(separator: " ").last ?? "") }
    }

    private func item(_ code: String, _ kind: ContextItem.Kind = .domain, _ grounding: Grounding = .paper(page: 1)) -> ContextItem {
        ContextItem(id: code, kind: kind, latex: code, wolfram: code, grounding: grounding)
    }

    private func check(_ context: [ContextItem], _ steps: [(left: String, right: String, equations: [String])],
                       _ expected: [(Verdict, String?)], line: UInt = #line) async throws -> String {
        _ = try await python()
        let planned = steps.enumerated().map { index, step in
            var planned = PlannedStep(id: index + 1, left: step.left, right: step.right, uses: step.equations)
            planned.equations = step.equations
            if step.right.isEmpty { (planned.left, planned.claim) = ("", step.left) }
            return planned
        }
        let run = try await Checker.run(steps: planned, context: context, missing: [], with: SymPyRunner())
        XCTAssertEqual(run.results.map(\.verdict), expected.map(\.0), "\(run.results.map(\.finding))", line: line)
        let printed = try await prints(run.standaloneScript)
        XCTAssertEqual(printed, expected.compactMap(\.1), run.standaloneScript, line: line)
        for result in run.results {
            XCTAssertTrue(run.standaloneScript.contains("Quod's result: \(result.verdict.title)."), run.standaloneScript, line: line)
            // What the panel shows as the answer to the statement is what the statement gives.
            if !result.statement.isEmpty, ["True", "False"].contains(result.decided) {
                let words = result.statement.components(separatedBy: "\n").last ?? ""
                let names = "from sympy import *\n" + result.statement.replacingOccurrences(of: words, with: "print(\(words))")
                let answer = try await prints(names)
                XCTAssertEqual(answer, [result.decided], result.statement, line: line)
            }
        }
        return run.standaloneScript
    }

    func testAnAssumedValueIsUsed() async throws {
        let script = try await check([item("x == 2")], [("x^2", "4", []), ("x^2", "5", []), ("1/x", "1/2", [])], [(.verified, "True"), (.wrong, "False"), (.byDefinition, "True")])
        XCTAssertTrue(script.contains("x = S(2)"), script)
    }

    func testEverySolutionCounts() async throws {
        _ = try await check([item("x^2 == 1", .relation)], [("x", "-1", ["x^2 == 1"]), ("x^2", "1", ["x^2 == 1"]), ("x", "2", ["x^2 == 1"])],
                            [(.unchecked, nil), (.verified, "True"), (.wrong, "False")])
        // The other solution is ruled out by an assumption that the code has, or by one that it does not have.
        _ = try await check([item("a^2 == 4", .relation), item("a > 0")], [("a", "2", ["a^2 == 4"])], [(.verified, "True")])
        let quadratic = "a^2 - b a - 2 b^2 == 0"
        _ = try await check([item(quadratic, .relation), item("a > b"), item("b > 0")], [("a", "2 b", [quadratic])], [(.verified, nil)])
    }

    func testAConditionIsNotPassedOver() async throws {
        _ = try await check([], [("Sqrt[x^2]", "x", []), ("(x + 1)^2", "x^2 + 2 x + 1", []), ("(x + 1)^2", "x^2 + 1", [])],
                            [(.conditional, nil), (.verified, "True"), (.wrong, "False")])
        // What rests on something that is not in the paper says so above the code.
        let resting = try await check([item("x > 0", .domain, .notFound)], [("Sqrt[x^2]", "x", [])], [(.conditional, "True")])
        XCTAssertTrue(resting.contains("which Quod did not find in the paper"), resting)
        // What holds without it is shown without it.
        let apart = try await check([item("x > 0", .domain, .notFound)], [("(x + 1)^2", "x^2 + 2 x + 1", [])], [(.verified, "True")])
        XCTAssertFalse(apart.contains("positive=True"), apart)
    }

    func testWhatWasSeenAtNumbersIsShownAtNumbers() async throws {
        let script = try await check([item("x > y"), item("y > 0")], [("x^2 > y^2", "", []), ("x > 2 y", "", [])], [(.numeric, "True"), (.wrong, "False")])
        XCTAssertTrue(script.contains("point = {"), script)
    }

    /// SymPy runs text that it is given as Python code, and what a paper says can get into the text that a model writes.
    func testTextInAFormulaIsNeverRun() async throws {
        _ = try await python()
        let mark = "quod-text-was-run"
        for text in ["__import__('builtins').print('\(mark)')", "print(1)", "x.is_real"] {
            for left in ["Sin[\"\(text)\"]", "f[\"\(text)\"]", "x + \"\(text)\""] {
                let run = try await Checker.run(steps: [PlannedStep(id: 1, left: left, right: "1")], context: [], missing: [], with: SymPyRunner())
                XCTAssertEqual(run.results.map(\.verdict), [.unchecked], left)
                XCTAssertTrue(run.standaloneScript.split(whereSeparator: \.isNewline).allSatisfy { $0.hasPrefix("#") }, run.standaloneScript)
            }
        }
        // A line break in what is listed starts no line of code.
        var step = PlannedStep(id: 1, left: "a\nprint(1)", right: "b")
        step.note = ""
        let listed = Checker.pythonBlock(StepResult(step: step, verdict: .unchecked, finding: "One.\r\nprint(2)\u{2028}print(3)"), .object([:]), number: nil)
        XCTAssertTrue(listed.split(whereSeparator: \.isNewline).allSatisfy { $0.hasPrefix("#") }, listed)
    }
}
