import CoreGraphics
import Foundation

/// What was selected, and where.
public struct Selection: @unchecked Sendable {
    public var image: CGImage?
    /// Text or LaTeX pasted directly from the clipboard when no screen image was captured.
    public var clipboardText: String? = nil
    /// The whole window it was made in. The page is found with it on this Mac; it is sent only where there is no paper.
    public var window: CGImage?
    public var paper: Paper?
    /// Why the paper isn't there, for the result to say.
    public var paperNote: String?
    /// Explicit status of silent background context retrieval.
    public var contextStatus: ContextStatus?

    public init(image: CGImage, window: CGImage? = nil, paper: Paper? = nil, paperNote: String? = nil, contextStatus: ContextStatus? = nil) {
        self.image = image
        self.clipboardText = nil
        self.window = window
        self.paper = paper
        self.paperNote = paperNote
        self.contextStatus = contextStatus
    }

    public init(clipboardText: String, paper: Paper? = nil, paperNote: String? = nil, contextStatus: ContextStatus? = nil) {
        self.image = nil
        self.clipboardText = clipboardText
        self.window = nil
        self.paper = paper
        self.paperNote = paperNote
        self.contextStatus = contextStatus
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
    /// Stable paper identifier used for glossary persistence (optional for backwards compatibility with saved history).
    public var paperKey: String? = nil
    /// How the paper context was obtained (optional for backwards compatibility with saved history).
    public var contextStatus: ContextStatus? = nil
    /// Which math backend executed this check (optional for backwards compatibility with saved history).
    public var backend: ActiveMathBackend? = nil

    /// The worst verdict of any step. One that only names something doesn't count beside others.
    public var overall: Verdict {
        if results.isEmpty { return .definition }
        var found = Set(results.map(\.verdict))
        if found.count > 1 { found.remove(.byDefinition) }
        return Verdict.allCases.first(where: found.contains) ?? .unchecked
    }
}

public enum Stage: Sendable {
    case reading, planning(String), refining(String), lookingAtPages([Int]), checking, plotting
    case checkingBackend(ActiveMathBackend), plottingBackend(ActiveMathBackend)
    public var title: String {
        switch self {
        case .reading: "Finding the page…"
        case .planning(let model): "Reading the maths and its context with \(model)…"
        case .refining(let model): "Updating with \(model)…"
        case .lookingAtPages(let pages): "Looking at page \(pages.map(String.init).joined(separator: ", "))…"
        case .checking: "Checking with Wolfram…"
        case .plotting: "Plotting with Wolfram…"
        case .checkingBackend(let backend): "Checking with \(backend.displayName)…"
        case .plottingBackend(let backend): "Plotting with \(backend.displayName)…"
        }
    }
}

public struct Engine: Sendable {
    var client: ModelClient
    /// Throws when nothing here could do the maths; asked before a model is, so that no call is paid for in vain.
    var requireMathEngine: @Sendable (_ preference: MathBackendPreference, _ forPlot: Bool) async throws -> Void = { try await MathBackendPreference.requireEngine($0, forPlot: $1) }
    /// Reads the words in a picture, carefully or quickly, and how many seconds it may take before a check goes on without them.
    var readsText: @Sendable (CGImage, Bool) async -> String = { await Pictures.text(in: $0, carefully: $1) }
    var textPatience = 60.0
    let runner = WolframRunner()
    let sympyRunner = SymPyRunner()
    let backendPreference: MathBackendPreference
    let glossary: GlossaryStore?
    public init(provider: ModelProvider = .current, model: String? = nil, effort: String? = nil,
                backend: MathBackendPreference = .current, glossary: GlossaryStore? = nil) {
        client = ModelClient(provider, model: model, effort: effort)
        self.backendPreference = backend
        self.glossary = glossary
    }

    func resolveBackend(requirePlot: Bool = false) async -> ActiveMathBackend {
        switch backendPreference {
        case .wolfram:
            return .wolfram
        case .sympy:
            return .sympy
        case .automatic:
            if !WolframRunner.kernels.isEmpty {
                return .wolfram
            }
            if await SymPyRunner.resolvePython(requirePlot: requirePlot) != nil {
                return .sympy
            }
            return .wolfram
        }
    }

