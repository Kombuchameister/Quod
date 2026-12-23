import CoreGraphics
import Foundation

/// What was selected, and where.
public struct Selection: @unchecked Sendable {
    public var image: CGImage
    /// The whole window it was made in, read only on this Mac to find the page.
    public var window: CGImage?
    public var paper: Paper?
    /// Why the paper isn't there, for the result to say.
    public var paperNote: String?

    public init(image: CGImage, window: CGImage? = nil, paper: Paper? = nil, paperNote: String? = nil) {
        (self.image, self.window, self.paper, self.paperNote) = (image, window, paper, paperNote)
    }
}

public struct Report: Sendable, Codable {
    public var plan: Plan
    public var results: [StepResult]
    public var script: String
    /// The paper's name and the page the selection is on; nil when only the selection was seen.
    public var paperTitle: String?
    /// How long the model was told to think.
    public var effort = ""
    public var page: Int?
    /// Anything about the sources that limits the check.
    public var limits: [String]
    public var kernel: String
    public var seconds: Double
    /// The definitions and assumptions as Wolfram set them, by their code.
    public var shown: [String: String] = [:]

    /// The worst verdict of any step. One that only names something doesn't count beside others.
    public var overall: Verdict {
        if results.isEmpty { return .definition }
        var found = Set(results.map(\.verdict))
        if found.count > 1 { found.remove(.byDefinition) }
        return Verdict.allCases.first(where: found.contains) ?? .unchecked
    }
}

public enum Stage: Sendable {
    case reading, planning(String), lookingAtPages([Int]), checking, plotting
    public var title: String {
        switch self {
        case .reading: "Finding the page…"
        case .planning(let model): "Reading the maths and its context with \(model)…"
        case .lookingAtPages(let pages): "Looking at page \(pages.map(String.init).joined(separator: ", "))…"
        case .checking: "Checking with Wolfram…"
        case .plotting: "Plotting with Wolfram…"
        }
    }
}

public struct Engine: Sendable {
    let client: ModelClient
    let runner = WolframRunner()
    public init(provider: ModelProvider = .current, model: String? = nil, effort: String? = nil) { client = ModelClient(provider, model: model, effort: effort) }

    /// What the model answered about a selection, with what is needed to judge the answer and to ask once more.
    struct Reading {
        var question: Question
        var answer: JSONValue
        var model: String
        var page: Int?
        var limits: [String]
        /// The text read off the screen, where there is no paper.
        var screen: String
    }

    /// Finds the page, puts the question together and asks, sending more pages if the model wants them.
    func read(_ selection: Selection, system: String, schema: JSONValue, task: String,
              progress: @escaping @Sendable (Stage) -> Void) async throws -> Reading {
        progress(.reading)
        let paper = selection.paper
        // With a paper, reading the screen only tells which page it is, and the model reads the maths. Without one, the text on screen
        // is what quotes are looked up in; it is read while the model works.
        async let chosen = Pictures.text(in: selection.image, carefully: paper == nil)
        async let around = selection.window.asyncMap { await Pictures.text(in: $0, carefully: paper == nil) }
        var page: Int?
        if let paper { page = paper.page(showing: await chosen, window: await around ?? "") }
        guard let shot = Pictures.png(selection.image) else { throw QuodError("The selection couldn't be read as a picture.") }

        var limits: [String] = []
        if let note = selection.paperNote { limits.append(note) }
        var question = Question(system: system, document: "", pictures: [], ask: "", schema: schema)
        var shown: [Int] = []
        if let paper {
            let (text, sent) = paper.excerpt(around: page)
            question.document = "The paper, \(paper.title), \(paper.pages.count) pages:\n\n\(text)"
            if sent.count < paper.pages.count {
                question.document += "\n\nThe paper is long: only pages \(Self.ranges(sent)) are given here."
                limits.append("The paper is long, so only pages \(Self.ranges(sent)) were read.")
            }
            if page == nil { limits.append("The page of the selection wasn't found in the paper.") }
            if paper.hasPictures {
                // All of a short paper; of a longer one its opening, where notation is set, and the pages around the selection.
                let near = [1, 2] + (page.map { [$0 - 1, $0, $0 + 1] } ?? [])
                shown = paper.pages.count <= 8 ? Array(1...paper.pages.count) : Set(near).filter { $0 >= 1 && $0 <= paper.pages.count }.sorted()
            }
            if !paper.hasPictures { limits.append("Only the paper's text could be read, so equations on other pages may be misread.") }
        } else {
            question.document = "No paper is available. The window the selection was made in is all there is; take quotes from it."
        }

        func ask() async throws -> (JSONValue, String) {
            question.pictures = shown.compactMap { number in paper?.picture(ofPage: number).map { ("Page \(number):", $0) } }
            if paper == nil, let window = selection.window.flatMap({ Pictures.jpeg($0) }) { question.pictures.append(("The window:", window)) }
            question.pictures.append(("The selection\(page.map { ", from page \($0)" } ?? ""):", shot))
            question.ask = task
            return try await client.ask(question)
        }
        progress(.planning(ModelProvider.label(client.model, client.effort)))
        var (answer, model) = try await ask()
        let wanted = Array(Set(answer["need_pages"]?.arrayValue?.compactMap(\.intValue) ?? []).subtracting(shown).filter { $0 >= 1 && $0 <= (paper?.pages.count ?? 0) }.sorted().prefix(6))
        if !wanted.isEmpty, paper?.hasPictures == true {
            progress(.lookingAtPages(wanted))
            shown = (shown + wanted).sorted()
            (answer, model) = try await ask()
        }
        let screen = paper == nil ? await chosen + "\n" + (await around ?? "") : ""
        return Reading(question: question, answer: answer, model: model, page: page, limits: limits, screen: screen)
    }

