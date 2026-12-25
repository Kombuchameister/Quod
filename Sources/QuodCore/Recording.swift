import CryptoKit
import Foundation

/// What a model answered in one check, kept so that the check can be repeated without asking it again.
public struct Recording: Codable, Sendable {
    public var model = ""
    /// Stands for the instructions the model had. Answers given to others say nothing about the present ones.
    public var prompt = ""
    public var answers: [JSONValue] = []

    /// The instructions a check has now.
    public static var currentPrompt: String { fingerprint(Question(system: Planner.system, document: "", pictures: [], ask: "", schema: Planner.schema)) }

    static func fingerprint(_ question: Question) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let schema = (try? encoder.encode(question.schema)) ?? Data()
        return SHA256.hash(data: Data(question.system.utf8) + schema).prefix(6).map { String(format: "%02x", $0) }.joined()
    }
}

extension Engine {
    /// An engine that hands over all the model has answered so far, each time it answers.
    public func recording(_ keep: @escaping @Sendable (Recording) -> Void) -> Engine {
        let (model, tape) = (client, Tape())
        var engine = self
        engine.client.standIn = { question in
            let (answer, name) = try await model.ask(question)
            keep(await tape.add(answer, from: name, prompt: Recording.fingerprint(question)))
            return (answer, name)
        }
        return engine
    }

    /// An engine that gives the recorded answers in their order and never asks a model. `onAnswer` hears how many were given so far.
    public func replaying(_ recording: Recording, onAnswer: @escaping @Sendable (Int) -> Void = { _ in }) -> Engine {
        let tape = Tape(recording)
        var engine = self
        engine.client.standIn = { question in
            guard let (number, answer) = await tape.next() else {
                throw QuodError("The recording has no answer left, so the model would be asked again: \(question.ask.prefix(400))")
            }
            onAnswer(number)
            return (answer, recording.model)
        }
        return engine
    }

    private actor Tape {
        private var recording: Recording
        private var position = 0
        init(_ recording: Recording = Recording()) { self.recording = recording }
        func add(_ answer: JSONValue, from model: String, prompt: String) -> Recording {
            (recording.model, recording.prompt) = (model, prompt)
            recording.answers.append(answer)
            return recording
        }
        func next() -> (number: Int, answer: JSONValue)? {
            guard position < recording.answers.count else { return nil }
            position += 1
            return (position, recording.answers[position - 1])
        }
    }
}