    private func runCheckWithBackend(steps: [PlannedStep], context: [ContextItem], missing: [MissingContext],
                                     progress: @escaping @Sendable (Stage) -> Void) async throws
        -> (results: [StepResult], kernel: String, shown: [String: String], script: String, active: ActiveMathBackend) {
        let active = await resolveBackend(requirePlot: false)
        switch active {
        case .wolfram:
            progress(.checking)
            do {
                let checked = try await Checker.run(steps: steps, context: context, missing: missing, with: runner)
                return (checked.results, Self.kernelName(checked.answer), checked.shown, checked.script, .wolfram)
            } catch let refusal as WolframRefusal {
                throw refusal
            } catch {
                if backendPreference == .automatic, await SymPyRunner.resolvePython(requirePlot: false) != nil {
                    progress(.checkingBackend(.sympy))
                    let checked = try await Checker.run(steps: steps, context: context, missing: missing, with: sympyRunner)
                    return (checked.results, Self.sympyKernelName(checked.answer, fallback: true), checked.shown, checked.standaloneScript, .sympy)
                }
                if backendPreference == .automatic && WolframRunner.kernels.isEmpty { throw QuodError(MathBackendPreference.noEngine) }
                throw error
            }
        case .sympy:
            progress(.checkingBackend(.sympy))
            let checked = try await Checker.run(steps: steps, context: context, missing: missing, with: sympyRunner)
            return (checked.results, Self.sympyKernelName(checked.answer), checked.shown, checked.standaloneScript, .sympy)
        }
    }

    typealias Checked = (results: [StepResult], kernel: String, shown: [String: String], script: String, active: ActiveMathBackend)

    /// Checks a plan. Where code can't be read, the model gets one chance to write it properly. "again" asks it and gives the plan to
    /// use then. If only some steps couldn't be read, the rest are done, and a second try counts only where it leaves them as they are.
    func checked(_ plan: Plan, again: (WolframRefusal) async throws -> Plan,
                 run: (Plan) async throws -> Checked) async throws -> (plan: Plan, checked: Checked) {
        var first: Checked?
        var refusal: WolframRefusal
        func unread(_ checked: Checked) -> Int { checked.results.filter { $0.refusal != nil }.count }
        do {
            let done = try await run(plan)
            guard let message = done.results.compactMap(\.refusal).first else { return (plan, done) }
            first = done
            refusal = WolframRefusal(message: message, fromSymPy: done.active == .sympy)
        } catch let whole as WolframRefusal {
            refusal = whole
        }
        do {
            let better = try await again(refusal)
            let second = try await run(better)
            if let first, unread(second) >= unread(first) || !Self.accounts(better, second.results, for: plan, first.results) { return (plan, first) }
            return (better, second)
        } catch {
            guard let first, !(error is CancellationError), !Task.isCancelled else { throw error }
            return (plan, first)
        }
    }