    public func check(_ selection: Selection, progress: @escaping @Sendable (Stage) -> Void = { _ in }) async throws -> Report {
        let start = Date()
        let paper = selection.paper
        let reading = try await read(selection, system: Planner.system, schema: Planner.schema, task: "Prepare the selection for checking.", progress: progress)
        var (question, answer, model) = (reading.question, reading.answer, reading.model)
        let (page, limits, screen) = (reading.page, reading.limits, reading.screen)
        var plan = Planner.plan(from: answer, model: model, paper: paper, page: page, screen: screen)
        if plan.steps.isEmpty {
            guard !plan.defines.isEmpty else { throw QuodError(answer["problem"]?.text ?? "No claim was found to check in the selection.") }
            return Report(plan: plan, results: [], script: "", paperTitle: paper?.title, effort: client.effort, page: page, limits: limits, kernel: "", seconds: Date().timeIntervalSince(start))
        }

        progress(.checking)
        var checked: (results: [StepResult], answer: WolframRunner.Answer?, shown: [String: String])
        do {
            checked = try await Checker.run(steps: plan.steps, context: plan.context, missing: plan.missing, with: runner)
        } catch let refusal as WolframRefusal {
            // The Wolfram Language itself was at fault: the model gets one chance to write it properly.
            question.ask = """
            Prepare the selection for checking. An earlier answer was refused by Wolfram: \(refusal.message)
            That answer was: \(String(decoding: try answer.data(), as: UTF8.self))
            Give it again with the Wolfram Language corrected. Change only its syntax; keep what the selection says as printed.
            """
            (answer, model) = try await client.ask(question)
            plan = Planner.plan(from: answer, model: model, paper: paper, page: page, screen: screen)
            checked = try await Checker.run(steps: plan.steps, context: plan.context, missing: plan.missing, with: runner)
        }
        var report = Report(plan: plan, results: checked.0, script: (try? Checker.script(steps: plan.steps, context: plan.context)) ?? "", paperTitle: paper?.title,
                      effort: client.effort, page: page, limits: limits, kernel: Self.kernelName(checked.1), seconds: Date().timeIntervalSince(start))
        report.shown = checked.2
        return report
    }

    /// Runs the check again after the user changed the context or a step. Nothing is sent to a model.
    public func recheck(_ report: Report) async throws -> Report {
        let start = Date()
        var report = report
        let (results, answer, shown) = try await Checker.run(steps: report.plan.steps, context: report.plan.context, missing: report.plan.missing, with: runner)
        report.results = results
        report.shown.merge(shown) { _, new in new }
        report.script = try Checker.script(steps: report.plan.steps, context: report.plan.context)
        report.kernel = Self.kernelName(answer)
        report.seconds = Date().timeIntervalSince(start)
        return report
    }

    static func kernelName(_ answer: WolframRunner.Answer?) -> String {
        guard let answer else { return "" }
        let used = "\(WolframRunner.name(answer.kernel)) \(answer.version.split(separator: " ").first ?? "")"
        guard let chosen = UserDefaults.standard.string(forKey: WolframRunner.kernelKey), !chosen.isEmpty, chosen != answer.kernel else { return used }
        return "\(used), since \(WolframRunner.name(chosen)) didn't start"
    }

    static func ranges(_ pages: [Int]) -> String {
        var result: [ClosedRange<Int>] = []
        for page in pages {
            if let last = result.last, last.upperBound == page - 1 { result[result.count - 1] = last.lowerBound...page } else { result.append(page...page) }
        }
        return result.map { $0.count == 1 ? "\($0.lowerBound)" : "\($0.lowerBound)–\($0.upperBound)" }.joined(separator: ", ")
    }
}

private extension Optional {
    func asyncMap<T>(_ transform: (Wrapped) async -> T) async -> T? {
        guard let self else { return nil }
        return await transform(self)
    }
}
