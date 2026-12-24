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
}