    /// Whether a second try has everything that the first one showed: each step that could be read, with the same claim and the same outcome,
    /// and for each that could not be read one that may be the same step written anew. Their order does not matter.
    static func accounts(_ second: Plan, _ secondResults: [StepResult], for first: Plan, _ firstResults: [StepResult]) -> Bool {
        func plain(_ code: String) -> String { code.filter { !$0.isWhitespace } }
        func claim(_ step: PlannedStep, _ plan: Plan) -> [String] {
            [plain(step.left), plain(step.right), plain(step.claim ?? ""), step.tolerance.map { "\($0)" } ?? "", "\(step.isApproximation)"]
                + step.equations.map { id in plain(plan.context.first { $0.id == id }?.code ?? id) }.sorted()
        }
        func outcome(_ result: StepResult) -> String { [.verified, .numeric, .approximate, .byDefinition].contains(result.verdict) ? "passed" : result.verdict.rawValue }
        // What a step speaks of. Code that cannot be read still shows its names and numbers.
        func subjects(_ step: PlannedStep) -> Set<String> {
            let code = [step.left, step.right, step.claim ?? ""].joined(separator: " ; ")
            let numbers = (try! NSRegularExpression(pattern: #"(?<![A-Za-z0-9.])\d+(\.\d+)?"#)).matches(in: code, range: NSRange(code.startIndex..., in: code))
                .compactMap { Range($0.range, in: code).map { String(code[$0]) } }
            return Set(Routine.names(in: code).map(plain) + numbers)
        }
        var left = secondResults
        for result in firstResults where result.refusal == nil {
            let wanted = claim(result.step, first)
            guard let at = left.firstIndex(where: { $0.refusal == nil && claim($0.step, second) == wanted && (outcome($0) == outcome(result) || result.verdict == .unchecked) }) else { return false }
            left.remove(at: at)
        }
        for result in firstResults where result.refusal != nil {
            let named = subjects(result.step)
            guard let at = left.firstIndex(where: { named.isEmpty || !named.isDisjoint(with: subjects($0.step)) }) else { return false }
            left.remove(at: at)
        }
        return true
    }

    /// Said where a second answer has fewer steps than the first: nothing else would show that one is gone.
    static func leftOut(_ first: Plan, _ second: Plan) -> [String] {
        let gone = first.steps.count - second.steps.count
        return gone <= 0 ? [] : ["The model wrote its answer a second time with \(gone) step\(gone == 1 ? "" : "s") less, so not everything it first read was checked."]
    }

    /// What the model answered about a selection, with what is needed to judge the answer and to ask once more.
    struct Reading {
        var question: Question
        var answer: JSONValue
        var model: String
        var page: Int?
        var limits: [String]
        /// The text read off the screen, where there is no paper.
        var screen: String
        /// How the paper was found and, where it was not, what was sent in its place.
        var status: ContextStatus?
    }

    static let windowLabel = "The window:"

    /// Finds the page, puts the question together and asks, sending more pages if the model wants them.
    func read(_ selection: Selection, system: String, schema: JSONValue, task: String,
              forCheck: Bool = true, progress: @escaping @Sendable (Stage) -> Void) async throws -> Reading {
        progress(.reading)
        let paper = selection.paper
        let clipboardText = selection.clipboardText
        // With a paper, reading the screen only tells which page it is, and the model reads the maths. Without one, the text on screen
        // is what quotes are looked up in; it is read while the model works.
        var page: Int?
        var chosenText = ""
        var onScreen: Task<(words: String, isLate: Bool), Never>?
        let shot: Data?
        if let image = selection.image {
            if let paper {
                async let chosen = text(in: image, carefully: false)
                async let around = selection.window.asyncMap { await text(in: $0, carefully: false) ?? "" }
                chosenText = await chosen ?? ""
                page = paper.page(showing: chosenText, window: await around ?? "")
            } else {
                let window = selection.window
                onScreen = Task {
                    async let chosen = text(in: image, carefully: true)
                    async let around = window.asyncMap { await text(in: $0, carefully: true) }
                    let read = [await chosen, await around ?? ""]
                    return (read.compactMap { $0 }.joined(separator: "\n"), read.contains(nil))
                }
            }
            guard let png = Pictures.png(image) else { throw QuodError("The selection could not be read as a picture.") }
            shot = png
        } else if let clipboardText, !clipboardText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            chosenText = clipboardText
            if let paper {
                page = paper.page(showing: clipboardText, window: "")
            }
            shot = nil
        } else {
            throw QuodError("The selection is empty.")
        }

        var limits: [String] = []
        if let note = selection.paperNote { limits.append(note) }
        var question = Question(system: system, document: "", pictures: [], ask: "", schema: schema)
        var supplementalParts: [String] = []
        var shown: [Int] = []
        if let paper {
            let (text, sent) = paper.excerpt(around: page)
            question.document = "The paper, \(paper.title), \(paper.pages.count) pages:\n\n\(text)"
            if sent.count < paper.pages.count {
                question.document += "\n\nThe paper is long: only pages \(Self.ranges(sent)) are given here."
                limits.append("The paper is long, so only pages \(Self.ranges(sent)) were read.")
            }
            if page == nil { limits.append("The page of the selection was not found in the paper.") }
            if paper.hasPictures {
                // All of a short paper; of a longer one its opening, where notation is set, and the pages around the selection.
                let near = [1, 2] + (page.map { [$0 - 1, $0, $0 + 1] } ?? [])
                shown = paper.pages.count <= 8 ? Array(1...paper.pages.count) : Set(near).filter { $0 >= 1 && $0 <= paper.pages.count }.sorted()
            }
            if !paper.hasPictures, selection.contextStatus?.isDegradedOrMissing != true {
                limits.append("Only the paper's text could be read, so equations on other pages may be misread.")
            }
            if let block = GlossaryStore.promptBlock(of: remembered(for: paper), forCheck: forCheck, excludingSelection: chosenText) {
                supplementalParts.append(block)
            }
        } else {
            question.document = "No paper is available. The window the selection was made in is all there is; take quotes from it."
        }
        if let clipboardText, shot == nil {
            supplementalParts.append("The selection (from clipboard):\n\(clipboardText)")
        }
        question.supplemental = supplementalParts.joined(separator: "\n\n")

        func ask() async throws -> (JSONValue, String) {
            question.pictures = shown.compactMap { number in paper?.picture(ofPage: number).map { ("Page \(number):", $0) } }
            if paper == nil, let window = selection.window.flatMap({ Pictures.jpeg($0) }) { question.pictures.append((Self.windowLabel, window)) }
            if let shot {
                question.pictures.append(("The selection\(page.map { ", from page \($0)" } ?? ""):", shot))
            }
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
        let read = await onScreen?.value
        if read?.isLate == true { limits.append("macOS did not read the text on screen in time, so quotes may be missing from it.") }
        let screen = paper == nil ? read?.words ?? chosenText : ""
        return Reading(question: question, answer: answer, model: model, page: page, limits: limits, screen: screen,
                       status: selection.contextStatus?.saying(windowWasSent: question.pictures.contains { $0.label == Self.windowLabel }))
    }

    public func check(_ selection: Selection, progress: @escaping @Sendable (Stage) -> Void = { _ in }) async throws -> Report {
        let start = Date()
        try await requireMathEngine(backendPreference, false)
        prepareMathEngine(forPlot: false)
        let paper = selection.paper
        let reading = try await read(selection, system: Planner.system, schema: Planner.schema, task: "Prepare the selection for checking.", forCheck: true, progress: progress)
        var (question, answer, model) = (reading.question, reading.answer, reading.model)
        let (page, screen) = (reading.page, reading.screen)
        var limits = reading.limits
        var plan = Planner.plan(from: answer, model: model, paper: paper, page: page, screen: screen)
        let savedGlossary = remembered(for: paper)
        Self.applyUserGlossary(&plan.context, from: savedGlossary)
        if plan.steps.isEmpty {
            guard !plan.defines.isEmpty else { throw QuodError(answer["problem"]?.text ?? "No claim was found to check in the selection.") }
            return Report(plan: plan, results: [], script: "", paperTitle: paper?.title, effort: client.effort, page: page, limits: limits,
                          kernel: "", seconds: Date().timeIntervalSince(start), paperKey: paper?.key, contextStatus: reading.status)
        }

        let checked: Checked, asked = plan
        (plan, checked) = try await self.checked(plan, again: { refusal in
            question.ask = """
            Prepare the selection for checking. An earlier answer was refused: \(refusal.message)
            That answer was: \(String(decoding: try answer.data(), as: UTF8.self))
            \(refusal.correction)
            """
            (answer, model) = try await client.ask(question)
            var plan = Planner.plan(from: answer, model: model, paper: paper, page: page, screen: screen)
            Self.applyUserGlossary(&plan.context, from: savedGlossary)
            return plan
        }, run: { try await self.runCheckWithBackend(steps: $0.steps, context: $0.context, missing: $0.missing, progress: progress) })
        limits += Self.leftOut(asked, plan)
        var report = Report(plan: plan, results: checked.results, script: checked.script, paperTitle: paper?.title,
                            effort: client.effort, page: page, limits: limits, kernel: checked.kernel,
                            seconds: Date().timeIntervalSince(start), paperKey: paper?.key, contextStatus: reading.status,
                            backend: checked.active)
        report.shown = checked.shown
        return report
    }

    /// Updates an existing check report according to a natural-language or LaTeX follow-up instruction.
    public func refine(_ report: Report, instruction: String, selection: Selection? = nil,
                       progress: @escaping @Sendable (Stage) -> Void = { _ in }) async throws -> Report {
        let start = Date()
        try await requireMathEngine(backendPreference, false)
        prepareMathEngine(forPlot: false)
        let paper = selection?.paper
        let savedGlossary = remembered(for: paper, or: report.paperKey, status: report.contextStatus)
        var document = ""
        var supplementalParts: [String] = []
        if let paper {
            let (text, _) = paper.excerpt(around: report.page)
            document = "The paper, \(paper.title), \(paper.pages.count) pages:\n\n\(text)"
            if let block = GlossaryStore.promptBlock(of: savedGlossary, forCheck: true) {
                supplementalParts.append(block)
            }
        }
        let encodedPlan = Self.encodedCheckPlan(report.plan)
        let resultsSummary = report.results.map { result in
            var line = "- Step \(result.id): \(result.verdict.title). \(result.finding)"
            if !result.solved.isEmpty { line += " Solved: \(result.solved)" }
            return line
        }.joined(separator: "\n")
        supplementalParts.append("Current check plan (JSON):\n\(encodedPlan)")
        if !resultsSummary.isEmpty {
            supplementalParts.append("Current Wolfram results:\n\(resultsSummary)")
        }

        var pictures: [(label: String, data: Data)] = []
        if let paper, paper.hasPictures, let page = report.page, let pagePic = paper.picture(ofPage: page) {
            pictures.append(("Page \(page):", pagePic))
        }
        if let image = selection?.image, let shot = Pictures.png(image) {
            pictures.append(("The selection\(report.page.map { ", from page \($0)" } ?? ""):", shot))
        }
        if let clipboardText = selection?.clipboardText, !clipboardText.isEmpty {
            supplementalParts.append("The selection (from clipboard):\n\(clipboardText)")
        }

        var question = Question(
            system: Planner.system,
            document: document,
            pictures: pictures,
            supplemental: supplementalParts.joined(separator: "\n\n"),
            ask: """
            Update the existing check plan according to the user's follow-up instruction:
            "\(instruction)"

            Keep unchanged parts intact, preserve verbatim quotes from the paper, and reflect any assumption, convention, or expression changes requested by the user.
            """,
            schema: Planner.schema
        )

        progress(.refining(ModelProvider.label(client.model, client.effort)))
        async let onScreen = screenText(selection)
        var (answer, model) = try await client.ask(question)
        let screen = await onScreen
        var plan = Planner.plan(from: answer, model: model, paper: paper, page: report.page, screen: screen)
        Self.preserveUserGrounding(&plan.context, from: report.plan.context)
        Self.applyUserGlossary(&plan.context, from: savedGlossary)

        if plan.steps.isEmpty {
            guard !plan.defines.isEmpty else { throw QuodError(answer["problem"]?.text ?? "No claim was found after applying that update.") }
            return Report(plan: plan, results: [], script: "", paperTitle: report.paperTitle, effort: client.effort, page: report.page,
                          limits: report.limits, kernel: "", seconds: Date().timeIntervalSince(start),
                          paperKey: report.paperKey ?? paper?.key, contextStatus: report.contextStatus)
        }

        let checked: Checked, asked = plan
        (plan, checked) = try await self.checked(plan, again: { refusal in
            question.ask = """
            The updated answer was refused: \(refusal.message)
            That answer was: \(String(decoding: try answer.data(), as: UTF8.self))
            \(refusal.correction)
            Keep the user's instruction: "\(instruction)"
            """
            (answer, model) = try await client.ask(question)
            var plan = Planner.plan(from: answer, model: model, paper: paper, page: report.page, screen: screen)
            Self.preserveUserGrounding(&plan.context, from: report.plan.context)
            Self.applyUserGlossary(&plan.context, from: savedGlossary)
            return plan
        }, run: { try await self.runCheckWithBackend(steps: $0.steps, context: $0.context, missing: $0.missing, progress: progress) })
        var updated = Report(plan: plan, results: checked.results, script: checked.script,
                             paperTitle: report.paperTitle, effort: client.effort, page: report.page, limits: report.limits + Self.leftOut(asked, plan),
                             kernel: checked.kernel, seconds: Date().timeIntervalSince(start),
                             paperKey: report.paperKey ?? paper?.key, contextStatus: report.contextStatus,
                             backend: checked.active)
        updated.shown = checked.shown
        return updated
    }

    /// What Paper Memory has for a paper. A result opened again may have none at hand: then its key has to be that of a file or a PDF.
    func remembered(for paper: Paper?, or key: String? = nil, status: ContextStatus? = nil) -> [GlossaryEntry] {
        guard let glossary else { return [] }
        if let paper { return glossary.entries(usableWith: paper) }
        guard let key, key.hasPrefix("/") || status?.isDegradedOrMissing == false else { return [] }
        return glossary.entries(for: key)
    }

    /// What quotes are looked up in where there is no paper.
    func screenText(_ selection: Selection?) async -> String {
        guard let selection, selection.paper == nil else { return "" }
        guard let image = selection.image else { return selection.clipboardText ?? "" }
        return await text(in: image, carefully: false) ?? ""
    }

    /// The words in a picture, or nothing if macOS takes too long. It can not be stopped, so it is left behind.
    private func text(in image: CGImage, carefully: Bool) async -> String? {
        try? await Capture.waiting(textPatience, "") { [readsText] in await readsText(image, carefully) }
    }

    static func applyUserGlossary(_ items: inout [ContextItem], from glossary: [GlossaryEntry]) {
        guard !glossary.isEmpty else { return }
        let userEntries = glossary.filter { $0.grounding == .user }
        guard !userEntries.isEmpty else { return }
        for index in items.indices where items[index].grounding == .notFound {
            let item = items[index]
            if userEntries.contains(where: { $0.kind == item.kind && $0.code == item.code }) {
                items[index].grounding = .user
            }
        }
    }

    static func preserveUserGrounding(_ items: inout [ContextItem], from previous: [ContextItem]) {
        let confirmed = previous.filter { $0.grounding == .user }
        guard !confirmed.isEmpty else { return }
        for index in items.indices where items[index].grounding == .notFound {
            let item = items[index]
            let matches = confirmed.contains { old in
                if old.kind != item.kind { return false }
                if old.code == item.code { return true }
                return old.kind == .definition && !old.symbol.isEmpty && old.symbol == item.symbol && old.wolfram == item.wolfram
            }
            if matches { items[index].grounding = .user }
        }
    }

    static func encodedCheckPlan(_ plan: Plan) -> String {
        let contextList = plan.context.map { item -> JSONValue in
            .object([
                "id": .string(item.id),
                "kind": .string(item.kind.rawValue),
                "latex": .string(item.latex),
                "symbol_wl": .string(item.symbol),
                "parameters": .array(item.parameters.map(JSONValue.string)),
                "wolfram": .string(item.wolfram),
                "quote": .string(item.quote),
            ])
        }
        let stepList = plan.steps.map { step -> JSONValue in
            .object([
                "operation": .string(step.operation),
                "left_wl": .string(step.left),
                "right_wl": .string(step.right),
                "claim_wl": .string(step.claim ?? ""),
                "uses": .array(step.uses.map(JSONValue.string)),
                "is_approximation": .bool(step.isApproximation),
                "tolerance": step.tolerance.map(JSONValue.number) ?? .null,
                "note": .string(step.note),
                "equations": .array(step.equations.map(JSONValue.string)),
            ])
        }
        let value: JSONValue = .object([
            "latex": .array(plan.latex.map(JSONValue.string)),
            "context": .array(contextList),
            "steps": .array(stepList),
            "defines": .string(plan.defines),
        ])
        return (try? String(decoding: value.data(), as: UTF8.self)) ?? "{}"
    }

    /// Runs the check again after the user changed the context or a step. Nothing is sent to a model.
    public func recheck(_ report: Report) async throws -> Report {
        let start = Date()
        var report = report
        let checked = try await runCheckWithBackend(steps: report.plan.steps, context: report.plan.context, missing: report.plan.missing) { _ in }
        report.results = checked.results
        report.shown.merge(checked.shown) { _, new in new }
        report.script = checked.script
        report.kernel = checked.kernel
        report.backend = checked.active
        report.seconds = Date().timeIntervalSince(start)
        return report
    }

    static func kernelName(_ answer: WolframRunner.Answer?) -> String {
        guard let answer else { return "" }
        let used = "\(WolframRunner.name(answer.kernel)) \(answer.version.split(separator: " ").first ?? "")"
        guard let chosen = UserDefaults.standard.string(forKey: WolframRunner.kernelKey), !chosen.isEmpty, chosen != answer.kernel else { return used }
        return "\(used), since \(WolframRunner.name(chosen)) did not start"
    }

    static func sympyKernelName(_ answer: SymPyRunner.Answer?, fallback: Bool = false) -> String {
        guard let answer else { return "" }
        let label = answer.version.isEmpty ? "SymPy" : "SymPy \(answer.version)"
        return fallback ? "\(label) (fallback)" : label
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
